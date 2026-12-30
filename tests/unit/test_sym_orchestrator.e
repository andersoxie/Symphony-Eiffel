note
	testing: "execution/serial/symphony"

class
	TEST_SYM_ORCHESTRATOR

inherit
	EQA_TEST_SET

feature -- Publication lifecycle

	test_stop_during_tracker_read
		local
			file: RAW_FILE
			service: SYM_TEST_STOP_SERVICE
		do
			create file.make_open_temporary
			file.put_string ("---%Ntracker: {kind: memory, active_states: [open], terminal_states: [closed]}%N---%NOffline test")
			file.close
			across <<False, True>> as with_retries loop
				create service.make (create {SYM_WORKFLOW_STORE}.make (file.path), create {SYM_LOGGER}.make_stdout)
				assert ("service configured", service.is_ready)
				if with_retries.item then service.enable_retries end
				service.run
				assert ("no worker launched from late fetch", not service.attempted_launch)
				assert ("no reads after stop", attached service.reader as reader and then
					not reader.last_issues.is_empty and then
					(if with_retries.item then reader.retry_reads = 1 and reader.candidate_reads = 0
					else reader.retry_reads = 0 and reader.candidate_reads = 1 end))
				assert ("all claims released", service.retrying_count = 0 and service.claims_released)
			end
			file.delete
		end

	test_scheduler_limits
		local
			file: RAW_FILE
			service: SYM_TEST_ORCHESTRATOR
		do
			create file.make_open_temporary
			file.put_string ("---%Ntracker: {kind: memory, active_states: [open], terminal_states: [closed]}%N")
			file.put_string ("polling: {interval_ms: 9223372036854775807}%Nagent: {max_retry_backoff_ms: 9223372036854775807}%N---%NTest")
			file.close
			create service.make (create {SYM_WORKFLOW_STORE}.make (file.path), create {SYM_LOGGER}.make_stdout)
			file.delete
			assert ("largest delays accepted", service.is_ready)
			assert ("poll does not immediately repeat", service.next_poll_deadline (1) = {INTEGER_64}.max_value)
			assert ("deadline stays in future", service.maximum_retry_deadline = {INTEGER_64}.max_value)
			assert ("retry count does not wrap", service.next_attempt ({INTEGER}.max_value) = {INTEGER}.max_value)
			service.shutdown_workers (False)
			assert ("outstanding retry released", service.completion_state_released)
		end

	test_repository_override_across_reloads
			-- A changed workflow can replace the adapter, but not the CLI selection.
		local
			file: RAW_FILE
			service: SYM_TEST_STOP_SERVICE
			initial, changed: STRING_8
		do
			initial := source.twin
			initial.replace_substring_all ("comment_on_completion: true", "request_timeout_ms: 1000")
			changed := initial.twin
			changed.replace_substring_all ("offline/project", "other/repo")
			changed.replace_substring_all ("1000", "2000")
			create file.make_open_temporary
			file.put_string (initial)
			file.close
			create service.make (create {SYM_WORKFLOW_STORE}.make_with_repository (file.path, "Acme/Lib.V2"), create {SYM_LOGGER}.make_stdout)
			service.allow_launch
			assert_repository_dispatch (service, 1000)
			file.open_write
			file.put_string (changed)
			file.close
			service.reload_workflow
			assert_repository_dispatch (service, 2000)
			file.open_write
			file.put_string ("---%Ntracker: {kind: memory, active_states: [open], terminal_states: [closed]}%N---%NTest")
			file.close
			service.reload_workflow
			assert ("non-GitHub reload rejected", not service.is_ready and then attached service.last_error as failure and then
				failure.code.same_string ("invalid_tracker_config"))
			file.open_write
			file.put_string (initial)
			file.close
			service.reload_workflow
			assert_repository_dispatch (service, 1000)
			file.delete
		end

	test_retry_cleanup_after_workspace_reload
			-- A closed retry must never delete the same key under a replacement root.
		local
			file, data, sentinel: RAW_FILE
			old_root, new_root, original, other: DIRECTORY
			service: SYM_TEST_STOP_SERVICE
			tracker, entry: STRING_8
			cleaned, preserved: BOOLEAN
		do
			create file.make_open_temporary
			create data.make_open_temporary
			data.close
			create old_root.make_with_path (file.path.absolute_path.appended_with_extension ("old"))
			create new_root.make_with_path (file.path.absolute_path.appended_with_extension ("new"))
			old_root.create_dir
			new_root.create_dir
			create original.make_with_path (old_root.path.extended ("ISSUE-37"))
			create other.make_with_path (new_root.path.extended ("ISSUE-37"))
			original.create_dir
			other.create_dir
			create sentinel.make_with_path (other.path.extended ("pending"))
			sentinel.open_write
			sentinel.close
			tracker := "---%Ntracker:%N  kind: json_file%N  active_states: [open]%N  terminal_states: [closed]%N  provider:%N    path: '"
			tracker.append ({UTF_CONVERTER}.utf_32_string_to_utf_8_string_8 (data.path.absolute_path.name))
			tracker.append ("'%Nworkspace:%N  root: '")
			file.put_string (tracker + {UTF_CONVERTER}.utf_32_string_to_utf_8_string_8 (old_root.path.name) + "'%N---%NTest")
			file.close
			create service.make (create {SYM_WORKFLOW_STORE}.make (file.path), create {SYM_LOGGER}.make_stdout)
			service.finish_worker (create {SYM_ISSUE}.make ("37", "ISSUE-37", "Test", "open"))
			file.open_write
			file.put_string (tracker + {UTF_CONVERTER}.utf_32_string_to_utf_8_string_8 (new_root.path.name) + "'%N---%NTest")
			file.close
			service.reload_workflow
			service.process_worker_exits (True)
			assert ("continuation scheduled", service.is_ready and service.retrying_count = 1)
			entry := "[{%"id%":%"37%",%"identifier%":%"ISSUE-37%",%"title%":%"Test%",%"dispatchable%":true,%"state%":%""
			across <<"", entry + "clo", entry + "closed%"}", "{}">> as invalid loop
				data.open_write
				data.put_string (invalid.item)
				data.close
				service.process_due_retries
				assert ("empty, truncated or malformed input requeues without cleanup",
					service.retrying_count = 1 and not service.claims_released and not service.attempted_launch and
					original.exists and sentinel.exists)
			end
			data.open_write
			data.put_string (entry + "open%"}]")
			data.close
			service.process_due_retries
			assert ("failed spawn requeues", service.retrying_count = 1 and service.attempted_launch)
			data.open_write
			data.put_string (entry + "closed%"}]")
			data.close
			service.process_due_retries
			cleaned := not original.exists
			preserved := sentinel.exists
			if sentinel.exists then sentinel.delete end
			if other.exists then other.delete end
			if original.exists then original.delete end
			old_root.delete
			new_root.delete
			file.delete
			data.delete
			assert ("only dispatched workspace removed", cleaned and preserved)
			assert ("terminal retry released", service.retrying_count = 0 and service.claims_released)
		end

	test_workspace_reassignment_across_snapshots
			-- Each snapshot has distinct IDs and identifiers. The previous owner
			-- may still be exiting or waiting to retry after an identifier moves.
		local
			file, data, sentinel: RAW_FILE
			base, root, linked, original: DIRECTORY
			shell: SYM_SHELL_RUNNER
			service: SYM_TEST_STOP_SERVICE
			first, second: SYM_ISSUE
			held: SYM_TEST_EXIT_WORKER
			a_x, a_y, b_x, prefix: STRING_8
			preserved, rename_cancelled: BOOLEAN
		do
			create file.make_open_temporary
			create data.make_open_temporary
			create base.make_with_path (file.path.absolute_path.appended_with_extension ("base"))
			base.create_dir
			create root.make_with_path (base.path.extended ("root"))
			root.create_dir
			create linked.make_with_path (base.path.extended ("linked"))
			create shell.make
			if {PLATFORM}.is_windows then
				shell.run ("cmd.exe", <<"/d", "/c", "mklink", "/J", "linked", "root">>, base.path, 10_000)
			else
				shell.run ("ln", <<"-s", "root", "linked">>, base.path, 10_000)
			end
			assert ("operator root link created", shell.last_result.is_success and then linked.exists)
			create original.make_with_path (root.path.extended ("X"))
			original.create_dir
			create sentinel.make_with_path (original.path.extended ("pending"))
			sentinel.open_write
			sentinel.close
			prefix := "---%Ntracker:%N  kind: json_file%N  active_states: [open]%N  terminal_states: [closed]%N  provider:%N    path: '"
			prefix.append ({UTF_CONVERTER}.utf_32_string_to_utf_8_string_8 (data.path.absolute_path.name))
			prefix.append ("'%Nworkspace:%N  root: '")
			file.put_string (prefix + {UTF_CONVERTER}.utf_32_string_to_utf_8_string_8 (root.path.name) + "'%N---%NTest")
			file.close
			create first.make ("A", "X", "Test", "open")
			create second.make ("B", "Y", "Test", "open")
			a_x := "{%"id%":%"A%",%"identifier%":%"X%",%"title%":%"Test%",%"dispatchable%":true,%"state%":%"open%"}"
			a_y := "{%"id%":%"A%",%"identifier%":%"Y%",%"title%":%"Test%",%"dispatchable%":true,%"state%":%"open%"}"
			b_x := "{%"id%":%"B%",%"identifier%":%"X%",%"title%":%"Test%",%"dispatchable%":true,%"state%":%"open%"}"
			if {PLATFORM}.is_windows or {PLATFORM}.is_mac then b_x.replace_substring_all ("X", "x") end
			data.put_string ("[" + a_y + "," + b_x + "]")
			data.close
			create service.make (create {SYM_WORKFLOW_STORE}.make (file.path), create {SYM_LOGGER}.make_stdout)
			service.allow_launch
			held := service.hold_worker (first)
			service.reconcile_running (True)
			service.poll_and_dispatch (True)
			assert ("X reserved until A reaped", not service.attempted_launch)
			file.open_write
			file.put_string (prefix + {UTF_CONVERTER}.utf_32_string_to_utf_8_string_8 (linked.path.name) + "'%N---%NTest")
			file.close
			service.reload_workflow
			service.poll_and_dispatch (True)
			assert ("X remains reserved through root alias", service.is_ready and not service.attempted_launch)
				-- Reverting the identifier cannot make a late success publishable.
			data.open_write
			data.put_string ("[" + a_x + "]")
			data.close
			service.reconcile_running (True)
			held.release_worker
			held.join
			rename_cancelled := held.cancellation_sent and service.retry_requested ("A")
			service.process_worker_exits (True)
			data.open_write
			data.put_string ("[" + a_y + "," + b_x + "]")
			data.close
			service.poll_and_dispatch (True)
			assert ("B takes over idle X", service.running_count = 1 and service.retrying_count = 1)
			data.open_write
			data.put_string ("[" + a_x + "]")
			data.close
			service.process_due_retries
			assert ("retry cannot race B in X", service.running_count = 1 and service.retrying_count = 1)
			service.process_worker_exits (False)
			data.open_write
			data.close
			service.process_due_retries
			assert ("refresh failure retained A", service.retrying_count = 1)
			a_y.replace_substring_all ("open", "closed")
			data.open_write
			data.put_string ("[" + a_y + "," + b_x + "]")
			data.close
			service.process_due_retries
			preserved := sentinel.exists
			assert ("released A", service.claims_released)
				-- Both pending retries have changed workspace. Neither may
				-- wait indefinitely for the other retry to release it.
			service.finish_worker (first)
			service.finish_worker (second)
			service.process_worker_exits (True)
			a_y.replace_substring_all ("closed", "open")
			data.open_write
			data.put_string ("[" + a_y + "," + b_x + "]")
			data.close
			service.process_due_retries
			assert ("swap completed", service.running_count = 2 and service.retrying_count = 0)
			service.process_worker_exits (False)
			if sentinel.exists then sentinel.delete end
			if original.exists then original.delete end
				-- Remove the link alone. Never recurse through it.
			if {PLATFORM}.is_windows then
				linked.delete
			else
				shell.run ("unlink", <<"linked">>, base.path, 10_000)
				assert ("root link removed", shell.last_result.is_success)
			end
			root.delete
			base.delete
			file.delete
			data.delete
			assert ("rename cancelled and retained retry after revert", rename_cancelled)
			assert ("cleanup entitlement never returned to A", preserved and service.claims_released)
		end

	test_stop_drains_finished_worker_only
		do
			exercise_stop (False, False, False, False)
		end

	test_finalization_order
		local
			file: RAW_FILE
			service: SYM_TEST_ORCHESTRATOR
			publisher: SYM_TEST_COMPLETION_PUBLISHER
			logger: SYM_LOGGER
		do
			create file.make_open_temporary
			file.put_string (source)
			file.close
			create logger.make_stdout
			across <<False, True>> as stopping loop
				create service.make (create {SYM_WORKFLOW_STORE}.make (file.path), logger)
				create publisher.make (logger)
				service.install_publisher (publisher)
				publisher.launch
				service.reap_reversed (stopping.item)
				assert ("B then A regardless of dispatch or join order", publisher.delivery_count = 2 and then
					attached publisher.last_answer as answer and then answer.same_string ("A"))
				assert ("accounted for all exits", service.total_tokens = 15)
				assert ("released completed and unreported IDs after drain", service.completion_state_released)
				service.interrupt_retry_refresh
				assert ("aborted refresh released its in-progress claim", service.completion_state_released)
			end
			file.delete
		end

	test_stop_after_snapshot_before_join
		do
			exercise_stop (False, False, False, True)
		end

	test_terminal_cleanup_during_stop
		do
			exercise_stop (True, False, False, False)
			exercise_stop (True, True, False, False)
		end

	test_worker_finishes_while_stopped_poll_is_blocked
		do
			exercise_stop (False, False, True, False)
		end

feature -- Telemetry

	test_delayed_rate_limit_callbacks
		local
			file: RAW_FILE
			service: SYM_TEST_ORCHESTRATOR
			client: SYM_TEST_RATE_CLIENT
			first, second: SYM_TEST_EXIT_WORKER
			older, newer, usage: SYM_AGENT_EVENT
			json: SYM_JSON
		do
			create file.make_open_temporary
			file.put_string (source)
			file.close
			create service.make (create {SYM_WORKFLOW_STORE}.make (file.path), create {SYM_LOGGER}.make_stdout)
			first := service.telemetry_worker ("first")
			second := service.telemetry_worker ("second")
			create client.make
			create json
				-- A reader can parse an old record late. Receipt time wins over
				-- both emission order and the order observers finish callbacks.
			newer := client.rate_event (11, 2)
			older := client.rate_event (10, 1)
			second.receive_event (newer)
			service.capture_worker_rate_limits (second)
			first.receive_event (older)
			service.capture_worker_rate_limits (first)
			assert ("time and payload stay paired", first.rate_limit_update_milliseconds = 10 and then
				attached first.current_rate_limits as limits and then
				attached json.integer_64 (limits, "remaining") as remaining and then remaining.item = 1)
			assert ("late observer cannot replace newer limits", attached service.codex_rate_limits as limits and then
				attached json.integer_64 (limits, "remaining") as remaining and then remaining.item = 2)
				-- Same millisecond, emitted in order but delivered in reverse.
			older := client.rate_event (12, 3)
			newer := client.rate_event (12, 4)
			second.receive_event (newer)
			if attached newer.rate_limits as original then original.put_string ("changed", "extra") end
			service.capture_worker_rate_limits (second)
			first.receive_event (older)
			service.capture_worker_rate_limits (first)
			assert ("stable order and independent payload", attached service.codex_rate_limits as limits and then
				not limits.has_key ("extra") and then
				attached json.integer_64 (limits, "remaining") as remaining and then remaining.item = 4)

				-- Each app-server snapshot fits INTEGER_64. Adding the default
				-- second worker (3 input, 2 output, 5 total) would overflow.
			create usage.make ("notification", Void, "thread/tokenUsage/updated")
			usage.set_usage ({INTEGER_64}.max_value - 2, {INTEGER_64}.max_value - 1, {INTEGER_64}.max_value)
			first.receive_event (usage)
			service.reap_telemetry_pair (first, second)
			assert ("oversized totals saturate", service.input_tokens = {INTEGER_64}.max_value and
				service.output_tokens = {INTEGER_64}.max_value and service.total_tokens = {INTEGER_64}.max_value)
			assert ("both workers released after accounting", service.completion_state_released)
			file.delete
		end

feature {NONE} -- Stop fixture

	exercise_stop (a_terminal, a_self_cleaned, a_delay_poll, a_delay_exit: BOOLEAN)
		local
			file: RAW_FILE
			service: SYM_TEST_ORCHESTRATOR
			publisher: SYM_TEST_COMPLETION_PUBLISHER
			logger: SYM_LOGGER
		do
			create file.make_open_temporary
			file.put_string (source)
			file.close
			create logger.make_stdout
			create service.make (create {SYM_WORKFLOW_STORE}.make (file.path), logger)
			assert ("service configured", service.is_ready)
			if a_terminal then service.request_terminal_cleanup (a_self_cleaned) end
			if a_delay_poll then service.delay_poll_return end
			if a_delay_exit then service.delay_finished_exit end
			create publisher.make (logger)
			service.install_publisher (publisher)
			publisher.launch
			assert ("publisher launched", publisher.is_last_launch_successful)
			service.run
			assert ("publisher drained and joined", publisher.terminated)
			assert ("only pre-stop result delivered", publisher.delivery_count = 1 and then
				attached publisher.last_answer as answer and then answer.same_string ("finished"))
			assert ("cancel active workers before processing exits", service.cancelled_before_handoff)
			assert ("both workers accounted once", service.input_tokens = 6 and service.output_tokens = 4 and service.total_tokens = 10)
			if a_terminal and then not a_self_cleaned then
				assert ("original workspace cleaned once after join while claimed",
					service.cleanup_count = 1 and service.cleaned_after_join)
			else
				assert ("no unnecessary removal", service.cleanup_count = 0)
			end
			assert ("workers and claims released", service.running_count = 0 and service.claims_released)
			assert ("no retries or shutdown errors", service.retrying_count = 0 and service.last_error = Void)
			file.delete
		end

feature -- Publication lifecycle

	test_failed_reload_revokes_before_logging
		local
			file: RAW_FILE
			store: SYM_WORKFLOW_STORE
			service: SYM_TEST_ORCHESTRATOR
			publisher: SYM_TEST_COMPLETION_PUBLISHER
			logger: SYM_TEST_RELOAD_LOGGER
			guard: FUNCTION [BOOLEAN]
			issue: SYM_ISSUE
			rejected: STRING_8
		do
			create file.make_open_temporary
			file.put_string (source)
			file.close
			create store.make (file.path)
			create logger.make_stdout
			create service.make (store, logger)
			create publisher.make (logger)
			service.install_publisher (publisher)
			create issue.make ("37", "offline/project#37", "Test", "open")
			rejected := source.twin
			rejected.replace_substring_all ("offline/project", "invalid-repository")
			across <<"workflow_reload_failed", "workflow_rejected">> as event loop
				if attached store.config as config then
					guard := publisher.post_guard (config)
					assert ("refresh began with permission", guard.item ([]))
					publisher.enqueue (config, config, issue, "waiting")
					logger.observe (file, source, guard)
					file.open_write
					if event.item.same_string ("workflow_reload_failed") then
						file.put_string ("---%Ninvalid: [")
					else
						file.put_string (rejected)
					end
					file.close
					service.reload_workflow
					assert ("expected diagnostic", attached logger.diagnostic as name and then name.same_string_general (event.item))
					assert ("restored while logging", config.workflow_is_current)
					assert ("in-flight write already vetoed", logger.revoked)
					assert ("waiting answer released", publisher.can_dispatch ("37", 0, 1))
					service.reload_workflow
					assert ("new work allowed without reviving old guard", service.is_ready and then not guard.item ([]))
				else
					assert ("valid starting workflow", False)
				end
			end
			file.delete
		end

feature {NONE} -- Fixture

	assert_repository_dispatch (a_service: SYM_TEST_STOP_SERVICE; a_timeout: INTEGER_64)
		local
			runner: SYM_FAKE_SHELL_RUNNER
			adapter: SYM_GITHUB_TRACKER
		do
			if a_service.is_ready and then attached a_service.effective_config as config and then attached a_service.tracker as gateway then
				create runner.make
				create adapter.make_with_runner (runner)
				adapter.validate_config (config)
				gateway.replace_adapter (adapter)
				runner.enqueue_success ("[[{%"id%":101,%"number%":37,%"title%":%"Test%",%"state%":%"open%"}]]")
				a_service.poll_and_dispatch (False)
				assert ("current settings and selected repository", runner.call_count = 1 and then runner.timeouts.last = a_timeout and then
					across runner.arguments as arg some arg.item.starts_with ("/repos/acme/lib.v2/issues?") end)
				assert ("worker dispatched", a_service.running_count = 1)
				a_service.process_worker_exits (False)
				assert ("worker and claim released", a_service.running_count = 0 and a_service.claims_released)
			else
				assert ("GitHub workflow accepted", False)
			end
		end

	source: STRING_8 = "[
		---
		tracker:
		  kind: github
		  provider: {repository: offline/project, comment_on_completion: true}
		  active_states: [open]
		  terminal_states: [closed]
		---
		Offline test
	]"

end
