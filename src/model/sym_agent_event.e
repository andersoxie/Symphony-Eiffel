note
	description: "Structured event emitted by the Codex app-server client."

class
	SYM_AGENT_EVENT

create
	make

feature {NONE} -- Initialization

	make (a_event: READABLE_STRING_GENERAL; a_pid: detachable READABLE_STRING_GENERAL; a_message: detachable READABLE_STRING_GENERAL)
		require
			event_present: not a_event.is_empty
		do
			event := a_event.to_string_32.twin
			timestamp := clock.iso_8601_now
			if attached a_pid as v then codex_app_server_pid := v.to_string_32.twin end
			if attached a_message as v then message := v.to_string_32.twin end
		ensure
			event_set: event.same_string_general (a_event)
			timestamp_shape: timestamp.count = 24 and then timestamp [11] = 'T' and then timestamp [24] = 'Z'
			pid_set:
				(attached a_pid as source and then attached codex_app_server_pid as stored and then stored.same_string_general (source)) or else
				(a_pid = Void and then codex_app_server_pid = Void)
			message_set:
				(attached a_message as source and then attached message as stored and then stored.same_string_general (source)) or else
				(a_message = Void and then message = Void)
			usage_initially_zero: input_tokens = 0 and then output_tokens = 0 and then total_tokens = 0
			no_initial_rate_limits: rate_limits = Void
		end

feature -- Access

	event: STRING_32

	timestamp: STRING_8

	codex_app_server_pid: detachable STRING_32

	message: detachable STRING_32

	input_tokens: INTEGER_64

	output_tokens: INTEGER_64

	total_tokens: INTEGER_64

	rate_limits: detachable JSON_OBJECT

	rate_limit_received_ms, rate_limit_sequence: INTEGER_64
			-- Order before dispatch, independent of observer delays.

	set_usage (a_input, a_output, a_total: INTEGER_64)
		require
			input_non_negative: a_input >= 0
			output_non_negative: a_output >= 0
			total_non_negative: a_total >= 0
		do
			input_tokens := a_input
			output_tokens := a_output
			total_tokens := a_total
		ensure
			input_set: input_tokens = a_input
			output_set: output_tokens = a_output
			total_set: total_tokens = a_total
		end

	set_rate_limits (a_value: JSON_OBJECT; a_received_ms: INTEGER_64)
			-- Separate workers can receive updates in the same millisecond.
			-- Break ties by emission order before either callback can block.
		require
			non_negative: a_received_ms >= 0
		local
			ordering: like rate_limit_order
			locked: BOOLEAN
		do
			ordering := rate_limit_order
			ordering.lock.lock
			locked := True
			ordering.sequence := ordering.sequence + 1
			rate_limit_sequence := ordering.sequence
			ordering.lock.unlock
			locked := False
			rate_limit_received_ms := a_received_ms
			rate_limits := a_value
		ensure
			rate_limits_set: rate_limits = a_value
			time_set: rate_limit_received_ms = a_received_ms
			sequence_advanced: rate_limit_sequence > old rate_limit_sequence
		rescue
			if locked then rate_limit_order.lock.unlock end
		end

feature {NONE} -- Helper

	rate_limit_order: TUPLE [lock: MUTEX; sequence: INTEGER_64]
		once ("PROCESS")
			Result := [create {MUTEX}.make, {INTEGER_64} 0]
		end

	clock: SYM_CLOCK once create Result end

invariant
	event_present: not event.is_empty
	utc_timestamp: timestamp.count = 24 and then timestamp [11] = 'T' and then timestamp [24] = 'Z'
	usage_non_negative: input_tokens >= 0 and output_tokens >= 0 and total_tokens >= 0
	receipt_non_negative: rate_limit_received_ms >= 0 and rate_limit_sequence >= 0
	ordered_update: (rate_limits /= Void) = (rate_limit_sequence > 0)
	no_receipt_without_update: rate_limits = Void implies rate_limit_received_ms = 0

end
