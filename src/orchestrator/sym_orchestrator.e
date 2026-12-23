note
	description: "Single-authority Symphony polling, reconciliation, dispatch, and retry loop."

class
	SYM_ORCHESTRATOR

create
	make

feature {NONE} -- Initialization

	make (a_store: SYM_WORKFLOW_STORE; a_logger: SYM_LOGGER)
		do
			store := a_store
			logger := a_logger
			create factory
			create policy
			create running.make (10)
			create claimed.make (10)
			create retries.make (10)
			create stop_lock.make
			create finalized.make
			apply_workflow_candidate
		ensure
			store_set: store = a_store
			logger_set: logger = a_logger
			no_running_workers: running.is_empty
			no_claimed_issues: claimed.is_empty
			no_pending_retries: retries.is_empty
		end

feature -- Status

	is_ready: BOOLEAN
		do
			Result := effective_workflow /= Void and then effective_config /= Void and then tracker /= Void and then last_error = Void
		ensure
			definition:
				Result = (effective_workflow /= Void and then effective_config /= Void and then
					tracker /= Void and then last_error = Void)
		end

	last_error: detachable SYM_ERROR

	running_count: INTEGER
		do
			Result := running.count
		ensure
			exact: Result = running.count
			non_negative: Result >= 0
		end

	retrying_count: INTEGER
		do
			Result := retries.count
		ensure
			exact: Result = retries.count
			non_negative: Result >= 0
		end

	input_tokens, output_tokens, total_tokens: INTEGER_64

	seconds_running: INTEGER_64
			-- Aggregate elapsed worker time, including currently active workers.
		local
			now_ms, elapsed_ms: INTEGER_64
		do
			elapsed_ms := ended_runtime_ms
			now_ms := clock.monotonic_milliseconds
			across running as entry_cursor loop
				if now_ms > entry_cursor.item.worker.started_at_ms then
					elapsed_ms := saturated_sum (elapsed_ms, now_ms - entry_cursor.item.worker.started_at_ms)
				end
			end
			Result := elapsed_ms // 1_000
		ensure
			non_negative: Result >= 0
		end

	codex_rate_limits: detachable JSON_OBJECT
			-- Latest rate-limit payload observed across workers.

feature -- Service lifecycle

	run
		require
			no_active_workers: running_count = 0
			no_pending_retries: retrying_count = 0
		local
			next_poll_ms, now_ms: INTEGER_64
		do
			if not is_ready then
				log_current_error ("startup_failed", "Symphony startup validation failed")
			else
				if not is_stop_requested then startup_terminal_cleanup end
				next_poll_ms := clock.monotonic_milliseconds
				from until is_stop_requested loop
					process_worker_exits (True)
					if not is_stop_requested then process_due_retries end
					now_ms := clock.monotonic_milliseconds
					if now_ms >= next_poll_ms then
						poll_tick (True)
						next_poll_ms := next_poll_deadline (clock.monotonic_milliseconds)
					end
					if not is_stop_requested then environment.sleep (100_000_000) end
				end
				shutdown_workers (True)
				finish_publications
			end
		ensure
			workers_released: running.is_empty
			retries_released: retries.is_empty
		rescue
			request_stop_safely
			shutdown_workers_safely
			finish_publications
		end

	run_once
			-- Run one poll/reconciliation cycle, then wait for work started by it.
		require
			no_active_workers: running_count = 0
			no_pending_retries: retrying_count = 0
		local
			next_reconciliation_ms, now_ms: INTEGER_64
		do
			if not is_ready then
				log_current_error ("startup_failed", "Symphony validation failed")
			else
				if not is_stop_requested then startup_terminal_cleanup end
				poll_tick (False)
				next_reconciliation_ms := clock.monotonic_milliseconds
				from until running.is_empty or else is_stop_requested loop
					now_ms := clock.monotonic_milliseconds
					if now_ms >= next_reconciliation_ms then
						reconcile_running (False)
						next_reconciliation_ms := saturated_sum (clock.monotonic_milliseconds, run_once_reconciliation_interval_ms)
					else
						process_worker_exits (False)
					end
					if not running.is_empty and then not is_stop_requested then
						environment.sleep (25_000_000)
					end
				end
				shutdown_workers (True)
				finish_publications
			end
		ensure
			workers_released: running.is_empty
			retries_released: retries.is_empty
		rescue
			request_stop_safely
			shutdown_workers_safely
			finish_publications
		end

	request_stop
		local
			locked, retried: BOOLEAN
		do
			if not retried then
				stop_lock.lock
				locked := True
				stop_requested := True
				stop_lock.unlock
				locked := False
			end
		ensure
			stop_requested: is_stop_requested
		rescue
			if locked then stop_lock.unlock end
			logger.error_last_exception ("orchestrator_request_stop_failed")
			retried := True
			retry
		end

feature {NONE} -- Workflow and preflight

	reload_workflow
		do
			store.reload_if_changed
			if attached store.last_error as workflow_error then
				last_error := workflow_error
			else
				apply_workflow_candidate
			end
			dispatch_blocked_by_reload := last_error /= Void
			if dispatch_blocked_by_reload then
					-- Revoke the old revision before any diagnostic can block. An
					-- operator may restore the file while a final GET is outstanding.
				if attached publisher as active_publisher then active_publisher.invalidate end
				if attached store.last_error as failure then
					logger.warning ("workflow_reload_failed", failure.out, Void)
				else
					log_current_error ("workflow_rejected", "Retaining the last known good workflow")
				end
			end
		end

	apply_workflow_candidate
		local
			candidate_adapter: detachable SYM_TRACKER_ADAPTER
			must_replace_adapter: BOOLEAN
		do
			last_error := Void
			if attached store.workflow as workflow and attached store.config as config and then config.is_valid then
				must_replace_adapter := not attached effective_workflow as previous or else
					not previous.signature.same_string (workflow.signature)
				if must_replace_adapter or else tracker = Void then
					candidate_adapter := factory.new_adapter_with_logger (config, logger)
					if attached candidate_adapter as adapter then
						if attached publisher as active_publisher then active_publisher.invalidate end
						if attached tracker as gateway then gateway.replace_adapter (adapter) else create tracker.make (adapter) end
						effective_workflow := workflow
						effective_config := config
						across running as entry loop
							entry.item.worker.set_stall_timeout (config.stall_timeout_ms)
						end
						logger.info ("workflow_applied", "Loaded effective workflow configuration", Void)
					else
						if attached factory.last_error as adapter_error then last_error := adapter_error else create last_error.make ("invalid_tracker_config", "Tracker adapter validation failed") end
					end
				else
					-- Rebuilds the typed config each defensive reload, even when content is unchanged.
					effective_workflow := workflow
					effective_config := config
				end
			elseif attached store.last_error as workflow_error then
				last_error := workflow_error
			elseif attached store.config as invalid_config and then attached invalid_config.error as config_error then
				last_error := config_error
			else
				create last_error.make ("invalid_workflow", "No valid workflow configuration is available")
			end
		end

feature {NONE} -- Polling and dispatch

	next_poll_deadline (a_now_ms: INTEGER_64): INTEGER_64
			-- Use the interval accepted by the most recent poll.
		require
			nonnegative_clock: a_now_ms >= 0
		local
			interval_ms: INTEGER_64
		do
			if attached effective_config as config then interval_ms := config.poll_interval_ms else interval_ms := 30_000 end
			Result := saturated_sum (a_now_ms, interval_ms)
		ensure
			future_or_at_limit: Result > a_now_ms or else a_now_ms = {INTEGER_64}.max_value
		end

	poll_tick (a_schedule_retries: BOOLEAN)
			-- A stop can arrive during any blocking stage of the poll.
		do
			if not is_stop_requested then reload_workflow end
			if not is_stop_requested then reconcile_running (a_schedule_retries) end
			if not is_stop_requested then poll_and_dispatch (a_schedule_retries) end
		end

	poll_and_dispatch (a_schedule_retries: BOOLEAN)
		local
			read: SYM_TRACKER_RESULT
			issues: ARRAYED_LIST [SYM_ISSUE]
		do
			if not dispatch_blocked_by_reload and then attached effective_config as config and attached effective_workflow as workflow and attached tracker as gateway then
				read := gateway.fetch_issues_by_states (config.active_states)
				if attached read.error as tracker_error then
					logger.warning ("tracker_candidate_fetch_failed", tracker_error.out, Void)
				elseif not is_stop_requested then
					issues := policy.sorted_for_dispatch (read.issues)
					across issues as issue_cursor until running.count >= config.max_concurrent_agents or else is_stop_requested loop
						if can_dispatch_candidate (issue_cursor.item, config) then
							dispatch (issue_cursor.item, Void, workflow, config, gateway,
								a_schedule_retries)
						end
					end
				end
			else
				log_current_error ("dispatch_validation_failed", "Skipping dispatch without an effective workflow and tracker")
			end
		end

	can_dispatch_candidate (a_issue: SYM_ISSUE; a_config: SYM_CONFIG): BOOLEAN
		do
			Result := policy.is_candidate (a_issue, a_config) and then not running.has (a_issue.id) and then
				not claimed.has (a_issue.id) and then running.count < a_config.max_concurrent_agents and then
				running_in_state (a_issue.state) < a_config.state_limit (a_issue.state) and then
				has_publication_capacity (a_issue.id, a_config) and then
				not workspace_busy (a_issue.identifier, a_config)
		end

	workspace_busy (a_identifier: STRING_32; a_config: SYM_CONFIG): BOOLEAN
			-- A fresh tracker snapshot can assign another ID the same directory
			-- while its previous worker is still running or being cancelled.
		local
			target: PATH
		do
			if not running.is_empty then
				target := workspace_location (a_identifier, a_config)
				across running as entry until Result loop
					Result := safety.workspace_paths_overlap (target, workspace_location (entry.item.workspace_identifier, entry.item.config))
				end
			end
		end

	transfer_retry_workspaces (a_identifier: STRING_32; a_config: SYM_CONFIG)
			-- Only successful launches take over an idle workspace. A pending
			-- retry still owns its issue claim, but may no longer delete this
			-- directory. This also lets two retries swap names without waiting.
		local
			target: PATH
		do
			if not retries.is_empty then
				target := workspace_location (a_identifier, a_config)
				across retries as entry loop
					if attached entry.item.workspace_config as previous and then
						safety.workspace_paths_overlap (target, workspace_location (entry.item.workspace_identifier, previous))
					then
						entry.item.release_workspace
					end
				end
			end
		end

	workspace_location (a_identifier: STRING_32; a_config: SYM_CONFIG): PATH
		do
			Result := a_config.workspace_root.canonical_path.extended (safety.workspace_key (a_identifier))
			if {PLATFORM}.is_mac then create Result.make_from_string (Result.name.as_lower) end
		end

	has_publication_capacity (a_id: STRING_32; a_config: SYM_CONFIG): BOOLEAN
			-- Defer new work under backpressure without delaying active workers.
		do
			Result := not attached publisher as p or else
				p.can_dispatch (a_id, running.count, a_config.max_concurrent_agents)
		end

	dispatch (a_issue: SYM_ISSUE; a_retry: detachable SYM_RETRY_ENTRY; a_workflow: SYM_WORKFLOW;
		a_config: SYM_CONFIG; a_tracker: SYM_TRACKER_GATEWAY; a_schedule_retries: BOOLEAN)
		require
			identity_present: not a_issue.id.is_empty and not a_issue.identifier.is_empty
			no_running_owner: not running.has (a_issue.id)
			retry_for_issue: attached a_retry as previous implies previous.issue_id.same_string (a_issue.id)
		local
			worker: detachable SYM_AGENT_WORKER
			entry: SYM_RUNNING_ENTRY
			attempt: INTEGER
			attempt_ref: detachable INTEGER_64_REF
			context: SYM_LOG_CONTEXT
		do
			if attached a_retry as previous then
				attempt := previous.attempt
				create attempt_ref
				attempt_ref.set_item (attempt)
			end
			create context.make_with_values (a_issue.id, a_issue.identifier, Void)
			claimed.force (True, a_issue.id)
			retries.remove (a_issue.id)
			worker := launched_worker (a_issue, attempt_ref, a_workflow, a_config, a_tracker)
			if attached worker as active_worker then
				create entry.make (a_issue, active_worker, attempt, a_config)
				running.force (entry, a_issue.id)
				transfer_retry_workspaces (a_issue.identifier, a_config)
				logger.info ("issue_dispatched", "Started agent worker", context)
			elseif is_stop_requested then
				claimed.remove (a_issue.id)
			elseif a_schedule_retries then
					-- A failed launch cannot take ownership of a different workspace.
				if attached a_retry as previous then
					schedule_failure_retry (a_issue.id, a_issue.identifier, previous.workspace_identifier,
						next_attempt (attempt), "failed to spawn agent", previous.workspace_config)
				else
					schedule_failure_retry (a_issue.id, a_issue.identifier, a_issue.identifier,
						1, "failed to spawn agent", Void)
				end
			else
				claimed.remove (a_issue.id)
				logger.error ("worker_launch_failed", "Failed to spawn agent", context)
			end
		ensure
			exclusive_owner: not (running.has (a_issue.id) and retries.has (a_issue.id))
			claim_matches_owner: claimed.has (a_issue.id) = (running.has (a_issue.id) or retries.has (a_issue.id))
		end

	launched_worker (a_issue: SYM_ISSUE; a_attempt: detachable INTEGER_64_REF; a_workflow: SYM_WORKFLOW; a_config: SYM_CONFIG; a_tracker: SYM_TRACKER_GATEWAY): detachable SYM_AGENT_WORKER
		local
			failed, locked: BOOLEAN
			candidate: SYM_AGENT_WORKER
		do
			if not failed then
				create candidate.make (a_issue, a_attempt, a_workflow, a_config, a_tracker, logger)
				candidate.set_scheduler_checks (agent is_stop_requested, agent record_exit (a_issue.id))
					-- Order the final admission decision and launch with request_stop.
					-- No tracker, publisher or logging operation holds this mutex.
				stop_lock.lock
				locked := True
				if not stop_requested then
					candidate.launch
					if candidate.is_last_launch_successful then Result := candidate end
				end
				stop_lock.unlock
				locked := False
			end
		rescue
			if locked then stop_lock.unlock end
			logger.error_last_exception ("orchestrator_launch_worker_failed")
			failed := True
			Result := Void
			retry
		end

feature {NONE} -- Worker completion

	record_exit (a_id: STRING_32): BOOLEAN
			-- Linearize finalization with request_stop, even during a blocked poll.
		require
			issue_id_present: not a_id.is_empty
		local
			locked: BOOLEAN
		do
			stop_lock.lock
			locked := True
			Result := stop_requested
			if not Result then finalized.extend (a_id) end
			stop_lock.unlock
			locked := False
		rescue
			if locked then stop_lock.unlock end
		end

	take_finalized (a_joined: detachable HASH_TABLE [BOOLEAN, STRING_32]): ARRAYED_LIST [STRING_32]
			-- A finalized worker may still be leaving its thread. Take only the
			-- joined prefix, or all IDs during shutdown when we will wait for them.
		local
			locked: BOOLEAN
		do
			create Result.make (running.count)
			stop_lock.lock
			locked := True
			from until finalized.is_empty or else
				(attached a_joined as joined and then running.has (finalized.item) and then not joined.has (finalized.item))
			loop
				if running.has (finalized.item) then Result.extend (finalized.item) end
				finalized.remove
			end
			stop_lock.unlock
			locked := False
		ensure
			still_owned: across Result as id all running.has (id.item) end
			joined_only: attached a_joined as joined implies across Result as id all joined.has (id.item) end
		rescue
			if locked then stop_lock.unlock end
		end

	process_worker_exits (a_schedule_retries: BOOLEAN)
		local
			joined: HASH_TABLE [BOOLEAN, STRING_32]
		do
			create joined.make (running.count)
			across running as cursor loop
				capture_worker_rate_limits (cursor.item.worker)
				if cursor.item.worker.join_with_timeout (0) and then not cursor.item.worker.finished_after_stop then
					joined.force (True, cursor.key)
				end
			end
			if not joined.is_empty then
				across take_finalized (joined) as id loop
					handle_worker_exit (id.item, running.definite_item (id.item), a_schedule_retries)
				end
					-- An unexpected thread exit before the callback cannot leave
					-- an issue reserved forever, even if an outcome was already set.
				across joined as cursor loop
					if attached running.item (cursor.key) as entry and then not entry.worker.finalization_recorded then
						handle_worker_exit (cursor.key, entry, a_schedule_retries)
					end
				end
			end
		end

	handle_worker_exit (a_issue_id: STRING_32; a_entry: SYM_RUNNING_ENTRY; a_schedule_retries: BOOLEAN)
		require
			current_worker: running.item (a_issue_id) = a_entry
			joined: a_entry.worker.terminated
		local
			worker_outcome: detachable SYM_WORKER_OUTCOME
			context: SYM_LOG_CONTEXT
			message: STRING_32
		do
			account_worker (a_entry.worker)
			running.remove (a_issue_id)
			worker_outcome := a_entry.worker.outcome_snapshot
			create context.make_with_values (a_issue_id, a_entry.issue.identifier, a_entry.worker.current_session_id)
				-- The worker owns the deadline. Preserve a terminal or routing stop
				-- established by the scheduler while the worker was exiting.
			if not a_entry.worker.finalization_recorded and then a_entry.forced_reason.is_empty then
				a_entry.mark_forced_stop ("Worker exited before finalizing its result", True, False)
			elseif a_entry.worker.stall_detected and then a_entry.forced_reason.is_empty then
				a_entry.mark_forced_stop ("codex stall timeout", True, False)
			end
			if a_entry.forced_terminal then
				cleanup_forced_terminal (a_entry, worker_outcome)
				claimed.remove (a_issue_id)
				logger.info ("worker_stopped_terminal", a_entry.forced_reason, context)
			elseif not a_entry.forced_reason.is_empty then
				if a_entry.forced_retry and a_schedule_retries then
					schedule_failure_retry (a_issue_id, a_entry.issue.identifier, a_entry.workspace_identifier,
						next_attempt (a_entry.retry_attempt), a_entry.forced_reason, a_entry.config)
				else
					claimed.remove (a_issue_id)
				end
				logger.warning ("worker_stopped_by_reconciliation", a_entry.forced_reason, context)
			elseif attached worker_outcome as finished then
				if finished.is_terminal then
					claimed.remove (a_issue_id)
					if finished.is_failure then logger.error ("worker_terminal_cleanup_failed", finished.message, context) else logger.info ("worker_terminal", finished.message, context) end
				elseif finished.is_success then
					if attached finished.final_answer as answer and then not strings.is_blank (answer) and then
						attached finished.latest_issue as latest and then latest.id.same_string (a_issue_id) and then
						latest.identifier.same_string (a_entry.workspace_identifier) and then
						attached tracker as gateway and then gateway.can_report_completion (a_entry.config)
					then
						queue_completion (a_entry.config, latest, answer, context)
					end
					if a_schedule_retries then
						schedule_continuation_retry (a_issue_id, a_entry.issue.identifier,
							a_entry.workspace_identifier, a_entry.config)
					else
						claimed.remove (a_issue_id)
					end
					logger.info ("worker_completed", finished.message, context)
				elseif a_schedule_retries and finished.should_retry then
					schedule_failure_retry (a_issue_id, a_entry.issue.identifier, a_entry.workspace_identifier,
						next_attempt (a_entry.retry_attempt), finished.message, a_entry.config)
					logger.warning ("worker_failed_retrying", finished.message, context)
				else
					claimed.remove (a_issue_id)
					logger.error ("worker_failed", finished.message, context)
				end
			else
				message := "Worker terminated without an outcome"
				if a_schedule_retries then
					schedule_failure_retry (a_issue_id, a_entry.issue.identifier, a_entry.workspace_identifier,
						next_attempt (a_entry.retry_attempt), message, a_entry.config)
				else
					claimed.remove (a_issue_id)
				end
				logger.error ("worker_outcome_missing", message, context)
			end
		ensure
			reaped: not running.has (a_issue_id)
			claim_follows_retry: claimed.has (a_issue_id) = retries.has (a_issue_id)
			retry_permitted: retries.has (a_issue_id) implies a_schedule_retries
		end

	account_worker (a_worker: SYM_AGENT_WORKER)
			-- Count each joined attempt exactly once, including cancelled attempts.
		require
			worker_finished: a_worker.terminated
		local
			now_ms: INTEGER_64
		do
			capture_worker_rate_limits (a_worker)
			input_tokens := saturated_sum (input_tokens, a_worker.input_tokens)
			output_tokens := saturated_sum (output_tokens, a_worker.output_tokens)
			total_tokens := saturated_sum (total_tokens, a_worker.total_tokens)
			now_ms := clock.monotonic_milliseconds
			if now_ms > a_worker.started_at_ms then
				ended_runtime_ms := saturated_sum (ended_runtime_ms, now_ms - a_worker.started_at_ms)
			end
		ensure
			input_accumulates: input_tokens >= old input_tokens
			output_accumulates: output_tokens >= old output_tokens
			total_accumulates: total_tokens >= old total_tokens
			time_accumulates: ended_runtime_ms >= old ended_runtime_ms
		end

	saturated_sum (a_previous, a_increment: INTEGER_64): INTEGER_64
			-- Worker counters and configured delays can fill the entire range.
			-- Keep both accumulated totals and future deadlines monotonic.
		require
			nonnegative_total: a_previous >= 0
			nonnegative_increment: a_increment >= 0
		do
			if a_increment > {INTEGER_64}.max_value - a_previous then
				Result := {INTEGER_64}.max_value
			else
				Result := a_previous + a_increment
			end
		ensure
			monotonic: Result >= a_previous
			exact_or_capped: Result - a_previous = a_increment.min ({INTEGER_64}.max_value - a_previous)
		end

	queue_completion (a_config: SYM_CONFIG; a_issue: SYM_ISSUE;
		a_answer: STRING_32; a_context: SYM_LOG_CONTEXT)
			-- Check consent at handoff. The publisher checks again when dequeuing
			-- and immediately before posting, including during shutdown.
		local
			failed: BOOLEAN
			candidate: SYM_COMPLETION_PUBLISHER
		do
			if not failed then
				if not dispatch_blocked_by_reload and then attached effective_config as active and then active.workflow_is_current then
					if publisher = Void then
						create candidate.make (logger)
						candidate.launch
						if candidate.is_last_launch_successful then publisher := candidate end
					end
					if attached publisher as p then
						p.enqueue (a_config, active, a_issue, a_answer)
					else
						logger.warning ("completion_failed", "Could not start the completion publisher", a_context)
					end
				else
					logger.warning ("completion_skipped", "Workflow changed or could not be verified after the run", a_context)
				end
			end
		rescue
			logger.error_last_exception_type ("completion_failed")
			failed := True
			retry
		end

	finish_publications
			-- Join only after the last worker has been reaped. A later run_once
			-- must launch a new thread instead of reusing the stopped publisher.
		do
			if attached publisher as p then
				p.finish
				publisher := Void
			end
		ensure
			drained: publisher = Void
		end

feature {NONE} -- Reconciliation

	reconcile_running (a_schedule_retries: BOOLEAN)
		local
			ids: ARRAYED_LIST [STRING_32]
			read: SYM_TRACKER_RESULT
			returned: HASH_TABLE [BOOLEAN, STRING_32]
			entry: SYM_RUNNING_ENTRY
		do
			process_worker_exits (a_schedule_retries)
			if not running.is_empty and then not is_stop_requested and then attached effective_config as config and then attached tracker as gateway then
				ids := running_ids
				read := gateway.fetch_issues_by_ids (ids)
				if attached read.error as tracker_error then
					logger.log_debug ("reconciliation_refresh_failed", tracker_error.out, Void)
				else
					create returned.make (ids.count)
					across read.issues as issue_cursor loop
						returned.force (True, issue_cursor.item.id)
						if running.has (issue_cursor.item.id) then
							entry := running.definite_item (issue_cursor.item.id)
							if config.is_terminal_state (issue_cursor.item.state) then
								entry.set_issue (issue_cursor.item)
								entry.mark_forced_stop ("issue entered terminal state", False, True)
								entry.worker.cancel
							elseif config.is_active_state (issue_cursor.item.state) and then policy.is_routable (issue_cursor.item, config) then
								entry.set_issue (issue_cursor.item)
								if not entry.workspace_identifier.same_string (issue_cursor.item.identifier) then
										-- A later refresh may see the name restored. Never let
										-- that revive a result from the reassigned workspace.
									entry.mark_forced_stop ("issue identifier changed", True, False)
									entry.worker.cancel
								end
							else
								entry.set_issue (issue_cursor.item)
								entry.mark_forced_stop ("issue is no longer active and routable", False, False)
								entry.worker.cancel
							end
						end
					end
					across ids as id_cursor loop
						if not returned.has (id_cursor.item) and then running.has (id_cursor.item) then
							entry := running.definite_item (id_cursor.item)
							entry.mark_forced_stop ("issue disappeared from tracker refresh", False, False)
							entry.worker.cancel
						end
					end
				end
			end
		end

feature {NONE} -- Retry queue

	schedule_continuation_retry (a_issue_id, a_identifier, a_workspace_identifier: STRING_32;
		a_workspace_config: SYM_CONFIG)
		do
			schedule_retry (a_issue_id, a_identifier, a_workspace_identifier, a_workspace_config, 1,
				policy.continuation_delay_ms, Void)
		end

	schedule_failure_retry (a_issue_id, a_identifier, a_workspace_identifier: STRING_32;
		a_attempt: INTEGER; a_error: READABLE_STRING_GENERAL; a_workspace_config: detachable SYM_CONFIG)
			-- Reloaded policy governs the backoff. The previous dispatch still owns cleanup.
		do
			if attached effective_config as config then
				schedule_retry (a_issue_id, a_identifier, a_workspace_identifier, a_workspace_config,
					a_attempt, policy.failure_delay_ms (a_attempt, config.max_retry_backoff_ms), a_error)
			else
				claimed.remove (a_issue_id)
			end
		end

	schedule_retry (a_issue_id, a_identifier, a_workspace_identifier: STRING_32;
		a_workspace_config: detachable SYM_CONFIG; a_attempt: INTEGER; a_delay_ms: INTEGER_64; a_error: detachable READABLE_STRING_GENERAL)
		require
			no_running_owner: not running.has (a_issue_id)
			positive_attempt: a_attempt >= 1
			delay_non_negative: a_delay_ms >= 0
		local
			entry: SYM_RETRY_ENTRY
			context: SYM_LOG_CONTEXT
		do
			create entry.make (a_issue_id, a_identifier, a_workspace_identifier, a_workspace_config, a_attempt,
				saturated_sum (clock.monotonic_milliseconds, a_delay_ms), a_error)
			retries.force (entry, a_issue_id)
			claimed.force (True, a_issue_id)
			create context.make_with_values (a_issue_id, a_identifier, Void)
			logger.info ("retry_scheduled", "Retry attempt " + a_attempt.out + " in " + a_delay_ms.out + " ms", context)
		ensure
			owned: claimed.has (a_issue_id)
			scheduled: attached retries.item (a_issue_id) as scheduled_entry and then
				scheduled_entry.attempt = a_attempt and then scheduled_entry.workspace_config = a_workspace_config
		end

	process_due_retries
		local
			ids: ARRAYED_LIST [STRING_32]
			entry: SYM_RETRY_ENTRY
			read: SYM_TRACKER_RESULT
			issue: detachable SYM_ISSUE
			now_ms: INTEGER_64
		do
			now_ms := clock.monotonic_milliseconds
			create ids.make (retries.count)
			across retries as retry_cursor loop
				if retry_cursor.item.due_at_ms <= now_ms and then attached effective_config as current_config and then
					has_publication_capacity (retry_cursor.key, current_config)
				then
					ids.extend (retry_cursor.key.twin)
				end
			end
			if not ids.is_empty and then not dispatch_blocked_by_reload and then not is_stop_requested then
				-- A retry is a dispatch cycle too: preflight the workflow immediately
				-- before launching it, rather than waiting for the next poll tick.
				reload_workflow
			end
			if not ids.is_empty and then not dispatch_blocked_by_reload and then attached effective_config as config and attached effective_workflow as workflow and attached tracker as gateway then
				across ids as id_cursor until is_stop_requested loop
					if retries.has (id_cursor.item) and then has_publication_capacity (id_cursor.item, config) then
						entry := retries.definite_item (id_cursor.item)
						retries.remove (id_cursor.item)
						read := gateway.fetch_issues_by_ids (single_id (id_cursor.item))
						if is_stop_requested and then read.error /= Void then
							claimed.remove (id_cursor.item)
						elseif attached read.error as tracker_error then
							schedule_failure_retry (id_cursor.item, entry.identifier, entry.workspace_identifier,
								next_attempt (entry.attempt), "retry refresh failed: " + tracker_error.out, entry.workspace_config)
						else
							issue := issue_by_id (read.issues, id_cursor.item)
							if not attached issue as current_issue then
								claimed.remove (id_cursor.item)
							elseif config.is_terminal_state (current_issue.state) then
								if attached entry.workspace_config as previous then
									cleanup_workspace (entry.workspace_identifier, previous)
								end
								claimed.remove (id_cursor.item)
							elseif is_stop_requested or else not config.is_active_state (current_issue.state) or else not policy.is_routable (current_issue, config) then
								claimed.remove (id_cursor.item)
							elseif running.count >= config.max_concurrent_agents or else
								running_in_state (current_issue.state) >= config.state_limit (current_issue.state) or else
								workspace_busy (current_issue.identifier, config)
							then
								schedule_failure_retry (id_cursor.item, current_issue.identifier,
									entry.workspace_identifier, next_attempt (entry.attempt),
									"no available orchestrator slot or workspace", entry.workspace_config)
							else
								dispatch (current_issue, entry, workflow, config, gateway, True)
							end
						end
					end
				end
			end
		end

feature {NONE} -- Workspace cleanup and shutdown

	startup_terminal_cleanup
		local
			read: SYM_TRACKER_RESULT
		do
			if attached effective_config as config and attached tracker as gateway then
				read := gateway.fetch_issues_by_states (config.terminal_states)
				if attached read.error as tracker_error then
					logger.warning ("startup_cleanup_fetch_failed", tracker_error.out, Void)
				else
					across read.issues as issue_cursor loop
						cleanup_workspace (issue_cursor.item.identifier, config)
					end
				end
			end
		end

	cleanup_forced_terminal (a_entry: SYM_RUNNING_ENTRY; a_outcome: detachable SYM_WORKER_OUTCOME)
			-- Reconciliation may have cancelled the worker before it observed
			-- the terminal state itself. Only a successful terminal outcome
			-- confirms that the worker already removed its workspace.
		require
			terminal_requested: a_entry.forced_terminal
			worker_finished: a_entry.worker.terminated
		do
			if not (attached a_outcome as finished and then finished.is_terminal and then finished.is_success) then
				cleanup_workspace (a_entry.workspace_identifier, a_entry.config)
			end
		end

	cleanup_workspace (a_identifier: READABLE_STRING_GENERAL; a_config: SYM_CONFIG)
		local
			manager: SYM_WORKSPACE_MANAGER
			context: SYM_LOG_CONTEXT
		do
			create manager.make_with_logger (logger)
			manager.remove_for_issue (a_identifier, a_config)
			create context.make_with_values (Void, a_identifier, Void)
			if attached manager.warning as hook_warning then
				logger.warning ("workspace_hook_failed", hook_warning.out, context)
			end
			if attached manager.error as cleanup_error then
				logger.warning ("workspace_cleanup_failed", cleanup_error.code + ": " + cleanup_error.message, context)
			end
		end

	shutdown_workers (a_accept_completions: BOOLEAN)
			-- A graceful stop may arrive between a successful exit and the
			-- next scheduler tick. Reap such exits normally, without retries.
			-- Results finalized after request_stop go through cancellation cleanup.
		local
			ids: ARRAYED_LIST [STRING_32]
			entry: SYM_RUNNING_ENTRY
			context: SYM_LOG_CONTEXT
			shutdown_error: SYM_ERROR
			joined, warned: BOOLEAN
		do
				-- Interrupt active workers before waiting for any exit or
				-- handing off an answer. Joined workers need no cancellation.
			across running as cursor loop
				if not a_accept_completions or else not cursor.item.worker.join_with_timeout (0) or else
					cursor.item.worker.finished_after_stop
				then
					cursor.item.worker.cancel
				end
			end
				-- Drain pre-stop results first. The remaining IDs cover late
				-- completions and exception cleanup, including interrupted handoffs.
			ids := take_finalized (Void)
			ids.append (running_ids)
			across ids as id_cursor loop
				if running.has (id_cursor.item) then
					entry := running.definite_item (id_cursor.item)
					joined := entry.worker.join_with_timeout (shutdown_join_timeout_ms)
					warned := False
					from until joined loop
						if not warned then
							create context.make_with_values (id_cursor.item, entry.issue.identifier,
								entry.worker.current_session_id)
							logger.warning ("worker_shutdown_timeout",
								"Worker remains owned while process-group termination continues", context)
							create shutdown_error.make ("worker_shutdown_timeout",
								"A worker exceeded the graceful shutdown timeout")
							last_error := shutdown_error
							warned := True
						end
						entry.worker.cancel
						joined := entry.worker.join_with_timeout (shutdown_join_timeout_ms)
					end
						-- A finalized result can precede thread termination. The
						-- initial zero-time join only decides which workers to cancel.
					if a_accept_completions and then not entry.worker.finished_after_stop then
						handle_worker_exit (id_cursor.item, entry, False)
					else
						if entry.forced_terminal then
							cleanup_forced_terminal (entry, entry.worker.outcome_snapshot)
						end
						account_worker (entry.worker)
						running.remove (id_cursor.item)
						claimed.remove (id_cursor.item)
					end
				end
			end
				-- An exception between dequeue and redispatch can leave a claim
				-- outside both tables. All workers have joined at this point.
			retries.wipe_out
			claimed.wipe_out
		ensure
			workers_released: running.is_empty
			retries_released: retries.is_empty
			claims_released: claimed.is_empty
		end

	shutdown_workers_safely
			-- Attempt shutdown without replacing an exception already being propagated.
		local
			retried: BOOLEAN
		do
			if not retried then
				shutdown_workers (False)
			end
		rescue
			logger.error_last_exception ("orchestrator_shutdown_workers_failed")
			retried := True
			retry
		end

	capture_worker_rate_limits (a_worker: SYM_AGENT_WORKER)
			-- Delayed observers may drain in a different order than protocol reads.
		do
			if attached a_worker.rate_limit_snapshot as update and then
				(update.received_ms > rate_limit_update_ms or else
					(update.received_ms = rate_limit_update_ms and then update.sequence > rate_limit_sequence)) and then
				attached {JSON_OBJECT} json.cloned (update.limits) as copied_limits
			then
				codex_rate_limits := copied_limits
				rate_limit_update_ms := update.received_ms
				rate_limit_sequence := update.sequence
			end
		ensure
			ordered_receipt: rate_limit_update_ms > old rate_limit_update_ms or else
				(rate_limit_update_ms = old rate_limit_update_ms and then rate_limit_sequence >= old rate_limit_sequence)
		end

feature {NONE} -- Queries and helpers

	is_stop_requested: BOOLEAN
		local
			locked, retried: BOOLEAN
		do
			if retried then
				Result := True
			else
				stop_lock.lock
				locked := True
				Result := stop_requested
				stop_lock.unlock
				locked := False
			end
		rescue
			if locked then stop_lock.unlock end
			logger.error_last_exception ("orchestrator_read_stop_requested_failed")
			retried := True
			retry
		end

	request_stop_safely
			-- Set the shared stop flag without replacing an exception in flight.
		local
			retried: BOOLEAN
		do
			if not retried then
				request_stop
			end
		rescue
			logger.error_last_exception ("orchestrator_request_stop_safely_failed")
			retried := True
			retry
		end

	running_in_state (a_state: READABLE_STRING_GENERAL): INTEGER
		local
			normalized_state: STRING_32
		do
			normalized_state := strings.normalized (a_state)
			across running as entry_cursor loop
				if entry_cursor.item.issue.normalized_state.same_string (normalized_state) then Result := Result + 1 end
			end
		end

	running_ids: ARRAYED_LIST [STRING_32]
		do
			create Result.make (running.count)
			across running as entry_cursor loop Result.extend (entry_cursor.key.twin) end
		end

	single_id (a_id: STRING_32): ARRAYED_LIST [STRING_32]
		do
			create Result.make (1)
			Result.extend (a_id)
		end

	issue_by_id (a_issues: ITERABLE [SYM_ISSUE]; a_id: READABLE_STRING_GENERAL): detachable SYM_ISSUE
		do
			across a_issues as issue_cursor until Result /= Void loop
				if issue_cursor.item.id.same_string_general (a_id) then Result := issue_cursor.item end
			end
		end

	next_attempt (a_previous: INTEGER): INTEGER
		require
			nonnegative_attempt: a_previous >= 0
		do
			if a_previous = {INTEGER}.max_value then Result := a_previous else Result := a_previous + 1 end
		ensure
			positive: Result >= 1
			incremented: a_previous < {INTEGER}.max_value implies Result = a_previous + 1
			at_limit: a_previous = {INTEGER}.max_value implies Result = a_previous
		end

	log_current_error (a_event, a_fallback: READABLE_STRING_GENERAL)
		do
			if attached last_error as current_error then logger.error (a_event, current_error.out, Void) else logger.error (a_event, a_fallback, Void) end
		end

feature {NONE} -- State

	store: SYM_WORKFLOW_STORE

	logger: SYM_LOGGER

	factory: SYM_TRACKER_FACTORY

	policy: SYM_DISPATCH_POLICY

	effective_workflow: detachable SYM_WORKFLOW

	effective_config: detachable SYM_CONFIG

	tracker: detachable SYM_TRACKER_GATEWAY

	publisher: detachable SYM_COMPLETION_PUBLISHER

	running: HASH_TABLE [SYM_RUNNING_ENTRY, STRING_32]

	claimed: HASH_TABLE [BOOLEAN, STRING_32]

	retries: HASH_TABLE [SYM_RETRY_ENTRY, STRING_32]

	ended_runtime_ms: INTEGER_64

	rate_limit_update_ms, rate_limit_sequence: INTEGER_64

	dispatch_blocked_by_reload: BOOLEAN

	stop_requested: BOOLEAN

	finalized: LINKED_QUEUE [STRING_32]
			-- Worker IDs in pre-stop finalization order, protected by stop_lock.

	stop_lock: MUTEX

	shutdown_join_timeout_ms: NATURAL_64 = 5_000

	run_once_reconciliation_interval_ms: INTEGER_64 = 1_000

	safety: SYM_PATH_SAFETY once create Result end

	clock: SYM_CLOCK
		once
			create Result
		end

	strings: SYM_STRINGS
		once
			create Result
		end

	json: SYM_JSON
		once
			create Result
		end

	environment: EXECUTION_ENVIRONMENT
		once
			create Result
		end

invariant
		-- Workers also call the stop check. Only the scheduler can inspect
		-- running, retry and telemetry state outside the stop mutex.
	stop_lock_available: stop_lock.is_set

end
