note
	description: "Safe deterministic workspace lifecycle and hooks."

class
	SYM_WORKSPACE_MANAGER

create
	make,
	make_with_logger

feature {NONE} -- Initialization

	make
		do
			make_with_logger ({SYM_LOGGER}.default_logger)
		ensure
			idle: workspace = Void and error = Void and warning = Void and not is_success
		end

	make_with_logger (a_logger: SYM_LOGGER)
		do
			create shell.make_with_logger (a_logger)
		ensure
			idle: workspace = Void and error = Void and warning = Void and not is_success
		end

feature -- Result

	workspace: detachable SYM_WORKSPACE

	error: detachable SYM_ERROR

	warning: detachable SYM_ERROR
			-- Most recent best-effort hook failure, if any.

	is_success: BOOLEAN
		do
			Result := workspace /= Void and error = Void
		ensure
			definition: Result = (workspace /= Void and error = Void)
		end

	set_event_handler (a_handler: detachable PROCEDURE [SYM_AGENT_EVENT])
		do
			event_handler := a_handler
		ensure
			handler_set: event_handler = a_handler
		end

feature -- Lifecycle

	create_for_issue (a_identifier: READABLE_STRING_GENERAL; a_config: SYM_CONFIG)
		require
			identifier_present: not a_identifier.is_empty
			config_valid: a_config.is_valid
		do
			create_for_attempt (a_identifier, a_config, Void)
		ensure
			complete_result: (workspace /= Void) = (error = Void)
			warning_cleared: warning = Void
		end

	create_for_attempt (a_identifier: READABLE_STRING_GENERAL; a_config: SYM_CONFIG; a_permitted: detachable FUNCTION [BOOLEAN])
		require
			identifier_present: not a_identifier.is_empty
			config_valid: a_config.is_valid
		local
			failed: BOOLEAN
		do
			if not failed then prepare_workspace (a_identifier, a_config, a_permitted) end
		ensure
			complete_result: (workspace /= Void) = (error = Void)
			warning_cleared: warning = Void
			correct_key: attached workspace as active implies active.workspace_key.same_string (safety.workspace_key (a_identifier))
			under_dispatch_root: attached workspace as active implies active.path.parent.is_equal (a_config.workspace_root.canonical_path)
		rescue
			workspace := Void
			set_error ("workspace_error", "Unexpected workspace creation failure")
			failed := True
			retry
		end

feature {NONE} -- Workspace creation

	prepare_workspace (a_identifier: READABLE_STRING_GENERAL; a_config: SYM_CONFIG; a_permitted: detachable FUNCTION [BOOLEAN])
		local
			issue_dir: DIRECTORY
			p: detachable PATH
			created_now: BOOLEAN
			key: STRING_32
			f: RAW_FILE
		do
			workspace := Void
			error := Void
			warning := Void
			if not ensure_directory (a_config.workspace_root) then
				set_error ("workspace_error", "Could not create workspace root")
			else
				key := safety.workspace_key (a_identifier)
				p := safety.workspace_path (a_config.workspace_root, a_identifier)
				if not attached p as path then
					set_error ("workspace_path_escape", "Derived workspace is outside workspace.root")
				else
					create f.make_with_path (path)
					create issue_dir.make_with_path (path)
					if f.path_exists and then f.is_symlink then
						set_error ("workspace_path_escape", "Workspace path is a symbolic link or reparse point")
					elseif f.exists and then not issue_dir.exists then
						set_error ("workspace_collision", "Workspace path exists and is not a directory")
					else
						if not issue_dir.exists then
							issue_dir.create_dir
							created_now := issue_dir.exists
						end
						if issue_dir.exists and then not created_now and then has_incomplete_marker (path) then
							if safety.is_existing_workspace_directory (a_config.workspace_root, path) then
								delete_workspace (path)
								if error = Void then
									issue_dir.create_dir
									created_now := issue_dir.exists
								end
							else
								set_error ("workspace_path_escape", "Incomplete workspace is not a safe directory under workspace.root")
							end
						end
						if not issue_dir.exists then
							set_error ("workspace_error", "Could not create per-issue workspace")
						elseif not safety.is_existing_workspace_directory (a_config.workspace_root, path) then
							set_error ("workspace_path_escape", "Workspace containment check failed")
						elseif error = Void and then created_now and attached a_config.after_create_hook as hook and then not strings.is_blank (hook) then
							if not mark_incomplete (path) then
								set_error ("workspace_error", "Could not mark the new workspace as incomplete")
								if safety.is_existing_workspace_directory (a_config.workspace_root, path) then delete_workspace (path) end
							else
								emit_hook_event ("after_create", "started", Void)
								shell.run_preparation_hook (hook, path, a_config, a_permitted)
								if shell.last_launch_skipped then
									set_error ("agent_cancelled", "Agent run was cancelled before launching after_create")
									emit_hook_event ("after_create", "skipped", error)
								elseif shell.last_result.is_success and then safety.is_existing_workspace_directory (a_config.workspace_root, path) then
									if clear_incomplete (path) then
										create workspace.make (path, key, True)
										emit_hook_event ("after_create", "completed", Void)
									else
										set_error ("workspace_error", "Could not finalize the newly initialized workspace")
									end
								else
									if shell.last_result.is_success then
										set_error ("workspace_path_escape", "after_create replaced the workspace with a symbolic link or moved it outside the root")
									else
										set_hook_error ("after_create", shell.last_result)
									end
									if attached error as hook_error then emit_hook_event ("after_create", "failed", hook_error) end
								end
								if workspace = Void then
									-- Keep the marker on failed deletion so no later attempt can silently
									-- reuse a partially initialized workspace.
									if safety.is_existing_workspace_directory (a_config.workspace_root, path) then
										delete_workspace (path)
									end
								end
							end
						elseif error = Void then
							create workspace.make (path, key, created_now)
						end
					end
				end
			end
		end

feature -- Hooks

	run_before_run (a_workspace: SYM_WORKSPACE; a_config: SYM_CONFIG; a_permitted: FUNCTION [BOOLEAN]): BOOLEAN
		require
			config_valid: a_config.is_valid
		do
			error := Void
			warning := Void
			Result := True
			if not safety.is_existing_workspace_directory (a_config.workspace_root, a_workspace.path) then
				Result := False
				set_error ("workspace_path_escape", "Workspace became a symbolic link or moved outside the configured root")
			elseif attached a_config.before_run_hook as hook and then not strings.is_blank (hook) then
				emit_hook_event ("before_run", "started", Void)
				shell.run_preparation_hook (hook, a_workspace.path, a_config, a_permitted)
				Result := shell.last_result.is_success and then safety.is_existing_workspace_directory (a_config.workspace_root, a_workspace.path)
				if shell.last_launch_skipped then
					set_error ("agent_cancelled", "Agent run was cancelled before launching before_run")
					emit_hook_event ("before_run", "skipped", error)
				else
					if not shell.last_result.is_success then
						set_hook_error ("before_run", shell.last_result)
					elseif not Result then
						set_error ("workspace_path_escape", "before_run replaced the workspace with a symbolic link or moved it outside the root")
					end
					if attached error as hook_error then emit_hook_event ("before_run", "failed", hook_error) else emit_hook_event ("before_run", "completed", Void) end
				end
			end
		ensure
			result_matches_error: Result = (error = Void)
			warning_cleared: warning = Void
		end

	run_after_run (a_workspace: SYM_WORKSPACE; a_config: SYM_CONFIG; a_can_publish: detachable FUNCTION [BOOLEAN])
			-- Best effort by contract.
		require
			config_valid: a_config.is_valid
		do
			warning := Void
			if attached a_config.after_run_hook as hook and then not strings.is_blank (hook) then
				if safety.is_existing_workspace_directory (a_config.workspace_root, a_workspace.path) then
					emit_hook_event ("after_run", "started", Void)
					shell.run_workflow_hook (hook, a_workspace.path, a_config, a_can_publish)
					if not shell.last_result.is_success then
						set_hook_warning ("after_run", shell.last_result)
						emit_hook_event ("after_run", "failed", warning)
					else
						emit_hook_event ("after_run", "completed", Void)
					end
				else
					create warning.make ("workspace_path_escape", "Skipping after_run because the workspace is no longer a safe directory under the configured root")
					emit_hook_event ("after_run", "failed", warning)
				end
			end
		ensure
			fatal_error_unchanged: error = old error
			workspace_preserved: workspace = old workspace
			warning_requires_hook: warning /= Void implies a_config.after_run_hook /= Void
		end

	remove_for_issue (a_identifier: READABLE_STRING_GENERAL; a_config: SYM_CONFIG)
		require
			identifier_present: not a_identifier.is_empty
			config_valid: a_config.is_valid
		local
			failed: BOOLEAN
		do
			if not failed then
				error := Void
				warning := Void
				remove_issue_directory (a_identifier, a_config)
			end
		ensure
			workspace_result_unchanged: workspace = old workspace
		rescue
			set_error ("workspace_remove_error", "Unexpected failure removing workspace for " + a_identifier.to_string_32)
			failed := True
			retry
		end

feature {NONE} -- Workspace directories

	remove_issue_directory (a_identifier: READABLE_STRING_GENERAL; a_config: SYM_CONFIG)
		local
			p: detachable PATH
			d: DIRECTORY
		do
			p := safety.workspace_path (a_config.workspace_root, a_identifier)
			if attached p as path then
				create d.make_with_path (path)
				if d.exists then
					if not safety.is_existing_workspace_directory (a_config.workspace_root, path) then
						set_error ("workspace_path_escape", "Refusing to remove a symbolic-link/reparse-point workspace or a path outside workspace.root")
					else
						if attached a_config.before_remove_hook as hook and then not strings.is_blank (hook) then
							emit_hook_event ("before_remove", "started", Void)
							shell.run_workflow_hook (hook, path, a_config, Void)
							if not shell.last_result.is_success then
								set_hook_warning ("before_remove", shell.last_result)
								emit_hook_event ("before_remove", "failed", warning)
							else
								emit_hook_event ("before_remove", "completed", Void)
							end
						end
						-- A trusted hook may still accidentally replace its cwd. Re-check before deletion.
						if safety.is_existing_workspace_directory (a_config.workspace_root, path) then
							delete_workspace (path)
						else
							set_error ("workspace_path_escape", "Refusing cleanup because before_remove changed the workspace path")
						end
					end
				end
			else
				set_error ("workspace_path_escape", "Refusing to remove path outside workspace.root")
			end
		end

	delete_workspace (a_path: PATH)
		local
			remover: SYM_WORKSPACE_REMOVER
		do
			create remover
			remover.remove (a_path)
			if attached remover.error as failure then
				set_error (failure.code, failure.message)
			end
		end

	ensure_directory (a_path: PATH): BOOLEAN
			-- Make each missing component and accept concurrent creation by another worker.
		local
			directory: DIRECTORY
		do
			create directory.make_with_path (a_path)
			Result := directory.exists
			if not Result and then a_path.entry /= Void and then ensure_directory (a_path.parent) then
					-- FILE_UTILITIES handles mkdir failures. Only an existing directory is success.
				{FILE_UTILITIES}.create_directory_path (a_path)
				Result := directory.exists
			end
		end

feature {NONE} -- Errors

	incomplete_marker (a_path: PATH): PATH
		do
			Result := a_path.extended ({SYM_WORKSPACE}.incomplete_marker_name)
		ensure
			inside_workspace: Result.parent.is_equal (a_path)
		end

	has_incomplete_marker (a_path: PATH): BOOLEAN
		local
			file: RAW_FILE
		do
			create file.make_with_path (incomplete_marker (a_path))
			Result := file.path_exists
		end

	mark_incomplete (a_path: PATH): BOOLEAN
		local
			caught: detachable EXCEPTION
			file: PLAIN_TEXT_FILE
			retried: BOOLEAN
		do
			if not retried then
				create file.make_with_path (incomplete_marker (a_path))
				file.open_write
				file.put_string ("Workspace initialization has not completed.%N")
				file.close
				Result := True
			end
		rescue
			caught := {EXCEPTION_MANAGER}.last_exception
			if attached file as open_file and then not open_file.is_closed then open_file.close end
			shell.logger.error_captured_exception ("workspace_mark_incomplete_failed", caught)
			retried := True
			retry
		end

	clear_incomplete (a_path: PATH): BOOLEAN
		local
			file: RAW_FILE
			retried: BOOLEAN
		do
			if not retried then
				create file.make_with_path (incomplete_marker (a_path))
				if file.path_exists then file.delete end
				Result := not file.path_exists
			end
		rescue
			shell.logger.error_last_exception ("workspace_clear_incomplete_failed")
			retried := True
			retry
		end

	set_hook_error (a_name: READABLE_STRING_GENERAL; a_result: SYM_PROCESS_RESULT)
		local
			message: STRING_32
		do
			message := a_name.to_string_32 + " hook failed"
			if a_result.timed_out then message.append_string_general (" (timeout)") else message.append_string_general (" exit_code=" + a_result.exit_code.out) end
			set_error ("workspace_hook_error", message)
		end

	set_hook_warning (a_name: READABLE_STRING_GENERAL; a_result: SYM_PROCESS_RESULT)
		local
			message: STRING_32
		do
			message := a_name.to_string_32 + " hook failed"
			if a_result.timed_out then message.append_string_general (" (timeout)") else message.append_string_general (" exit_code=" + a_result.exit_code.out) end
			create warning.make ("workspace_hook_error", message)
		end

	emit_hook_event (a_name, a_status: READABLE_STRING_GENERAL; a_error: detachable SYM_ERROR)
		local
			event: SYM_AGENT_EVENT
			message: STRING_32
		do
			message := "hook=" + a_name.to_string_32 + " status=" + a_status.to_string_32
			if attached a_error as value then message.append_string_general (" reason=" + value.code) end
			if attached event_handler as handler then
				if a_status.same_string ("failed") then
					create event.make ("workspace_hook_failed", Void, message)
				else
					create event.make ("workspace_hook_" + a_status.to_string_32, Void, message)
				end
				handler.call ([event])
			end
		end

	set_error (a_code, a_message: READABLE_STRING_GENERAL)
		require
			code_present: not a_code.is_empty
		do
			if error = Void then create error.make (a_code, a_message) end
		ensure
			failure_recorded: error /= Void
			preserve_first_failure: old error /= Void implies error = old error
		end

	shell: SYM_SHELL_RUNNER

	event_handler: detachable PROCEDURE [SYM_AGENT_EVENT]

	safety: SYM_PATH_SAFETY once create Result end

	strings: SYM_STRINGS once create Result end

invariant
	warning_kind: attached warning as notice implies
		notice.code.same_string ("workspace_hook_error") or else notice.code.same_string ("workspace_path_escape")
	failure_distinct_from_warning: error /= Void implies error /= warning

end
