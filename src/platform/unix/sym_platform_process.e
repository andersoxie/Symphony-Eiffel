note
	description: "Use a thread-safe native spawn on Linux with the standard Eiffel process listeners."

class
	SYM_PLATFORM_PROCESS

inherit
	PROCESS_IMP
		redefine
			create_child_process_manager
		end

create {SYM_SHELL_RUNNER}
	make

feature {NONE} -- Implementation

	create_child_process_manager (a_executable: READABLE_STRING_GENERAL; a_arguments: ARRAYED_LIST [READABLE_STRING_GENERAL]; a_directory: detachable READABLE_STRING_GENERAL)
		do
			if is_linux then
				create {SYM_LINUX_PROCESS_MANAGER} child_process.make (a_executable, a_arguments, a_directory)
				child_process.set_close_nonstandard_files (True)
			else
				Precursor (a_executable, a_arguments, a_directory)
			end
		end

	is_linux: BOOLEAN
		external "C inline"
		alias "[
			#ifdef __linux__
				return EIF_TRUE;
			#else
				return EIF_FALSE;
			#endif
		]"
		end

end
