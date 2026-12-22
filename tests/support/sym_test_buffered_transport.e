note
	description: "Feed app-server replies without starting a subprocess."

class
	SYM_TEST_BUFFERED_TRANSPORT

inherit
	SYM_CODEX_TRANSPORT
		export
			{TEST_SYM_CORE} set_stall_timer, begin_activity_window, record_activity, request_cancel
		redefine
			is_running
		end

create
	make

feature -- Fixture

	set_exit_output (a_output: STRING_8)
			-- Simulate the last listener callback just before the monitor reports exit.
		do
			exit_output := a_output
		end

	is_running: BOOLEAN
		do
			if attached exit_output as output then
				exit_output := Void
				inbox.append_stdout (output)
			end
			Result := Precursor
		end

	set_received_time (a_time: INTEGER_64)
		do
			last_received_ms := a_time
		end

	queue_reply
		do
			inbox.append_stdout ("{%"id%":1,%"result%":{}}%N")
		end

feature {NONE} -- Pending callback

	exit_output: detachable STRING_8

end
