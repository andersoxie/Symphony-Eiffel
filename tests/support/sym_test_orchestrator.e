note
	description: "Drive service transitions with offline workers and no external tracker requests."

class
	SYM_TEST_ORCHESTRATOR

inherit
	SYM_ORCHESTRATOR
		export
			{TEST_SYM_ORCHESTRATOR} reload_workflow, capture_worker_rate_limits, next_poll_deadline, next_attempt, shutdown_workers
			{TEST_SYM_WINDOWS_LAUNCH} is_stop_requested
		redefine
			startup_terminal_cleanup, poll_and_dispatch, handle_worker_exit, cleanup_workspace
		end

create
	make

feature -- Fixture

	telemetry_worker (a_id: STRING_32): SYM_TEST_EXIT_WORKER
		local
			issue: SYM_ISSUE
		do
			create issue.make (a_id, a_id, "Test", "open")
			check configured: attached effective_workflow as workflow and then
				attached effective_config as config and then attached tracker as gateway
			then
				create Result.make (issue, Void, workflow, config, gateway, logger)
			end
		end

	reap_reversed (a_shutdown: BOOLEAN)
			-- Both workers finalize while the scheduler is away. On shutdown
			-- the first answer is ready but its thread has not exited.
		local
			first, second, unreported: SYM_TEST_EXIT_WORKER
			issue: SYM_ISSUE
		do
				-- Simulate an exited thread with a result but no finalization.
			unreported := telemetry_worker ("missing")
			first := telemetry_worker ("A")
			second := telemetry_worker ("B")
			first.hold_until_cancelled
			if a_shutdown then second.hold_after_snapshot end
			check configured: attached effective_config as config then
				across <<unreported, first, second>> as w loop
					issue := w.item.issue
					running.force (create {SYM_RUNNING_ENTRY}.make (issue, w.item, 0, config), issue.id)
					claimed.force (True, issue.id)
					if w.item /= unreported then
						w.item.set_scheduler_checks (agent is_stop_requested, agent record_exit (issue.id))
					end
					w.item.launch
				end
				unreported.join
				if a_shutdown then second.wait_for_snapshot else second.join end
				first.release_worker
				first.join
				if a_shutdown then
					request_stop
					shutdown_workers (True)
				else
					process_worker_exits (False)
				end
				finish_publications
			end
		end

	reap_telemetry_pair (a_first, a_second: SYM_TEST_EXIT_WORKER)
			-- Exercise the ordinary accounting and release path for joined
			-- workers without a publication callback.
		local
			issue: SYM_ISSUE
		do
			check configured: attached effective_config as config then
				across <<a_first, a_second>> as worker loop
					issue := worker.item.issue
					running.force (create {SYM_RUNNING_ENTRY}.make (issue, worker.item, 0, config), issue.id)
					claimed.force (True, issue.id)
					worker.item.launch
					worker.item.join
				end
				process_worker_exits (False)
			end
		end

	install_publisher (a_publisher: SYM_TEST_COMPLETION_PUBLISHER)
		do
			publisher := a_publisher
		end

	interrupt_retry_refresh
			-- A retry leaves its queue to refresh the issue. If that refresh
			-- raises, the scheduler still owns its claim without a running worker.
		do
			check configured: attached effective_config as config then
				schedule_retry ("lost", "X", "X", config, 1, 0, Void)
				retries.remove ("lost")
				shutdown_workers (False)
			end
		end

	maximum_retry_deadline: INTEGER_64
			-- A valid upper bound on the retry delay must not make it immediately due.
		do
			check configured: attached effective_config as config then
				schedule_failure_retry ("delayed", "X", "X", next_attempt (63), "refresh failed", config)
				Result := retries.definite_item ("delayed").due_at_ms
			end
		end

	completion_state_released: BOOLEAN
			-- Called after all worker and publisher threads have joined.
		do
			Result := running.is_empty and claimed.is_empty and retries.is_empty and
				finalized.is_empty and publisher = Void
		end

	claims_released: BOOLEAN
		do
			Result := claimed.is_empty
		end

	cancelled_before_handoff: BOOLEAN

	delay_finished_exit
		do
			wait_for_snapshot := True
		end

	delay_poll_return
		do
			wait_for_late_exit := True
		end

	request_terminal_cleanup (a_self_cleaned: BOOLEAN)
		do
			terminal := True
			self_cleaned := a_self_cleaned
		end

	cleanup_count: INTEGER

	cleaned_after_join: BOOLEAN

feature {NONE} -- One controlled service tick

	terminal, self_cleaned, wait_for_late_exit, wait_for_snapshot: BOOLEAN

	late_worker: detachable SYM_TEST_EXIT_WORKER

	cleanup_workspace (a_identifier: READABLE_STRING_GENERAL; a_config: SYM_CONFIG)
		do
			cleanup_count := cleanup_count + 1
			cleaned_after_join := attached running.item ("late") as entry and then
				entry.worker.terminated and then claimed.has ("late") and then
				entry.config = a_config and then entry.workspace_identifier.same_string_general (a_identifier)
		end

	handle_worker_exit (a_id: STRING_32; a_entry: SYM_RUNNING_ENTRY; a_schedule_retries: BOOLEAN)
		do
			cancelled_before_handoff := attached late_worker as late and then
				late.cancellation_sent
			Precursor (a_id, a_entry, a_schedule_retries)
		end

	startup_terminal_cleanup
		do
				-- Keep the configured GitHub tracker offline.
		end

	poll_and_dispatch (a_schedule_retries: BOOLEAN)
		local
			worker: SYM_TEST_EXIT_WORKER
			issue: SYM_ISSUE
			entry: SYM_RUNNING_ENTRY
		do
			if attached effective_workflow as workflow and then attached effective_config as config and then
				attached tracker as gateway
			then
				across <<"finished", "late">> as id loop
					create issue.make (id.item, id.item, "Test", "open")
					create worker.make (issue, Void, workflow, config, gateway, logger)
					if id.item.same_string ("late") then
						late_worker := worker
						if terminal then worker.hold_through_reconciliation (self_cleaned)
						else worker.hold_until_cancelled end
					elseif wait_for_snapshot then
						worker.hold_after_snapshot
					end
					worker.set_scheduler_checks (agent is_stop_requested, agent record_exit (issue.id))
					worker.launch
					check launched: worker.is_last_launch_successful then
						create entry.make (issue, worker, 0, config)
						running.force (entry, issue.id)
						claimed.force (True, issue.id)
						if terminal and then id.item.same_string ("late") then
							entry.set_issue (create {SYM_ISSUE}.make ("late", "renamed", "Test", "closed"))
							entry.mark_forced_stop ("issue entered terminal state", False, True)
							worker.cancel
						end
					end
					if id.item.same_string ("finished") then
						if wait_for_snapshot then worker.wait_for_snapshot else worker.join end
					end
				end
			end
			request_stop
			if wait_for_late_exit and then attached {SYM_TEST_EXIT_WORKER} running.definite_item ("late").worker as late then
					-- The scheduler is still inside the poll. Let the active
					-- worker return success after request_stop but before shutdown.
				late.release_worker
				late.join
			end
		end

end
