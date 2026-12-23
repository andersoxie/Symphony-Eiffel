note
	description: "Inject a real transport with a controllable launcher."

class
	SYM_TEST_LAUNCH_CLIENT

inherit
	SYM_APP_SERVER_CLIENT
		export
			{TEST_SYM_CORE} handle_async_message
		end

create
	make_for_launch, make_with_peer

feature {NONE} -- Initialization

	make_with_peer (a_peer: SYM_CODEX_TRANSPORT)
		do
			make
			transport := a_peer
			thread_id.append_string_general ("test")
		end

	make_for_launch (a_shell: SYM_SHELL_RUNNER)
		do
			make
			create {SYM_TEST_LAUNCH_TRANSPORT} transport.make_for_launch (a_shell)
		end

end
