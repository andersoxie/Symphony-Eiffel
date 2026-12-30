note
	description: "Host-shell execution with cwd enforcement, output capture, and timeout."

class
	SYM_SHELL_RUNNER

create
	make,
	make_with_logger,
	make_with_output_limit,
	make_with_output_limit_and_logger

feature {NONE} -- Initialization

	make
		do
			make_with_logger ({SYM_LOGGER}.default_logger)
		ensure
			default_output_limit: output_limit = 65_536
		end

	make_with_logger (a_logger: SYM_LOGGER)
		do
			make_with_output_limit_and_logger (65_536, a_logger)
		ensure
			logger_set: logger = a_logger
			default_limit: output_limit = 65_536
		end

	make_with_output_limit (a_limit: INTEGER)
		require
			positive_limit: a_limit > 0
		do
			make_with_output_limit_and_logger (a_limit, {SYM_LOGGER}.default_logger)
		ensure
			limit_set: output_limit = a_limit.max (1)
			not_launched: not last_result.launched
			not_timed_out: not last_result.timed_out
			initial_exit_code: last_result.exit_code = -1
		end

	make_with_output_limit_and_logger (a_limit: INTEGER; a_logger: SYM_LOGGER)
		require
			positive_limit: a_limit > 0
		do
			logger := a_logger
			output_limit := a_limit.max (1)
			create last_result.make (False, False, -1, "", "")
		ensure
			limit_set: output_limit = a_limit.max (1)
			not_launched: not last_result.launched
			not_timed_out: not last_result.timed_out
			initial_exit_code: last_result.exit_code = -1
		end

feature -- Access

	logger: SYM_LOGGER

	last_result: SYM_PROCESS_RESULT

	output_limit: INTEGER
			-- Independent retained stdout/stderr byte limit for each run.

	last_output_truncated: BOOLEAN
			-- Was stdout or stderr truncated in the last run?

	last_launch_skipped: BOOLEAN
			-- Did the final permission check suppress the last launch?

feature -- Execution

	run_hook (a_script: READABLE_STRING_GENERAL; a_cwd: PATH; a_timeout_ms: INTEGER_64)
			-- Run hook in the host-appropriate noninteractive shell.
		require
			positive_timeout: a_timeout_ms > 0
		do
			run_hook_with_environment (a_script, a_cwd, a_timeout_ms, Void, Void, Void)
		ensure
			result_recorded: last_result /= old last_result
		end

	run_workflow_hook (a_script: READABLE_STRING_GENERAL; a_cwd: PATH; a_config: SYM_CONFIG; a_can_publish: detachable FUNCTION [BOOLEAN])
			-- Keep the trusted workflow directory and this attempt's status local to the hook process.
		require
			positive_timeout: a_config.hook_timeout_ms > 0
		local
			variables: HASH_TABLE [READABLE_STRING_GENERAL, READABLE_STRING_GENERAL]
		do
			variables := workflow_environment (a_config)
			if attached a_can_publish as allowed then
				variables.force ("1", "SYMPHONY_RUN_SUCCEEDED")
				run_hook_with_environment (a_script, a_cwd, a_config.hook_timeout_ms, variables,
					agent a_config.workflow_is_current, allowed)
			end
				-- A revoked handoff still needs cleanup. Retry only when the
				-- permission check suppressed creation, never after a launch.
			if a_can_publish = Void or else last_launch_skipped then
				variables.force ("0", "SYMPHONY_RUN_SUCCEEDED")
				run_hook_with_environment (a_script, a_cwd, a_config.hook_timeout_ms, variables, Void, Void)
			end
		ensure
			result_recorded: last_result /= old last_result
		end

	run_preparation_hook (a_script: READABLE_STRING_GENERAL; a_cwd: PATH; a_config: SYM_CONFIG; a_permitted: detachable FUNCTION [BOOLEAN])
			-- Preparation can resume an earlier commit even with RUN_SUCCEEDED=0.
			-- Deny the launch outright on cancellation, without a cleanup retry.
		require
			positive_timeout: a_config.hook_timeout_ms > 0
		local
			variables: HASH_TABLE [READABLE_STRING_GENERAL, READABLE_STRING_GENERAL]
		do
			variables := workflow_environment (a_config)
			variables.force ("0", "SYMPHONY_RUN_SUCCEEDED")
			run_hook_with_environment (a_script, a_cwd, a_config.hook_timeout_ms, variables, Void, a_permitted)
		ensure
			result_recorded: last_result /= old last_result
		end

feature {NONE} -- Hook launch

	workflow_environment (a_config: SYM_CONFIG): HASH_TABLE [READABLE_STRING_GENERAL, READABLE_STRING_GENERAL]
		local
			json: SYM_JSON
			utf: UTF_CONVERTER
		do
			create Result.make (environment.starting_environment.count + 6)
			across environment.starting_environment as entry loop
				if not entry.key.is_case_insensitive_equal_general ("SYMPHONY_WORKFLOW_DIR") and then
					not entry.key.is_case_insensitive_equal_general ("SYMPHONY_WORKFLOW_PATH") and then
					not entry.key.is_case_insensitive_equal_general ("SYMPHONY_WORKFLOW_SHA256") and then
					not entry.key.is_case_insensitive_equal_general ("SYMPHONY_REPOSITORY") and then
					not entry.key.is_case_insensitive_equal_general ("SYMPHONY_REQUIRED_LABELS") and then
					not entry.key.is_case_insensitive_equal_general ("SYMPHONY_RUN_SUCCEEDED")
				then
					Result.force (entry.item, entry.key)
				end
			end
			Result.force (a_config.workflow_path.absolute_path.parent.name, "SYMPHONY_WORKFLOW_DIR")
			Result.force (a_config.workflow_path.absolute_path.name, "SYMPHONY_WORKFLOW_PATH")
			Result.force (a_config.workflow_signature, "SYMPHONY_WORKFLOW_SHA256")
			create json
			if a_config.tracker_kind.is_case_insensitive_equal ("github") and then
				attached json.string (a_config.tracker_provider, "repository") as repo
			then
				Result.force ((create {SYM_STRINGS}).trimmed (repo), "SYMPHONY_REPOSITORY")
			end
			create utf
			Result.force (utf.utf_8_string_8_to_string_32 (json.string_array (a_config.required_labels).representation),
				"SYMPHONY_REQUIRED_LABELS")
		ensure
			dispatch_signature: attached Result.item ("SYMPHONY_WORKFLOW_SHA256") as signature and then
				signature.to_string_32.same_string_general (a_config.workflow_signature)
			labels_set: Result.has ("SYMPHONY_REQUIRED_LABELS")
			no_inherited_success: not Result.has ("SYMPHONY_RUN_SUCCEEDED")
		end

	run_hook_with_environment (a_script: READABLE_STRING_GENERAL; a_cwd: PATH; a_timeout_ms: INTEGER_64;
		a_variables: detachable HASH_TABLE [READABLE_STRING_GENERAL, READABLE_STRING_GENERAL];
		a_preflight, a_permission: detachable FUNCTION [BOOLEAN])
		require
			positive_timeout: a_timeout_ms > 0
		local
			args: ARRAYED_LIST [READABLE_STRING_GENERAL]
		do
			create args.make (5)
			if {PLATFORM}.is_windows then
				args.extend ("-NoProfile")
				args.extend ("-NonInteractive")
				args.extend ("-ExecutionPolicy")
				args.extend ("Bypass")
				args.extend ("-Command")
				if a_script.has_substring ("${SYMPHONY_REPOSITORY}") and then
					attached a_variables as vars and then vars.has ("SYMPHONY_REPOSITORY")
				then
					-- Expose the same shell variable as sh for portable clone hooks.
					args.extend ({STRING_32} "$SYMPHONY_REPOSITORY = $env:SYMPHONY_REPOSITORY; " + a_script)
				else
					args.extend (a_script)
				end
				run_with_environment (powershell_executable, args, a_cwd, a_timeout_ms, a_variables, a_variables /= Void, a_preflight, a_permission)
			else
				args.extend ("-lc")
				args.extend (a_script)
				run_with_environment ("sh", args, a_cwd, a_timeout_ms, a_variables, a_variables /= Void, a_preflight, a_permission)
			end
		ensure
			result_recorded: last_result /= old last_result
		end

feature -- Execution

	run_bash (a_command: READABLE_STRING_GENERAL; a_cwd: PATH; a_timeout_ms: INTEGER_64)
			-- Run the Codex launch command exactly through bash -lc.
		require
			command_present: not a_command.is_empty
			positive_timeout: a_timeout_ms > 0
		local
			args: ARRAYED_LIST [READABLE_STRING_GENERAL]
		do
			create args.make (2)
			args.extend ("-lc")
			args.extend (a_command)
			run (bash_executable, args, a_cwd, a_timeout_ms)
		ensure
			result_recorded: last_result /= old last_result
		end

	run (a_executable: READABLE_STRING_GENERAL; a_arguments: ITERABLE [READABLE_STRING_GENERAL]; a_cwd: PATH; a_timeout_ms: INTEGER_64)
		require
			executable_present: not a_executable.is_empty
			positive_timeout: a_timeout_ms > 0
		do
			run_with_environment (a_executable, a_arguments, a_cwd, a_timeout_ms, Void, False, Void, Void)
		ensure
			result_recorded: last_result /= old last_result
		end

	run_for_completion (a_executable: READABLE_STRING_GENERAL; a_arguments: ITERABLE [READABLE_STRING_GENERAL];
		a_cwd: PATH; a_timeout_ms: INTEGER_64; a_preflight, a_permission: detachable FUNCTION [BOOLEAN])
			-- Like workflow hooks, wait through failed termination. The caller owns
			-- the issue reservation and any comment body until the CLI exits.
		require
			executable_present: not a_executable.is_empty
			positive_timeout: a_timeout_ms > 0
		do
			run_with_environment (a_executable, a_arguments, a_cwd, a_timeout_ms, Void, True, a_preflight, a_permission)
		ensure
			result_recorded: last_result /= old last_result
		end

feature {NONE} -- Process execution

	run_with_environment (a_executable: READABLE_STRING_GENERAL; a_arguments: ITERABLE [READABLE_STRING_GENERAL];
		a_cwd: PATH; a_timeout_ms: INTEGER_64; a_variables: detachable HASH_TABLE [READABLE_STRING_GENERAL, READABLE_STRING_GENERAL];
		a_confirm_exit: BOOLEAN; a_preflight, a_permission: detachable FUNCTION [BOOLEAN])
		require
			executable_present: not a_executable.is_empty
			positive_timeout: a_timeout_ms > 0
			hook_owns_exit: a_variables /= Void implies a_confirm_exit
		local
			process: PROCESS
			capture: SYM_PROCESS_OUTPUT
			caught: detachable EXCEPTION
			timed_out, retried: BOOLEAN
			timeout: INTEGER
		do
			if not retried then
				last_output_truncated := False
				last_launch_skipped := False
				process := process_launcher (a_executable, a_arguments, a_cwd)
				if attached a_variables as variables then process.set_environment_variable_table (variables) end
				create capture.make_with_limit (output_limit)
				process.redirect_output_to_agent (agent capture.append_output)
				process.redirect_error_to_agent (agent capture.append_error)
				if a_preflight /= Void or else a_permission /= Void then
					if attached {SYM_GUARDED_PROCESS} process as guarded then
						if attached a_preflight as check_file then guarded.set_launch_preflight (check_file) end
						if attached a_permission as allowed then guarded.set_launch_guard (allowed) end
						guarded.launch
						last_launch_skipped := guarded.launch_skipped
					else
							-- A replacement launcher must not bypass the guard.
						last_launch_skipped := True
					end
				else
					process.launch
				end
				if process.launched then
					timeout := a_timeout_ms.max (1).min ({INTEGER}.max_value).to_integer_32
					process.wait_for_exit_with_timeout (timeout)
					if not process.has_exited then
						timed_out := True
						stop_process (process, a_confirm_exit, a_variables /= Void)
					end
					if process.has_exited then
						create last_result.make (True, timed_out, process.exit_code, capture.output_snapshot, capture.error_snapshot)
					else
						create last_result.make (True, True, -1, capture.output_snapshot, capture.error_snapshot)
					end
					last_output_truncated := capture.has_overflowed
				elseif last_launch_skipped then
					create last_result.make (False, False, -1, "", "")
				else
					create last_result.make (False, False, -1, "", "process launch failed")
				end
			end
		ensure
			result_recorded: last_result /= old last_result
			guarded_skip: last_launch_skipped implies a_preflight /= Void or a_permission /= Void
			no_child_on_skip: last_launch_skipped implies not last_result.launched
			output_bounded: last_result.output.count <= output_limit
		rescue
			caught := {EXCEPTION_MANAGER}.last_exception
			if attached process as owned_process then stop_process (owned_process, a_confirm_exit, a_variables /= Void) end
			last_output_truncated := False
			create last_result.make (False, False, -1, "", "unexpected process launch failure")
			logger.error_captured_exception_type ("shell_run_failed", caught)
			retried := True
			retry
		end

feature {SYM_CODEX_TRANSPORT} -- Process creation

	process_launcher (a_executable: READABLE_STRING_GENERAL; a_arguments: ITERABLE [READABLE_STRING_GENERAL]; a_cwd: PATH): PROCESS
			-- Configure a child in its own group and working directory.
		require
			executable_present: not a_executable.is_empty
		local
			args: ARRAYED_LIST [READABLE_STRING_GENERAL]
			platform_process: SYM_PLATFORM_PROCESS
		do
			if {PLATFORM}.is_windows then
				create platform_process.make (a_executable, a_arguments, a_cwd.name)
			else
				-- The Unix process library uses execv and changes the parent cwd
				-- around fork. Let the child change directory and resolve PATH so
				-- concurrent launches cannot change another worker's directory.
				create args.make (5)
				args.extend ("-c")
				args.extend ("cd %"$1%" && shift && exec %"$@%"")
				args.extend ("sh")
				args.extend (a_cwd.absolute_path.name)
				args.extend (a_executable)
				across a_arguments as arg loop args.extend (arg.item) end
				create platform_process.make ("/bin/sh", args, Void)
			end
			platform_process.set_logger (logger)
			Result := platform_process
			Result.set_hidden (True)
			Result.set_separate_console (False)
			Result.enable_launch_in_new_process_group
		end

feature {NONE} -- Process cleanup

	stop_process (a_process: PROCESS; a_confirm_exit, a_workflow_hook: BOOLEAN)
			-- A successful termination request is asynchronous. Once accepted,
			-- only wait for the process and its output listeners to finish.
		do
			attempt_termination (a_process, True)
			if a_confirm_exit and then a_process.is_running then
				if a_workflow_hook then
					logger.warning ("hook_cleanup_pending", "Waiting for the workflow hook to exit after termination", Void)
				else
					logger.warning ("completion_cleanup_pending", "Waiting for the GitHub CLI to exit after termination", Void)
				end
				from until not a_process.is_running loop
						-- Native failures may return immediately or raise repeatedly.
					environment.sleep (250_000_000)
					attempt_termination (a_process, False)
				end
			end
		ensure
			ownership_released: a_confirm_exit implies not a_process.is_running
		end

	attempt_termination (a_process: PROCESS; a_log_error: BOOLEAN)
		local
			retried: BOOLEAN
		do
			if not retried and then a_process.is_running then
				request_termination (a_process, a_log_error)
				a_process.wait_for_exit_with_timeout (5_000)
			end
		rescue
			if a_log_error then logger.error_last_exception_type ("shell_termination_failed") end
			retried := True
			retry
		end

	request_termination (a_process: PROCESS; a_log_error: BOOLEAN)
			-- A failed kill can race a natural exit. Poll even if the request
			-- raised, especially when startup failed before the monitor began.
		local
			retried: BOOLEAN
		do
			if not retried and then not a_process.force_terminated then a_process.terminate_tree end
		rescue
			if a_log_error then logger.error_last_exception_type ("shell_termination_failed") end
			retried := True
			retry
		end

feature -- Shell selection

	bash_executable: STRING_32
		local
			f: RAW_FILE
		do
			if attached environment.item ("SYMPHONY_BASH") as configured and then not configured.is_empty then
				Result := configured
			elseif {PLATFORM}.is_windows then
				Result := "C:\Program Files\Git\bin\bash.exe"
				create f.make_with_name (Result)
				if not f.exists then Result := "bash.exe" end
			else
				Result := "bash"
			end
		ensure
			executable_present: not Result.is_empty
		end

	powershell_executable: STRING_32
		do
			if attached environment.item ("SystemRoot") as root then
				Result := root + "\System32\WindowsPowerShell\v1.0\powershell.exe"
			else
				Result := "powershell.exe"
			end
		ensure
			executable_present: not Result.is_empty
		end

feature {NONE} -- Shared environment

	environment: SYM_PROCESS_ENVIRONMENT once create Result end

invariant
	positive_output_limit: output_limit > 0
	skipped_not_successful: last_launch_skipped implies not last_result.is_success

end
