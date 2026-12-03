note
	description: "Real shell runner with a failing successful-launch handler."

class
	SYM_TEST_POST_LAUNCH_SHELL

inherit
	SYM_SHELL_RUNNER
		redefine
			process_launcher
		end

create
	make_observed

feature {NONE} -- Initialization

	make_observed (a_observer: SYM_TEST_PROCESS_LOGGER)
		do
			make_with_logger (a_observer)
			observer := a_observer
		end

feature {SYM_CODEX_TRANSPORT} -- Process creation

	process_launcher (a_executable: READABLE_STRING_GENERAL; a_arguments: ITERABLE [READABLE_STRING_GENERAL]; a_cwd: PATH): PROCESS
		do
			Result := Precursor (a_executable, a_arguments, a_cwd)
			Result.set_on_successful_launch_handler (agent observer.fail_after_launch (Result))
		end

feature {NONE} -- Implementation

	observer: SYM_TEST_PROCESS_LOGGER

end
