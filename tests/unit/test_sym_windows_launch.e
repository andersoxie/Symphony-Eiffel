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
					agent blocked_check (entered, resume_check)))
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

	test_revoked_comment_waiting_for_launch
			-- A publisher can pass its final issue check, then wait inside
			-- platform_launch while another child owns the creation mutex.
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
			guard: FUNCTION [BOOLEAN]
			context: SYM_LOG_CONTEXT
		do
			if {PLATFORM}.is_windows then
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
					assert ("permission at handoff", guard.item ([]))
					create context.make_with_values ("37", "offline/project#37", Void)
					create worker.make (agent tracker.post_comment (37, "offline answer", context, guard))
					create holder.make_probe (agent revoke_while_waiting (worker, shell.starting, publisher))
					holder.attempt
					assert ("POST reached the occupied launch slot", waited_for_setup)
					assert ("publisher released", worker.join_with_timeout (5_000))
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

	blocked_check (a_entered, a_release: SEMAPHORE): BOOLEAN
		do
			a_entered.post
			a_release.wait
			Result := False
		end

	waited_for_setup: BOOLEAN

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
