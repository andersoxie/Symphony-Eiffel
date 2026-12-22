note
	description: "Simulate a failure inside PROCESS_THREAD_TIMER.start."

class
	SYM_TEST_BROKEN_TIMER

inherit
	PROCESS_THREAD_TIMER
		redefine
			start
		end

create
	make

feature -- Test fault

	start
		do
			(create {DEVELOPER_EXCEPTION}).raise
		end

end
