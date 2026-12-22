note
	description: "Exercise the runner's publication, cancellation and cleanup with an injected launcher."

class
	SYM_TEST_LAUNCH_RUNNER

inherit
	SYM_AGENT_RUNNER
		export
			{TEST_SYM_WINDOWS_LAUNCH} set_stop_check
		redefine
			new_app_server_client
		end

create
	make_for_launch

feature {NONE} -- Initialization

	make_for_launch
		do
			make
			create launcher.make_for_launch
			launcher.set_cancel (agent cancel)
		end

	new_app_server_client: SYM_APP_SERVER_CLIENT
		do
			create {SYM_TEST_LAUNCH_CLIENT} Result.make_for_launch (launcher)
		end

feature -- Observation

	launcher: SYM_TEST_LAUNCH_SHELL

end
