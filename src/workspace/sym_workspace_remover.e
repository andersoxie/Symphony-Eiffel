note
	description: "Remove a checked issue directory without following links or changing shared file permissions."

class
	SYM_WORKSPACE_REMOVER

feature {SYM_WORKSPACE_MANAGER} -- Cleanup

	error: detachable SYM_ERROR

	remove (a_workspace: PATH)
		require
			absolute_path: a_workspace.is_absolute
			not_root: a_workspace.entry /= Void
		local
			directory: DIRECTORY
		do
			error := Void
			remove_entry (a_workspace, Void)
			create directory.make_with_path (a_workspace)
			if error = Void and then directory.exists then
				create error.make ("workspace_remove_error", "Workspace still exists after cleanup: " + a_workspace.name)
			end
		ensure
			cleanup_error: attached error as failure implies failure.code.same_string ("workspace_remove_error") or else
				failure.code.same_string ("workspace_path_escape")
		end

feature {NONE} -- Postorder deletion

	remove_entry (a_path: PATH; a_parent: detachable SYM_WORKSPACE_ENTRY)
		local
			entry: SYM_WORKSPACE_ENTRY
			failed: BOOLEAN
		do
			if not failed then
				create entry.make (a_parent, a_path)
				if entry.error_code /= 0 then
					record_os_error (a_path, entry.error_code)
				elseif entry.exists then
					if a_parent = Void and then not entry.is_directory then
						create error.make ("workspace_path_escape", "Workspace is no longer a regular directory: " + a_path.name)
					else
						if entry.is_directory then remove_children (a_path, entry, a_parent = Void) end
						if error = Void then
							entry.delete
							if entry.error_code /= 0 then
								record_os_error (a_path, entry.error_code)
								if a_parent = Void then entry.ensure_marker (marker_name) end
							end
						end
					end
				end
				entry.close
			end
		rescue
			if attached entry as opened then opened.close end
			if error = Void then
				if attached {EXCEPTION_MANAGER}.last_exception as failure and then attached failure.original.description as reason then
					create error.make ("workspace_remove_error", "Could not remove " + a_path.name + " (" + reason + ")")
				else
					create error.make ("workspace_remove_error", "Could not remove " + a_path.name)
				end
			end
			failed := True
			retry
		end

	remove_children (a_path: PATH; a_entry: SYM_WORKSPACE_ENTRY; is_workspace: BOOLEAN)
		require
			directory_opened: a_entry.is_directory
			no_prior_failure: error = Void
		local
			names: ARRAYED_LIST [PATH]
			marker_checked: BOOLEAN
		do
			names := a_entry.entries
			if a_entry.error_code /= 0 then record_os_error (a_path, a_entry.error_code) end
			across names as name until error /= Void loop
				if not name.item.is_current_symbol and then not name.item.is_parent_symbol and then
					not (is_workspace and then name.item.is_equal (marker_name))
				then
					if is_workspace and then not marker_checked then
							-- Do not remove anything until a later attempt can detect a partial checkout.
						a_entry.ensure_marker (marker_name)
						if a_entry.error_code /= 0 then
							record_os_error (a_path.extended_path (marker_name), a_entry.error_code)
						end
						marker_checked := True
					end
					if error = Void then remove_entry (a_path.extended_path (name.item), a_entry) end
				end
			end
			if is_workspace and then error = Void then
				remove_entry (a_path.extended_path (marker_name), a_entry)
			end
		end

	marker_name: PATH
		once
			create Result.make_from_string ({SYM_WORKSPACE}.incomplete_marker_name)
		end

	record_os_error (a_path: PATH; a_code: INTEGER)
		require
			os_failure: a_code /= 0
		do
			create error.make ("workspace_remove_error", "Could not remove " + a_path.name + " (OS error " + a_code.out + ")")
		ensure
			failure_recorded: attached error as failure and then failure.code.same_string ("workspace_remove_error")
		end

end
