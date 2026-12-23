note
	description: "Signal the start of launch and cancel after native creation, before listener startup fails."

class
	SYM_TEST_LAUNCH_SHELL

inherit
	SYM_SHELL_RUNNER
		redefine
			process_launcher
		end

create
	make_for_launch

feature {NONE} -- Initialization

	make_for_launch
		do
			make
			create starting.make (0)
		end

	cancel: detachable PROCEDURE

feature -- Observation

	starting: SEMAPHORE

	child: detachable SYM_TEST_PARTIAL_PROCESS

	set_cancel (a_cancel: PROCEDURE)
		do
			cancel := a_cancel
		end

feature {SYM_CODEX_TRANSPORT} -- Real process creation

	process_launcher (a_executable: READABLE_STRING_GENERAL; a_arguments: ITERABLE [READABLE_STRING_GENERAL]; a_cwd: PATH): PROCESS
		local
			process: SYM_TEST_PARTIAL_PROCESS
			args: ARRAYED_LIST [READABLE_STRING_GENERAL]
		do
			create args.make (4)
			if {PLATFORM}.is_windows then
				args.extend ("-NoProfile")
				args.extend ("-NonInteractive")
				args.extend ("-Command")
				args.extend ("Start-Sleep -Seconds 10")
				create process.make (powershell_executable, args, Void)
			else
				args.extend ("10")
				create process.make ("/bin/sleep", args, Void)
			end
			process.set_hidden (True)
			process.set_separate_console (False)
			process.enable_launch_in_new_process_group
			process.set_on_start_handler (agent starting.post)
			if attached cancel as action then process.set_before_listeners (action) end
			child := process
			Result := process
		end

end
