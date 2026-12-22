note
	description: "Exercise the worker's timer with controlled app-server event handlers."

class
	SYM_TEST_TIMED_RUNNER

inherit
	SYM_AGENT_RUNNER
		export
			{TEST_SYM_CORE} set_stall_timer, set_stop_check, routability_message
		end

create
	make

end
