note
	description: "One Windows workspace entry pinned until cleanup finishes with it."

class
	SYM_WORKSPACE_ENTRY

create
	make

feature -- Access

	make (a_parent: detachable SYM_WORKSPACE_ENTRY; a_path: PATH)
		require
			parent_open: attached a_parent as parent implies parent.is_directory
		local
			kind, status: INTEGER
		do
			path := a_path
			handle := c_open (a_path.native_string.item, $kind, $status)
			error_code := status
			exists := handle /= default_pointer
			is_directory := exists and kind = 1
		ensure
			ready_for_use: not is_closed
			failed_open_not_traversable: error_code /= 0 implies not is_directory
		end

	exists, is_directory: BOOLEAN
			-- A directory reparse point is a leaf for deletion.

	error_code: INTEGER
			-- Windows error from opening or deleting the entry.

	is_closed: BOOLEAN
			-- No further operations are permitted after releasing this entry.

	entries: ARRAYED_LIST [PATH]
		require
			directory_open: is_directory
		local
			directory: DIRECTORY
		do
			create directory.make_with_path (path)
			Result := directory.entries
		ensure
			directory_still_open: is_directory
			names_only: across Result as child all child.item.is_relative end
		end

	ensure_marker (a_name: PATH)
			-- Creating a directory cannot truncate an existing link target.
		require
			directory_open: is_directory
			single_child: attached a_name.entry as child and then a_name.is_equal (child)
			not_navigation: not a_name.is_current_symbol and not a_name.is_parent_symbol
		local
			marker: RAW_FILE
			directory: DIRECTORY
		do
			create marker.make_with_path (path.extended_path (a_name))
			if not marker.path_exists then
				create directory.make_with_path (marker.path)
				directory.create_dir
				if not marker.path_exists then error_code := -1 end
			end
		ensure
			directory_still_open: is_directory
		end

	delete
		require
			still_owned: not is_closed
			entry_found: exists
			no_prior_error: error_code = 0
		do
			error_code := c_delete (handle)
		ensure
			ownership_unchanged: handle = old handle
		end

	close
		do
			if handle /= default_pointer then
				c_close (handle)
				handle := default_pointer
				is_directory := False
			end
			is_closed := True
		ensure
			entry_closed: is_closed
			handle_released: handle = default_pointer
			no_more_traversal: not is_directory
			status_preserved: error_code = old error_code
		end

feature {NONE} -- Windows

	path: PATH

	handle: POINTER

	c_open (a_path, a_kind, a_error: POINTER): POINTER
		external "C inline use <sym_workspace_delete.h>"
		alias "return sym_workspace_open($a_path, (int *)$a_kind, (int *)$a_error);"
		end

	c_delete (a_handle: POINTER): INTEGER
		external "C inline use <sym_workspace_delete.h>"
		alias "return sym_workspace_delete_open($a_handle);"
		end

	c_close (a_handle: POINTER)
		external "C inline use <sym_workspace_delete.h>"
		alias "sym_workspace_close($a_handle);"
		end

invariant
	directory_was_found: is_directory implies exists
	closed_releases_handle: is_closed implies handle = default_pointer
	directory_pinned: is_directory implies handle /= default_pointer

end
