note
	description: "Use the normal launch path with a child setup probe in place of gh."

class
	SYM_TEST_COMMENT_SHELL

inherit
	SYM_SHELL_RUNNER
		redefine
			make_with_logger,
			process_launcher
		end

create
	make_with_logger

feature {NONE} -- Setup

	make_with_logger (a_logger: SYM_LOGGER)
		do
			Precursor (a_logger)
			create starting.make (0)
		end

	record_setup
		do
			setup_attempted := True
		end

feature -- Observation

	set_before_acquire (a_action: PROCEDURE)
		do
			before_acquire := a_action
		end

	before_acquire: detachable PROCEDURE

	starting: SEMAPHORE

	setup_attempted, body_present: BOOLEAN

	body_file: detachable RAW_FILE

feature {SYM_CODEX_TRANSPORT} -- Process creation

	process_launcher (a_executable: READABLE_STRING_GENERAL; a_arguments: ITERABLE [READABLE_STRING_GENERAL]; a_cwd: PATH): PROCESS
		local
			name: detachable READABLE_STRING_GENERAL
			file: RAW_FILE
			probe: SYM_TEST_LAUNCH_PROBE
		do
			across a_arguments as arg loop name := arg.item end
			if attached name as path then
				create file.make_with_name (path)
				body_file := file
				body_present := file.exists
			end
			create probe.make_probe (agent record_setup)
			probe.set_before_acquire (before_acquire)
			probe.set_on_start_handler (agent starting.post)
			Result := probe
		end

end
