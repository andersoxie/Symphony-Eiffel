note
	description: "One Windows workspace entry pinned until cleanup finishes with it."

class
	SYM_WORKSPACE_ENTRY

create
	make

feature -- Access

	make (a_parent: detachable SYM_WORKSPACE_ENTRY; a_path: PATH)
		local
			kind, status: INTEGER
		do
			path := a_path
			handle := c_open (a_path.native_string.item, $kind, $status)
			error_code := status
			exists := handle /= default_pointer
			is_directory := exists and kind = 1
		end

	exists, is_directory: BOOLEAN
			-- A directory reparse point is a leaf for deletion.

	error_code: INTEGER
			-- Windows error from opening or deleting the entry.

	entries: ARRAYED_LIST [PATH]
		local
			directory: DIRECTORY
		do
			create directory.make_with_path (path)
			Result := directory.entries
		end

	ensure_marker (a_name: PATH)
			-- Creating a directory cannot truncate an existing link target.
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
		end

	delete
		do
			error_code := c_delete (handle)
		end

	close
		do
			if handle /= default_pointer then
				c_close (handle)
				handle := default_pointer
			end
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

end
