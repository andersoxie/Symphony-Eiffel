note
	description: "Exercise the worker's timer with controlled app-server event handlers."

class
	SYM_TEST_TIMED_RUNNER

inherit
	SYM_AGENT_RUNNER
		export
			{TEST_SYM_CORE} set_stall_timer
		end

create
	make

end
