note
	description: "Workspace entry relative to an open parent directory. Never follow links during cleanup."

class
	SYM_WORKSPACE_ENTRY

inherit
	NATIVE_STRING_HANDLER

create
	make

feature -- Access

	make (a_parent: detachable SYM_WORKSPACE_ENTRY; a_path: PATH)
		local
			found, status: INTEGER
		do
			name := a_path
			if attached a_parent as parent then
				parent_handle := parent.handle
				if parent_handle = default_pointer or else not attached a_path.entry as child then
					status := -1
				else
					name := child
				end
			end
			if status = 0 then
				handle := c_open (parent_handle, name.native_string.item, $found, $status)
			end
			error_code := status
			exists := found /= 0
		end

	exists: BOOLEAN

	is_directory: BOOLEAN
		do
			Result := handle /= default_pointer
		end

	error_code: INTEGER

	entries: ARRAYED_LIST [PATH]
			-- Copy each name before the next readdir overwrites the buffer.
		local
			item: POINTER
			status: INTEGER
		do
			create Result.make (16)
			from item := c_next (handle, $status) until item = default_pointer loop
				Result.extend (create {PATH}.make_from_pointer (item))
				item := c_next (handle, $status)
			end
			error_code := status
		end

	ensure_marker (a_name: PATH)
		do
			error_code := c_marker (handle, a_name.native_string.item)
		end

	delete
		do
			error_code := c_delete (parent_handle, name.native_string.item, handle)
		end

	close
		do
			if handle /= default_pointer then
				c_close (handle)
				handle := default_pointer
			end
		end

feature {SYM_WORKSPACE_ENTRY} -- Open directory

	handle: POINTER

feature {NONE} -- Implementation

	parent_handle: POINTER
			-- Borrowed for the duration of this entry's traversal.

	name: PATH

	c_open (a_parent, a_name, a_found, a_error: POINTER): POINTER
		external "C inline use <sym_workspace_delete.h>"
		alias "return sym_workspace_open((DIR *)$a_parent, (const char *)$a_name, (int *)$a_found, (int *)$a_error);"
		end

	c_next (a_handle, a_error: POINTER): POINTER
		external "C inline use <sym_workspace_delete.h>"
		alias "return sym_workspace_next((DIR *)$a_handle, (int *)$a_error);"
		end

	c_marker (a_handle, a_name: POINTER): INTEGER
		external "C inline use <sym_workspace_delete.h>"
		alias "return mkdirat(dirfd((DIR *)$a_handle), (const char *)$a_name, 0700) == 0 || errno == EEXIST ? 0 : errno;"
		end

	c_delete (a_parent, a_name, a_handle: POINTER): INTEGER
		external "C inline use <sym_workspace_delete.h>"
		alias "return sym_workspace_delete_open((DIR *)$a_parent, (const char *)$a_name, (DIR *)$a_handle);"
		end

	c_close (a_handle: POINTER)
		external "C inline use <sym_workspace_delete.h>"
		alias "closedir((DIR *)$a_handle);"
		end

end
