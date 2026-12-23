note
	description: "Exercise the worker's timer with controlled app-server event handlers."

class
	SYM_TEST_TIMED_RUNNER

inherit
	SYM_AGENT_RUNNER
		export
			{TEST_SYM_CORE} set_stall_timer, set_stop_check, routability_message
		redefine
			new_app_server_client
		end

create
	make, make_with_peer

feature {NONE} -- Test transport

	make_with_peer (a_peer: SYM_CODEX_TRANSPORT)
		do
			make
			peer := a_peer
		end

	peer: detachable SYM_CODEX_TRANSPORT

	new_app_server_client: SYM_APP_SERVER_CLIENT
		do
			if attached peer as transport then
				create {SYM_TEST_LAUNCH_CLIENT} Result.make_with_peer (transport)
			else
				Result := Precursor
			end
		end

end
