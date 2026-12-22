note
	description: "Inject a real transport with a controllable launcher."

class
	SYM_TEST_LAUNCH_CLIENT

inherit
	SYM_APP_SERVER_CLIENT

create
	make_for_launch

feature {NONE} -- Initialization

	make_for_launch (a_shell: SYM_SHELL_RUNNER)
		do
			make
			create {SYM_TEST_LAUNCH_TRANSPORT} transport.make_for_launch (a_shell)
		end

end
