note
	testing: "execution/serial/symphony"

class
	TEST_SYM_WINDOWS_LAUNCH

inherit
	EQA_TEST_SET

feature -- Tests

	test_slow_comment_check_allows_other_launches
			-- A blocked file read must not occupy the inheritable-handle window.
		local
			entered, resume_check: SEMAPHORE
			other, publication: WORKER_THREAD
			probe: SYM_TEST_LAUNCH_PROBE
			shell: SYM_TEST_COMMENT_SHELL
			args: ARRAYED_LIST [READABLE_STRING_GENERAL]
			cwd: PATH
			finished: BOOLEAN
			remaining: INTEGER
		do
			if {PLATFORM}.is_windows then
				create entered.make (0)
				create resume_check.make (0)
				create shell.make_with_logger ({SYM_LOGGER}.default_logger)
				create args.make (0)
				create cwd.make_current
				create publication.make (agent shell.run_for_completion ("gh", args, cwd, 500,
					agent blocked_check (entered, resume_check), Void))
				create probe.make_probe (Void)
				create other.make (agent probe.attempt)
				publication.launch
				from remaining := 500 until remaining = 0 or else entered.try_wait loop
					(create {EXECUTION_ENVIRONMENT}).sleep (10_000_000)
					remaining := remaining - 1
				end
				other.launch
				finished := other.join_with_timeout (2_000)
				resume_check.post
				assert ("both threads released", publication.join_with_timeout (5_000) and then other.join_with_timeout (5_000))
				assert ("unrelated launch reached native setup during the check", remaining > 0 and finished and probe.setup_failed)
				assert ("denied check skipped launch", shell.last_launch_skipped and not shell.setup_attempted)
			end
		end

	test_cancel_during_app_server_launch
			-- Cancel while queued on Windows, then cancel after native creation
			-- just before a listener fault on either platform.
		local
			file: RAW_FILE
			folder: DIRECTORY
			store: SYM_WORKFLOW_STORE
			runner: SYM_TEST_LAUNCH_RUNNER
			issue: SYM_ISSUE
			gateway: SYM_TRACKER_GATEWAY
			holder: SYM_TEST_LAUNCH_PROBE
			worker: WORKER_THREAD
			manager: SYM_WORKSPACE_MANAGER
			service: SYM_TEST_ORCHESTRATOR
		do
			create file.make_open_temporary
			create folder.make_with_path (file.path.absolute_path.appended_with_extension ("cancel"))
			folder.create_dir
			file.put_string ("---%Ntracker: {kind: memory, active_states: [Todo], terminal_states: [Done]}%N")
			file.put_string ("workspace: {root: '" + {UTF_CONVERTER}.utf_32_string_to_utf_8_string_8 (folder.path.name) + "'}%N---%NOffline test")
			file.close
			create store.make (file.path)
			if attached store.config as config and then attached store.workflow as workflow then
				create issue.make ("test", "CANCEL-1", "Launch cancellation", "Todo")
				create gateway.make (create {SYM_MEMORY_TRACKER}.make)
				if {PLATFORM}.is_windows then
					create runner.make_for_launch
					create worker.make (agent runner.run (issue, Void, workflow, config, gateway))
					create holder.make_probe (agent cancel_while_waiting (worker, runner))
					holder.attempt
					assert ("app-server reached occupied launch slot", waited_for_setup)
					assert ("runner joined", worker.join_with_timeout (8_000))
					assert ("cancelled launch skipped", attached runner.launcher.child as queued and then not queued.launched)
					assert ("cancelled before launch", cancelled_and_stopped (runner))

						-- The scheduler may still be polling. Only request_stop
						-- has run, and the worker has not received cancel.
					create service.make (store, {SYM_LOGGER}.default_logger)
					create runner.make_for_launch
					runner.set_stop_check (agent service.is_stop_requested)
					create worker.make (agent runner.run (issue, Void, workflow, config, gateway))
					create holder.make_probe (agent stop_while_waiting (worker, runner.launcher.starting, service))
					holder.attempt
					assert ("stopping worker reached occupied slot", waited_for_setup)
					assert ("stopping worker joined", worker.join_with_timeout (8_000))
					assert ("stop suppressed native creation", attached runner.launcher.child as blocked and then
						not blocked.launched)
					assert ("stop reported cancellation", cancelled_and_stopped (runner))
				end
				create runner.make_for_launch
				runner.set_stop_check (agent cancel_during_stop_check (runner))
				runner.run (issue, Void, workflow, config, gateway)
				assert ("cancel during stop check vetoed launch", attached runner.launcher.child as revoked and then
					not revoked.launched and then cancelled_and_stopped (runner))

				create runner.make_for_launch
				runner.run (issue, Void, workflow, config, gateway)
				assert ("partial launch reaped", attached runner.launcher.child as spawned and then
					spawned.launched and then spawned.termination_attempts = 1 and then spawned.cleanup_complete)
				assert ("cancelled during launch", cancelled_and_stopped (runner))
				create manager.make
				manager.remove_for_issue (issue.identifier, config)
			else
				assert ("valid workflow", False)
			end
			folder.delete
			file.delete
		end

	test_revoked_comment_waiting_for_launch
		do
			if {PLATFORM}.is_windows then check_comment_revocation (True) end
		end

	test_revoked_comment_after_preflight
		do
			check_comment_revocation (False)
		end

	test_launch_serialization_and_recovery
			-- While one launcher is inside platform setup, a second thread can
			-- reach its start callback but must wait to perform its own setup.
		local
			first, second: SYM_TEST_LAUNCH_PROBE
			starting: SEMAPHORE
			other: WORKER_THREAD
		do
			if {PLATFORM}.is_windows then
				create starting.make (0)
				create second.make_probe (Void)
				second.set_on_start_handler (agent starting.post)
				create other.make (agent second.attempt)
				create first.make_probe (agent overlap_launch (other, starting))
				first.attempt
				assert ("first launch failed during setup", first.setup_failed)
				assert ("second launch reached start but could not finish setup", waited_for_setup)
				assert ("failed launch released the other thread", other.join_with_timeout (5_000) and then second.setup_failed)
			end
		end

feature {NONE} -- Synchronization

	check_comment_revocation (a_contended: BOOLEAN)
			-- Exercise both a blocked launch and revocation immediately before
			-- a successful first attempt to acquire the slot.
		local
			workflow: RAW_FILE
			log_file: PLAIN_TEXT_FILE
			store: SYM_WORKFLOW_STORE
			logger: SYM_LOGGER
			shell: SYM_TEST_COMMENT_SHELL
			tracker: SYM_TEST_POST_TRACKER
			publisher: SYM_TEST_COMPLETION_PUBLISHER
			holder: SYM_TEST_LAUNCH_PROBE
			worker: WORKER_THREAD
			guard, allowed: FUNCTION [BOOLEAN]
			context: SYM_LOG_CONTEXT
		do
			create workflow.make_open_temporary
			workflow.put_string ("---%Ntracker:%N  kind: github%N  provider: {repository: offline/project, comment_on_completion: true}%N")
			workflow.put_string ("  active_states: [open]%N  terminal_states: [closed]%N---%NOffline test")
			workflow.close
			create store.make (workflow.path)
			create log_file.make_open_temporary
			log_file.close
			create logger.make (log_file.path)
			create shell.make_with_logger (logger)
			create tracker.make_with_runner (shell)
			create publisher.make (logger)
			if attached store.config as config then
				tracker.validate_config (config)
				guard := publisher.post_guard (config)
				allowed := publisher.launch_guard
				assert ("permission at handoff", guard.item ([]))
				create context.make_with_values ("37", "offline/project#37", Void)
				if a_contended then
					create worker.make (agent tracker.post_comment (37, "offline answer", context, guard, allowed))
					create holder.make_probe (agent revoke_while_waiting (worker, shell.starting, publisher))
					holder.attempt
					assert ("POST reached the occupied launch slot", waited_for_setup)
					assert ("publisher released", worker.join_with_timeout (5_000))
				else
					shell.set_before_acquire (agent publisher.invalidate)
					tracker.post_comment (37, "offline answer", context, guard, allowed)
				end
				assert ("revoked while workflow bytes match", config.workflow_is_current and then not guard.item ([]))
				assert ("no native launch", shell.last_launch_skipped and not shell.setup_attempted and not shell.last_result.launched)
				assert ("body removed", shell.body_present and then attached shell.body_file as body and then not body.exists)
				log_file.open_read
				log_file.read_stream (log_file.count)
				log_file.close
				assert ("logged only a skip", log_file.last_string.has_substring ("completion_skipped") and then
					not log_file.last_string.has_substring ("github_comment_"))
			else
				assert ("valid workflow", False)
			end
			log_file.delete
			workflow.delete
		end

	blocked_check (a_entered, a_release: SEMAPHORE): BOOLEAN
		do
			a_entered.post
			a_release.wait
			Result := False
		end

	waited_for_setup: BOOLEAN

	cancel_during_stop_check (a_runner: SYM_TEST_LAUNCH_RUNNER): BOOLEAN
			-- The scheduler is still running, but a reconciliation cancelled
			-- this attempt while its native guard was checking for stop.
		do
			if a_runner.launcher.child /= Void then a_runner.cancel end
			Result := False
		end

	stop_while_waiting (a_worker: WORKER_THREAD; a_starting: SEMAPHORE; a_service: SYM_ORCHESTRATOR)
		do
			overlap_launch (a_worker, a_starting)
			a_service.request_stop
		end

	cancel_while_waiting (a_worker: WORKER_THREAD; a_runner: SYM_TEST_LAUNCH_RUNNER)
		do
			overlap_launch (a_worker, a_runner.launcher.starting)
			a_runner.cancel
		end

	cancelled_and_stopped (a_runner: SYM_TEST_LAUNCH_RUNNER): BOOLEAN
		do
			Result := attached a_runner.client as client and then not client.has_live_process and then
				attached a_runner.outcome as info and then not info.should_retry and then
				attached info.error as failure and then failure.code.same_string ("agent_cancelled")
		end

	revoke_while_waiting (a_worker: WORKER_THREAD; a_starting: SEMAPHORE; a_publisher: SYM_COMPLETION_PUBLISHER)
		do
			overlap_launch (a_worker, a_starting)
			a_publisher.invalidate
		end

	overlap_launch (a_other: WORKER_THREAD; a_starting: SEMAPHORE)
		local
			env: EXECUTION_ENVIRONMENT
			remaining: INTEGER
		do
			waited_for_setup := False
			a_other.launch
			if a_other.is_last_launch_successful then
				create env
				from remaining := 500 until remaining = 0 or else a_starting.try_wait loop
					env.sleep (10_000_000)
					remaining := remaining - 1
				end
				waited_for_setup := remaining > 0 and then not a_other.join_with_timeout (250)
			end
		end

end
