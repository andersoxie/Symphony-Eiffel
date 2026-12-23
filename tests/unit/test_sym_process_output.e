note
	testing: "execution/serial/symphony"

class
	TEST_SYM_PROCESS_OUTPUT

inherit
	EQA_TEST_SET

feature -- Capture tests

	test_default_capture_limit
		local
			capture: SYM_PROCESS_OUTPUT
		do
			create capture.make
			assert ("default limit preserved", capture.max_capture_bytes = 65_536)
			assert ("initially empty", capture.output_snapshot.is_empty and capture.error_snapshot.is_empty)
			assert ("initially complete", not capture.has_overflowed)
		end

	test_capture_boundaries_and_independent_streams
		local
			capture: SYM_PROCESS_OUTPUT
		do
			create capture.make_with_limit (4)
			capture.append_output ("ab")
			capture.append_output ("cd")
			capture.append_error ("wxyz")
			capture.append_output ("")
			assert ("stdout exact boundary", capture.output_snapshot.same_string ("abcd"))
			assert ("stderr independent boundary", capture.error_snapshot.same_string ("wxyz"))
			assert ("exact limits complete", not capture.has_overflowed)
			capture.append_error ("q")
			assert ("stderr overflow recorded", capture.has_overflowed)
			assert ("stderr remains bounded", capture.error_snapshot.same_string ("wxyz"))
		end

	test_overflow_is_sticky
		local
			capture: SYM_PROCESS_OUTPUT
		do
			create capture.make_with_limit (4)
			capture.append_output ("abcdef")
			assert ("partial chunk retained", capture.output_snapshot.same_string ("abcd"))
			assert ("partial chunk overflow recorded", capture.has_overflowed)
			capture.append_error ("x")
			capture.append_output ("")
			assert ("later appends preserve overflow", capture.has_overflowed)
			assert ("stderr retained after stdout overflow", capture.error_snapshot.same_string ("x"))
		end

	test_snapshot_independence
		local
			capture: SYM_PROCESS_OUTPUT
			output, errors: STRING_8
		do
			create capture.make_with_limit (4)
			capture.append_output ("ab")
			capture.append_error ("xy")
			output := capture.output_snapshot
			errors := capture.error_snapshot
			output.wipe_out
			errors.append ("z")
			capture.append_output ("c")
			assert ("stdout snapshot cannot mutate storage", capture.output_snapshot.same_string ("abc"))
			assert ("stderr snapshot cannot mutate storage", capture.error_snapshot.same_string ("xy"))
			assert ("snapshot changes do not overflow", not capture.has_overflowed)
		end

feature -- Completion cleanup

	test_completion_waits_for_confirmed_exit
		local
			runner: SYM_TEST_DELAYED_EXIT_SHELL
			cwd: PATH
			args: ARRAYED_LIST [READABLE_STRING_GENERAL]
		do
			create cwd.make_current
			create args.make (0)
			across <<False, True>> as raises loop
				create runner.make_delayed (raises.item)
				runner.run_for_completion ("gh", args, cwd, 100, Void, Void)
				assert ("retry a rejected kill only", runner.child.termination_attempts = 2)
				assert ("poll for natural exit even when kill raises", runner.child.waits_after_rejection = 1)
				assert ("keep ownership after accepted kill", runner.child.waits_after_kill = 2 and then runner.child.has_exited)
				assert ("late exit does not turn failure into success", not runner.last_result.is_success)
				assert ("distinguish timeout from exception", runner.last_result.timed_out = not raises.item)
			end
		end

	test_hook_waits_for_confirmed_exit
			-- A workspace must not be handed to the next attempt with a live writer.
		local
			file: RAW_FILE
			store: SYM_WORKFLOW_STORE
			cwd: PATH
			runner: SYM_TEST_DELAYED_EXIT_SHELL
		do
			create cwd.make_current
			create file.make_open_temporary
			file.put_string ("---%Ntracker: {kind: memory, active_states: [Todo], terminal_states: [Done]}%N---%NOffline test")
			file.close
			create store.make (file.path)
			check attached store.config as config then
				across <<False, True>> as raises loop
					create runner.make_delayed (raises.item)
					runner.run_workflow_hook ("offline", cwd, config, Void)
					assert ("retry rejected termination", runner.child.termination_attempts = 2 and
						runner.child.waits_after_rejection = 1)
					assert ("hook and listeners exited before return", runner.child.waits_after_kill = 2 and
						runner.child.has_exited and not runner.child.is_running)
					assert ("still failed", not runner.last_result.is_success and
						runner.last_result.timed_out = not raises.item)
				end
			end
			file.delete
		end

	test_completion_reaps_partial_launch
		local
			runner: SYM_TEST_PARTIAL_SHELL
			cwd: PATH
			executable: STRING_32
			args: ARRAYED_LIST [READABLE_STRING_GENERAL]
		do
			create cwd.make_current
			create args.make (4)
			if {PLATFORM}.is_windows then
				executable := "powershell.exe"
				args.extend ("-NoProfile")
				args.extend ("-NonInteractive")
				args.extend ("-Command")
				args.extend ("Start-Sleep -Seconds 30")
			else
				executable := "/bin/sleep"
				args.extend ("30")
			end
			create runner.make
			across <<False, True>> as timer_failure loop
				if timer_failure.item then runner.break_timer end
					-- Exercise bounded cleanup first so a regression fails before
					-- entering the publisher's wait for confirmed exit.
				runner.run (executable, args, cwd, 5_000)
				assert ("bounded cleanup reaped child and listeners", attached runner.child as first and then
					first.launched and then first.cleanup_complete)
				runner.run_for_completion (executable, args, cwd, 5_000, Void, Void)
				assert ("publisher reaped child and listeners", attached runner.child as second and then
					second.launched and then second.cleanup_complete)
				assert ("startup failure reported", not runner.last_result.launched and then
					runner.last_result.error_output.same_string ("unexpected process launch failure"))
			end
		end

feature -- Real process tests

	test_shell_runner_stops_child_before_logging_launch_failure
		local
			runner: SYM_TEST_POST_LAUNCH_SHELL
			observer: SYM_TEST_PROCESS_LOGGER
			cwd: PATH
			script: STRING_32
		do
			create observer.make_stdout
			create runner.make_observed (observer)
			create cwd.make_current
			if {PLATFORM}.is_windows then
				script := "Start-Sleep -Seconds 30"
			else
				script := "exec sleep 30"
			end
			runner.run_hook (script, cwd.absolute_path, 10_000)

			assert ("launch callback saw a live child", observer.running_at_failure)
			assert ("one failure logged", observer.error_count = 1)
			assert ("native child reaped before error write", observer.exited_at_error)
			assert ("only original exception class logged", attached observer.error_message as m and then m.same_string ("DEVELOPER_EXCEPTION"))
			assert ("generic failure returned", not runner.last_result.is_success and then
				runner.last_result.error_output.same_string ("unexpected process launch failure"))
		end

	test_named_executable_with_arguments_and_working_directory
		local
			runner: SYM_SHELL_RUNNER
			env: EXECUTION_ENVIRONMENT
			host_cwd, fixture: PATH
			executable: STRING_32
			args: ARRAYED_LIST [READABLE_STRING_GENERAL]
		do
			create env
			host_cwd := env.current_working_path
			fixture := host_cwd.extended ("tests").extended ("fixtures").extended ("integration")
			create args.make (3)
			if {PLATFORM}.is_windows then
				executable := "findstr.exe"
				args.extend ("/L")
				args.extend ("/C:Exercise the fake app server")
			else
				executable := "grep"
				args.extend ("-F")
				args.extend ("Exercise the fake app server")
			end
			args.extend ("issues.json")
			create runner.make
			runner.run (executable, args, fixture, 10_000)
			assert ("named program runs in fixture directory", runner.last_result.is_success)
			assert ("spaced search argument preserved", runner.last_result.output.has_substring ("Exercise the fake app server"))
			assert ("host working directory preserved", env.current_working_path.is_equal (host_cwd))
		end

	test_shell_runner_large_output_and_overflow
		local
			large_runner, small_runner: SYM_SHELL_RUNNER
			cwd: PATH
			script: STRING_32
		do
			create cwd.make_current
			if {PLATFORM}.is_windows then
				script := "[Console]::Out.Write(('x' * 70000))"
			else
				script := "printf '%%070000d' 0"
			end
			create large_runner.make_with_output_limit (70_010)
			large_runner.run_hook (script, cwd.absolute_path, 10_000)
			assert ("large process succeeded", large_runner.last_result.is_success)
			assert ("more than legacy limit preserved", large_runner.last_result.output.count = 70_000)
			assert ("large process complete", not large_runner.last_output_truncated)
			create small_runner.make
			small_runner.run_hook (script, cwd.absolute_path, 10_000)
			assert ("hook success retained on truncated output", small_runner.last_result.is_success)
			assert ("default process output bounded", small_runner.last_result.output.count = 65_536)
			assert ("process overflow reported", small_runner.last_output_truncated)
			small_runner.run_hook ("exit 7", cwd.absolute_path, 10_000)
			assert ("next exit status retained", small_runner.last_result.launched and then small_runner.last_result.exit_code = 7)
			assert ("next failure has fresh output", small_runner.last_result.output.is_empty)
			assert ("next run resets truncation", not small_runner.last_output_truncated)
		end

	test_shell_runner_timeout_and_reuse
		local
			runner: SYM_SHELL_RUNNER
			cwd: PATH
			sleep_script, success_script: STRING_32
			child_pid: STRING_8
		do
			create cwd.make_current
			if {PLATFORM}.is_windows then
				sleep_script := "[Console]::Out.Write($PID); Start-Sleep -Seconds 10"
			else
				sleep_script := "printf '%%s' $$; sleep 10"
			end
			create runner.make
			runner.run_hook (sleep_script, cwd.absolute_path, 2_000)
			assert ("sleep launched", runner.last_result.launched)
			assert ("sleep timed out", runner.last_result.timed_out)
			child_pid := runner.last_result.output.twin
			child_pid.left_adjust
			child_pid.right_adjust
			assert ("timed out child recorded PID", child_pid.is_integer_64 and then child_pid.to_integer_64 > 0)
			if {PLATFORM}.is_windows then
				success_script := "if ($null -ne (Get-Process -Id " + child_pid +
					" -ErrorAction SilentlyContinue)) { exit 1 }; [Console]::Out.Write('ok')"
			else
				success_script := "if kill -0 " + child_pid + " 2>/dev/null; then exit 1; fi; printf ok"
			end
			runner.run_hook (success_script, cwd.absolute_path, 10_000)
			assert ("timed out child exited and runner reusable", runner.last_result.is_success)
			assert ("fresh capture after timeout", runner.last_result.output.same_string ("ok"))
			assert ("fresh complete output", not runner.last_output_truncated)
		end

end
