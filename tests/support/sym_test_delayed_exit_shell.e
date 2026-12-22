note
	description: "Exercise the real shell wait and termination logic with a controlled process."

class
	SYM_TEST_DELAYED_EXIT_SHELL

inherit
	SYM_SHELL_RUNNER
		redefine
			process_launcher
		end

create
	make_delayed

feature {NONE} -- Initialization

	make_delayed (a_raise: BOOLEAN)
		do
			make
			create child.make_delayed (a_raise)
		end

feature -- Observation

	child: SYM_TEST_DELAYED_EXIT_PROCESS

feature {SYM_CODEX_TRANSPORT} -- Process creation

	process_launcher (a_executable: READABLE_STRING_GENERAL; a_arguments: ITERABLE [READABLE_STRING_GENERAL]; a_cwd: PATH): PROCESS
		do
			Result := child
		end

end
