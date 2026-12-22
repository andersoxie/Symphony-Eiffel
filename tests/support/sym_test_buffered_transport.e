note
	description: "Feed app-server replies without starting a subprocess."

class
	SYM_TEST_BUFFERED_TRANSPORT

inherit
	SYM_CODEX_TRANSPORT
		export
			{TEST_SYM_CORE} set_stall_timer, begin_activity_window, record_activity
		end

create
	make

feature -- Fixture

	queue_reply
		do
			inbox.append_stdout ("{%"id%":1,%"result%":{}}%N")
		end

end
