note
	description: "App-server transport with a controlled native launch."

class
	SYM_TEST_LAUNCH_TRANSPORT

inherit
	SYM_CODEX_TRANSPORT

create
	make_for_launch

feature {NONE} -- Initialization

	make_for_launch (a_shell: SYM_SHELL_RUNNER)
		do
			make
			shell := a_shell
		end

end
