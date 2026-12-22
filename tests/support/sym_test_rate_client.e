note
	description: "Capture rate-limit events at controlled transport receipt times before running callbacks."

class
	SYM_TEST_RATE_CLIENT

inherit
	SYM_APP_SERVER_CLIENT

create
	make

feature -- Fixture

	rate_event (a_time, a_value: INTEGER_64): SYM_AGENT_EVENT
		local
			buffer: SYM_TEST_BUFFERED_TRANSPORT
			message, params: JSON_OBJECT
		do
			create buffer.make
			buffer.set_received_time (a_time)
			transport := buffer
			create message.make_empty
			message.put_string ("account/rateLimits/updated", "method")
			create params.make_empty
			params.put_integer (a_value, "remaining")
			message.put (params, "params")
			handle_async_message (message, Void)
			check emitted: attached last_event as e then Result := e end
		end

end
