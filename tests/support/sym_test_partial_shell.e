note
	description: "Inject startup failures after a real native spawn."

class
	SYM_TEST_PARTIAL_SHELL

inherit
	SYM_SHELL_RUNNER
		redefine
			process_launcher
		end

create
	make

feature -- Test control

	fail_timer: BOOLEAN

	break_timer
		do
			fail_timer := True
		end

	child: detachable SYM_TEST_PARTIAL_PROCESS

feature {SYM_CODEX_TRANSPORT} -- Process creation

	process_launcher (a_executable: READABLE_STRING_GENERAL; a_arguments: ITERABLE [READABLE_STRING_GENERAL]; a_cwd: PATH): PROCESS
		local
			process: SYM_TEST_PARTIAL_PROCESS
		do
			create process.make (a_executable, a_arguments, Void)
			if fail_timer then process.set_timer (create {SYM_TEST_BROKEN_TIMER}.make (100)) end
			process.set_hidden (True)
			process.set_separate_console (False)
			process.enable_launch_in_new_process_group
			child := process
			Result := process
		end

end
