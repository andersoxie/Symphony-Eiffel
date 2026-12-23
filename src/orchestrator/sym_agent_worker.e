note
	description: "One background thread running a synchronous Symphony agent attempt."

class
	SYM_AGENT_WORKER

inherit
	THREAD
		rename
			make as thread_make
		end

create
	make

feature {NONE} -- Initialization

	make (
		a_issue: SYM_ISSUE;
		a_attempt: detachable INTEGER_64_REF;
		a_workflow: SYM_WORKFLOW;
		a_config: SYM_CONFIG;
		a_tracker: SYM_TRACKER_GATEWAY;
		a_logger: SYM_LOGGER
	)
		require
			attempt_positive_when_attached:
				attached a_attempt as value implies value.item >= 1
		do
			thread_make
			issue := a_issue
			if attached a_attempt as value then attempt := value.twin end
			workflow := a_workflow
			config := a_config
			tracker := a_tracker
			logger := a_logger
			create state_lock.make
			create session_id.make_empty
			create last_event.make_empty
			started_at_ms := clock.monotonic_milliseconds
			create stall_timer.make (a_config.stall_timeout_ms)
		ensure
			issue_set: issue = a_issue
			attempt_copied:
				(attached a_attempt as source implies
					attached attempt as stored and then stored.item = source.item) and then
				(a_attempt = Void implies attempt = Void)
			workflow_set: workflow = a_workflow
			config_set: config = a_config
			tracker_set: tracker = a_tracker
			logger_set: logger = a_logger
			clock_initialized: started_at_ms >= 0
			empty_session: session_id.is_empty
		end

feature -- Status snapshots

	started_at_ms: INTEGER_64

	stall_detected: BOOLEAN
			-- Inspect only after joining this attempt.
		require
			worker_finished: terminated
		do
			Result := stall_timer.detected
		end

	current_session_id: STRING_32
		local
			locked, retried: BOOLEAN
		do
			if retried then
				create Result.make_empty
			else
				state_lock.lock
				locked := True
				Result := session_id.twin
				check snapshot_not_aliased: Result /= session_id end
				state_lock.unlock
				locked := False
			end
		rescue
			if locked then state_lock.unlock end
			logger.error_last_exception ("worker_read_session_id_failed")
			retried := True
			retry
		end

	current_turn_count: INTEGER
		local
			locked, retried: BOOLEAN
		do
			if not retried then
				state_lock.lock
				locked := True
				Result := turn_count
				state_lock.unlock
				locked := False
			end
		ensure
			non_negative: Result >= 0
		rescue
			if locked then state_lock.unlock end
			logger.error_last_exception ("worker_read_turn_count_failed")
			retried := True
			retry
		end

	last_event_name: STRING_32
		local
			locked, retried: BOOLEAN
		do
			if retried then
				create Result.make_empty
			else
				state_lock.lock
				locked := True
				Result := last_event.twin
				check snapshot_not_aliased: Result /= last_event end
				state_lock.unlock
				locked := False
			end
		rescue
			if locked then state_lock.unlock end
			logger.error_last_exception ("worker_read_last_event_failed")
			retried := True
			retry
		end

	input_tokens: INTEGER_64
		local
			locked, retried: BOOLEAN
		do
			if not retried then
				state_lock.lock
				locked := True
				Result := input_token_count
				state_lock.unlock
				locked := False
			end
		ensure
			non_negative: Result >= 0
		rescue
			if locked then state_lock.unlock end
			logger.error_last_exception ("worker_read_input_tokens_failed")
			retried := True
			retry
		end

	output_tokens: INTEGER_64
		local
			locked, retried: BOOLEAN
		do
			if not retried then
				state_lock.lock
				locked := True
				Result := output_token_count
				state_lock.unlock
				locked := False
			end
		ensure
			non_negative: Result >= 0
		rescue
			if locked then state_lock.unlock end
			logger.error_last_exception ("worker_read_output_tokens_failed")
			retried := True
			retry
		end

	total_tokens: INTEGER_64
		local
			locked, retried: BOOLEAN
		do
			if not retried then
				state_lock.lock
				locked := True
				Result := total_token_count
				state_lock.unlock
				locked := False
			end
		ensure
			non_negative: Result >= 0
		rescue
			if locked then state_lock.unlock end
			logger.error_last_exception ("worker_read_total_tokens_failed")
			retried := True
			retry
		end

	current_rate_limits: detachable JSON_OBJECT
			-- Independent copy of the most recent rate-limit payload.
		do
			if attached rate_limit_snapshot as snapshot and then
				attached {JSON_OBJECT} json.cloned (snapshot.limits) as limits
			then
				Result := limits
			end
		end

	rate_limit_update_milliseconds: INTEGER_64
		do
			if attached rate_limit_snapshot as snapshot then Result := snapshot.received_ms end
		ensure
			non_negative: Result >= 0
		end

	outcome_snapshot: detachable SYM_WORKER_OUTCOME
		local
			locked, retried: BOOLEAN
		do
			if not retried then
				state_lock.lock
				locked := True
				Result := outcome
				state_lock.unlock
				locked := False
			end
		ensure
			attached_outcome_is_consistent:
				attached Result as value implies value.turn_count >= 0
		rescue
			if locked then state_lock.unlock end
			logger.error_last_exception ("worker_read_outcome_failed")
			retried := True
			retry
		end

feature {SYM_ORCHESTRATOR} -- Telemetry

	rate_limit_snapshot: detachable TUPLE [received_ms, sequence: INTEGER_64; limits: JSON_OBJECT]
			-- Borrow one immutable snapshot. The observer replaces it as a unit.
		local
			locked, retried: BOOLEAN
		do
			if not retried then
				state_lock.lock
				locked := True
				Result := rate_limit_value
				state_lock.unlock
				locked := False
			end
		ensure
			ordered_snapshot: attached Result as update implies update.received_ms >= 0 and update.sequence > 0
		rescue
			if locked then state_lock.unlock end
			logger.error_last_exception ("worker_read_rate_limits_failed")
			retried := True
			retry
		end

feature -- Control

	set_scheduler_checks (a_stop_check, a_finish: FUNCTION [BOOLEAN])
			-- The stop query can run many times. The final callback records this
			-- attempt exactly once and returns whether shutdown preceded it.
		require
			before_launch: is_launchable
		do
			stop_check := a_stop_check
			finish_check := a_finish
		ensure
			stop_callback_installed: stop_check = a_stop_check
			finish_callback_installed: finish_check = a_finish
		end

	finalization_recorded: BOOLEAN
			-- False if the thread died before the scheduler acknowledged its result.

	finished_after_stop: BOOLEAN
			-- Read only after join. A later poll must not admit a late answer.

	set_stall_timeout (a_timeout_ms: INTEGER_64)
		do
			stall_timer.set_timeout (a_timeout_ms)
		end

	cancel
		local
			active_runner: detachable SYM_AGENT_RUNNER
			locked, retried: BOOLEAN
		do
			if not retried then
				state_lock.lock
				locked := True
				cancel_requested := True
				active_runner := runner
				check cancellation_recorded: cancel_requested end
				state_lock.unlock
				locked := False
				if attached active_runner as value then value.cancel end
			end
		rescue
			if locked then state_lock.unlock end
			logger.error_last_exception ("worker_cancel_failed")
			retried := True
			retry
		end

feature {NONE} -- Thread execution

	stop_check, finish_check: detachable FUNCTION [BOOLEAN]

	execute
		do
			run_attempt
				-- Order the final outcome with request_stop using the same
				-- mutex as admission. No clock comparison or polling delay.
			if attached finish_check as finish then
				finished_after_stop := finish.item ([])
				finalization_recorded := True
			end
		ensure then
			acknowledged_if_bound: finalization_recorded = (finish_check /= Void)
			late_requires_acknowledgement: finished_after_stop implies finalization_recorded
		end

	run_attempt
		local
			new_runner: SYM_AGENT_RUNNER
			caught: detachable EXCEPTION
			cancel_now, locked, retried: BOOLEAN
		do
			if not retried then
				create new_runner.make_with_logger (logger)
				state_lock.lock
				locked := True
				runner := new_runner
				cancel_now := cancel_requested
				state_lock.unlock
				locked := False
				new_runner.set_event_handler (agent receive_event)
				new_runner.set_stall_timer (stall_timer)
				new_runner.set_stop_check (stop_check)
				if cancel_now then new_runner.cancel end
				new_runner.run (issue, attempt, workflow, config, tracker)
				state_lock.lock
				locked := True
				outcome := new_runner.outcome
				if attached outcome as final_outcome then
					session_id := final_outcome.session_id.twin
					turn_count := final_outcome.turn_count
				end
				runner := Void
				state_lock.unlock
				locked := False
			end
		rescue
			caught := {EXCEPTION_MANAGER}.last_exception
			if locked then
				state_lock.unlock
				locked := False
			end
			record_unexpected_failure_safely
			logger.error_captured_exception_type ("worker_execute_failed", caught)
			retried := True
			retry
		end

	receive_event (a_event: SYM_AGENT_EVENT)
		local
			context: SYM_LOG_CONTEXT
			fields: JSON_OBJECT
			message: STRING_32
			current_session: STRING_32
			current_input, current_output, current_total: INTEGER_64
			update: like rate_limit_snapshot
			locked, retried: BOOLEAN
		do
			if not retried then
				if attached a_event.rate_limits as limits and then attached {JSON_OBJECT} json.cloned (limits) as copied_limits then
					update := [a_event.rate_limit_received_ms, a_event.rate_limit_sequence, copied_limits]
				end
				state_lock.lock
				locked := True
				if update /= Void then rate_limit_value := update end
				last_event := a_event.event.twin
				if a_event.event.same_string ("session_started") and attached a_event.message as value then
					session_id := value.twin
					turn_count := turn_count + 1
				elseif a_event.total_tokens > 0 or else a_event.input_tokens > 0 or else a_event.output_tokens > 0 then
					input_token_count := a_event.input_tokens
					output_token_count := a_event.output_tokens
					total_token_count := a_event.total_tokens
				end
				current_session := session_id.twin
				current_input := input_token_count
				current_output := output_token_count
				current_total := total_token_count
				check
					turn_count_non_negative: turn_count >= 0
					usage_non_negative: current_input >= 0 and current_output >= 0 and current_total >= 0
					ordered_update: attached rate_limit_value as received implies received.received_ms >= 0 and received.sequence > 0
				end
				state_lock.unlock
				locked := False
				create context.make_with_values (issue.id, issue.identifier, current_session)
				create fields.make_empty
				if attached a_event.codex_app_server_pid as pid then fields.put_string (pid, "codex_app_server_pid") end
				fields.put_integer (current_input, "input_tokens")
				fields.put_integer (current_output, "output_tokens")
				fields.put_integer (current_total, "total_tokens")
				if attached a_event.message as value then message := value else message := a_event.event end
				logger.info_with_fields (a_event.event, message, context, fields)
			end
		rescue
			if locked then state_lock.unlock end
			logger.error_last_exception_type ("worker_receive_event_failed")
			retried := True
			retry
		end

	record_unexpected_failure_safely
			-- Publish a retryable worker outcome without allowing rescue cleanup to fail.
		local
			locked, retried: BOOLEAN
		do
			if not retried then
				state_lock.lock
				locked := True
				if outcome = Void then
					outcome := create {SYM_WORKER_OUTCOME}.make_failure (
						create {SYM_ERROR}.make ("worker_thread_error", "Unexpected worker thread failure"),
						True, False, session_id, turn_count, issue)
				end
				runner := Void
				state_lock.unlock
				locked := False
			end
		rescue
			if locked then state_lock.unlock end
			logger.error_last_exception ("worker_record_failure_failed")
			retried := True
			retry
		end

feature {NONE} -- Attempt snapshot

	issue: SYM_ISSUE

	attempt: detachable INTEGER_64_REF

	workflow: SYM_WORKFLOW

	config: SYM_CONFIG

	tracker: SYM_TRACKER_GATEWAY

	logger: SYM_LOGGER

	runner: detachable SYM_AGENT_RUNNER

	outcome: detachable SYM_WORKER_OUTCOME

	state_lock: MUTEX

	cancel_requested: BOOLEAN

	stall_timer: SYM_CODEX_STALL_TIMER

	session_id, last_event: STRING_32

	turn_count: INTEGER

	input_token_count, output_token_count, total_token_count: INTEGER_64

	rate_limit_value: like rate_limit_snapshot

	json: SYM_JSON once create Result end

	clock: SYM_CLOCK
		once
			create Result
		end

invariant
	started_at_non_negative: started_at_ms >= 0
	positive_attempt: attached attempt as value implies value.item >= 1

end
