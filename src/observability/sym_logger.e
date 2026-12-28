note
	description: "Thread-safe JSON-lines logger with stdout and optional append-only file sinks."

class
	SYM_LOGGER

create
	make,
	make_stdout

feature {NONE} -- Initialization

	make (a_log_file: detachable PATH)
			-- Log to stdout and, when supplied, append to `a_log_file'.
		do
			log_file_path := a_log_file
			create clock
			create write_lock.make
		ensure
			log_file_set: log_file_path = a_log_file
			file_sink_available: not file_sink_failed
		end

	make_stdout
			-- Log only to stdout.
		do
			make (Void)
		ensure
			stdout_only: not has_file_sink
			file_sink_available: not file_sink_failed
		end

feature -- Shared logger

	default_logger: SYM_LOGGER
			-- Stdout logger shared by the service and its worker threads.
		once ("PROCESS")
			create Result.make_stdout
		ensure
			instance_free: class
		end

feature -- Levels

	level_rank (a_level: READABLE_STRING_GENERAL): INTEGER
			-- Increasing severity, or zero for an unknown level.
		do
			if a_level.same_string (debug_level) then
				Result := 1
			elseif a_level.same_string (info_level) then
				Result := 2
			elseif a_level.same_string (warning_level) then
				Result := 3
			elseif a_level.same_string (error_level) then
				Result := 4
			end
		ensure
			instance_free: class
		end

	set_console_level (a_level: READABLE_STRING_GENERAL)
			-- Configure before starting workers. Zero keeps all events visible.
		do
			console_threshold := level_rank (a_level)
		end

	log_debug (a_event, a_message: READABLE_STRING_GENERAL; a_context: detachable SYM_LOG_CONTEXT)
		require
			event_present: not a_event.is_empty
		do
			log (debug_level, a_event, a_message, a_context, Void)
		ensure
			file_failure_is_sticky: old file_sink_failed implies file_sink_failed
		end

	log_debug_with_fields (a_event, a_message: READABLE_STRING_GENERAL;
		a_context: detachable SYM_LOG_CONTEXT; a_fields: detachable JSON_OBJECT)
		require
			event_present: not a_event.is_empty
		do
			log (debug_level, a_event, a_message, a_context, a_fields)
		ensure
			file_failure_is_sticky: old file_sink_failed implies file_sink_failed
		end

	info (a_event, a_message: READABLE_STRING_GENERAL; a_context: detachable SYM_LOG_CONTEXT)
		require
			event_present: not a_event.is_empty
		do
			log (info_level, a_event, a_message, a_context, Void)
		ensure
			file_failure_is_sticky: old file_sink_failed implies file_sink_failed
		end

	info_with_fields (a_event, a_message: READABLE_STRING_GENERAL;
		a_context: detachable SYM_LOG_CONTEXT; a_fields: detachable JSON_OBJECT)
		require
			event_present: not a_event.is_empty
		do
			log (info_level, a_event, a_message, a_context, a_fields)
		ensure
			file_failure_is_sticky: old file_sink_failed implies file_sink_failed
		end

	warning (a_event, a_message: READABLE_STRING_GENERAL; a_context: detachable SYM_LOG_CONTEXT)
		require
			event_present: not a_event.is_empty
		do
			log (warning_level, a_event, a_message, a_context, Void)
		ensure
			file_failure_is_sticky: old file_sink_failed implies file_sink_failed
		end

	warning_with_fields (a_event, a_message: READABLE_STRING_GENERAL;
		a_context: detachable SYM_LOG_CONTEXT; a_fields: detachable JSON_OBJECT)
		require
			event_present: not a_event.is_empty
		do
			log (warning_level, a_event, a_message, a_context, a_fields)
		ensure
			file_failure_is_sticky: old file_sink_failed implies file_sink_failed
		end

	error (a_event, a_message: READABLE_STRING_GENERAL; a_context: detachable SYM_LOG_CONTEXT)
		require
			event_present: not a_event.is_empty
		do
			log (error_level, a_event, a_message, a_context, Void)
		ensure
			file_failure_is_sticky: old file_sink_failed implies file_sink_failed
		end

	error_with_fields (a_event, a_message: READABLE_STRING_GENERAL;
		a_context: detachable SYM_LOG_CONTEXT; a_fields: detachable JSON_OBJECT)
		require
			event_present: not a_event.is_empty
		do
			log (error_level, a_event, a_message, a_context, a_fields)
		ensure
			file_failure_is_sticky: old file_sink_failed implies file_sink_failed
		end

feature -- Rescue handling

	error_last_exception (a_event: READABLE_STRING_GENERAL)
			-- Record the rescued exception's description, falling back to its tag.
		do
			error_captured_exception (a_event, {EXCEPTION_MANAGER}.last_exception)
		end

	error_last_exception_type (a_event: READABLE_STRING_GENERAL)
			-- Record only the exception class when details may contain command, tracker or event data.
		do
			error_captured_exception_type (a_event, {EXCEPTION_MANAGER}.last_exception)
		end

	error_captured_exception (a_event: READABLE_STRING_GENERAL; a_exception: detachable EXCEPTION)
			-- Report the exception saved before cleanup, including its description.
		do
			log_rescued_exception (a_event, a_exception, True)
		end

	error_captured_exception_type (a_event: READABLE_STRING_GENERAL; a_exception: detachable EXCEPTION)
			-- Report only the class of the exception saved before cleanup.
		do
			log_rescued_exception (a_event, a_exception, False)
		end

feature -- Logging

	log (a_level, a_event, a_message: READABLE_STRING_GENERAL;
		a_context: detachable SYM_LOG_CONTEXT; a_fields: detachable JSON_OBJECT)
			-- Emit one structured event. Reserved fields cannot be overridden by `a_fields'.
		require
			level_present: not a_level.is_empty
			event_present: not a_event.is_empty
		local
			l_line: STRING_8
		do
			l_line := event_line (a_level, a_event, a_message, a_context, a_fields)
			l_line.append_character ('%N')
			emit_line (l_line, console_threshold = 0 or else level_rank (a_level) >= console_threshold)
		ensure
			file_failure_is_sticky: old file_sink_failed implies file_sink_failed
		end

	redacted_fields (a_fields: JSON_OBJECT): JSON_OBJECT
			-- Deep copy of `a_fields' with values below secret-looking keys redacted.
		do
			Result := sanitized_object (a_fields)
		ensure
			independent_copy: Result /= a_fields
			field_count_preserved: Result.count = a_fields.count
		end

	is_secret_key (a_key: READABLE_STRING_GENERAL): BOOLEAN
			-- Is `a_key' a known or conventionally named secret field?
		do
			Result := secret_keys.is_secret_key (a_key)
		ensure
			empty_key_is_not_secret: a_key.is_empty implies not Result
			canonical_token_is_secret: a_key.same_string ("token") implies Result
		end

feature -- Status

	log_file_path: detachable PATH
			-- Optional append-only sink.

	file_sink_failed: BOOLEAN
			-- Synchronized snapshot, including when evaluated in contracts.
		local
			locked: BOOLEAN
		do
			write_lock.lock
			locked := True
			Result := sink_disabled
			write_lock.unlock
			locked := False
		ensure
			failure_requires_file: Result implies has_file_sink
		rescue
			if locked then write_lock.unlock end
		end

	has_file_sink: BOOLEAN
		do
			Result := attached log_file_path
		ensure
			sink_definition: Result = (log_file_path /= Void)
		end

feature {NONE} -- Event construction

	log_rescued_exception (a_event: READABLE_STRING_GENERAL; a_exception: detachable EXCEPTION;
		include_description: BOOLEAN)
		local
			failure: EXCEPTION
			message: READABLE_STRING_GENERAL
			logging_failed: BOOLEAN
		do
			if not logging_failed then
				if attached a_exception as caught then
					failure := caught.original
					if not include_description then
						message := failure.generator
					elseif attached failure.description as detail and then not detail.is_empty then
						message := detail
					else
						message := failure.tag
					end
				else
					message := "Unknown exception"
				end
				error (a_event, message, Void)
			end
		rescue
			-- The caller still has to clean up and retry if reporting fails.
			logging_failed := True
			retry
		end

	event_line (a_level, a_event, a_message: READABLE_STRING_GENERAL;
		a_context: detachable SYM_LOG_CONTEXT; a_fields: detachable JSON_OBJECT): STRING_8
		local
			o, l_context, l_fields: JSON_OBJECT
		do
			create o.make_with_capacity (8)
			put_string (o, "timestamp", utc_timestamp)
			put_string (o, "level", a_level)
			put_string (o, "event", a_event)
			put_string (o, "message", a_message)

			if attached a_context as ctx then
				l_context := ctx.as_json
			else
				create l_context.make_with_capacity (3)
				put_null (l_context, "issue_id")
				put_null (l_context, "issue_identifier")
				put_null (l_context, "session_id")
			end
			across l_context as entry loop
				o.put (entry.item, entry.key)
			end

			if attached a_fields as f then
				l_fields := sanitized_object (f)
			else
				create l_fields.make_empty
			end
			put_value (o, "fields", l_fields)
			Result := o.representation
		ensure
			one_physical_line: not Result.has ('%N') and not Result.has ('%R')
		end

	put_string (a_object: JSON_OBJECT; a_key: READABLE_STRING_8;
		a_value: READABLE_STRING_GENERAL)
		local
			k: JSON_STRING
		do
			create k.make_from_string (a_key)
			a_object.put ({SYM_JSON}.encoded_string (a_value), k)
		end

	put_null (a_object: JSON_OBJECT; a_key: READABLE_STRING_8)
		local
			k: JSON_STRING
		do
			create k.make_from_string (a_key)
			a_object.put (Void, k)
		end

	put_value (a_object: JSON_OBJECT; a_key: READABLE_STRING_8; a_value: JSON_VALUE)
		local
			k: JSON_STRING
		do
			create k.make_from_string (a_key)
			a_object.put (a_value, k)
		end

	utc_timestamp: STRING_8
			-- Current UTC instant in RFC 3339 format with millisecond precision.
		local
			now: DATE_TIME
			milliseconds: INTEGER
		do
			now := clock.now_utc
			milliseconds := ((now.fine_second - now.second) * 1000.0).truncated_to_integer.max (0).min (999)
			create Result.make (24)
			append_padded_integer (Result, now.year, 4)
			Result.append_character ('-')
			append_padded_integer (Result, now.month, 2)
			Result.append_character ('-')
			append_padded_integer (Result, now.day, 2)
			Result.append_character ('T')
			append_padded_integer (Result, now.hour, 2)
			Result.append_character (':')
			append_padded_integer (Result, now.minute, 2)
			Result.append_character (':')
			append_padded_integer (Result, now.second, 2)
			Result.append_character ('.')
			append_padded_integer (Result, milliseconds, 3)
			Result.append_character ('Z')
		ensure
			rfc3339_shape: Result.count = 24 and then Result [11] = 'T' and then Result [24] = 'Z'
		end

	append_padded_integer (a_target: STRING_8; a_value, a_width: INTEGER)
		local
			text: STRING_8
		do
			text := a_value.out
			from until text.count >= a_width loop
				text.prepend_character ('0')
			end
			a_target.append (text)
		end

feature {NONE} -- Redaction

	sanitized_object (a_object: JSON_OBJECT): JSON_OBJECT
		local
			l_key: JSON_STRING
			name: STRING_32
		do
			create Result.make_with_capacity (a_object.count)
			across a_object as c loop
				name := {SYM_JSON}.decoded_string (c.key)
				l_key := {SYM_JSON}.encoded_string (name)
				if is_secret_key (name) then
					Result.put (redaction_value, l_key)
				else
					Result.put (sanitized_value (c.item), l_key)
				end
			end
		end

	sanitized_value (a_value: JSON_VALUE): JSON_VALUE
		local
			a: JSON_ARRAY
		do
			if attached {JSON_OBJECT} a_value as source_object then
				Result := sanitized_object (source_object)
			elseif attached {JSON_ARRAY} a_value as source_array then
				create a.make (source_array.count)
				across source_array as c loop
					a.extend (sanitized_value (c.item))
				end
				Result := a
			elseif attached {JSON_STRING} a_value as source_string then
				Result := {SYM_JSON}.encoded_string ({SYM_JSON}.decoded_string (source_string))
			elseif attached {JSON_NUMBER} a_value as source_number then
				if source_number.is_integer then
					create {JSON_NUMBER} Result.make_integer (source_number.integer_64_item)
				elseif source_number.is_natural then
					create {JSON_NUMBER} Result.make_natural (source_number.natural_64_item)
				else
					create {JSON_NUMBER} Result.make_real (source_number.real_64_item)
				end
			elseif attached {JSON_BOOLEAN} a_value as source_boolean then
				create {JSON_BOOLEAN} Result.make (source_boolean.item)
			else
				create {JSON_NULL} Result
			end
		end

	redaction_value: JSON_STRING
		do
			create Result.make_from_string ("[REDACTED]")
		end

feature {NONE} -- Sinks

	console_threshold: INTEGER

	emit_line (a_line: READABLE_STRING_8; show_on_console: BOOLEAN)
			-- Serialize sink writes so every physical JSON line remains intact.
		require
			one_record: a_line.ends_with ("%N") and then a_line.index_of ('%N', 1) = a_line.count and then not a_line.has ('%R')
		local
			l_fallback, locked: BOOLEAN
		do
			write_lock.lock
			locked := True
			l_fallback := show_on_console and then not write_stdout_safely (a_line)
			if attached log_file_path then
				if not sink_disabled then
					sink_disabled := not append_file_safely (a_line)
				end
				l_fallback := l_fallback or sink_disabled
			end
			if show_on_console and l_fallback then
				write_stderr_safely (a_line)
			end
			write_lock.unlock
			locked := False
		rescue
			if locked then write_lock.unlock end
		end

	append_file_safely (a_line: READABLE_STRING_8): BOOLEAN
			-- Append `a_line', returning False instead of propagating an I/O exception.
		local
			l_file: detachable PLAIN_TEXT_FILE
			l_retried: BOOLEAN
		do
			if not l_retried and attached log_file_path as p then
				create l_file.make_with_path (p)
				l_file.open_append
				l_file.put_string (a_line)
				l_file.flush
				l_file.close
				Result := True
			end
		rescue
			l_retried := True
			close_safely (l_file)
			retry
		end

	write_stdout_safely (a_line: READABLE_STRING_8): BOOLEAN
		local
			l_retried: BOOLEAN
		do
			if not l_retried then
				io.output.put_string (a_line)
				io.output.flush
				Result := True
			end
		rescue
			l_retried := True
			retry
		end

	write_stderr_safely (a_line: READABLE_STRING_8)
		local
			l_retried: BOOLEAN
		do
			if not l_retried then
				io.error.put_string (a_line)
				io.error.flush
			end
		rescue
			l_retried := True
			retry
		end

	close_safely (a_file: detachable FILE)
		local
			l_retried: BOOLEAN
		do
			if not l_retried and then attached a_file as f and then not f.is_closed then
				f.close
			end
		rescue
			l_retried := True
			retry
		end

feature {NONE} -- Implementation

	clock: SYM_CLOCK

	sink_disabled: BOOLEAN
			-- Read and written only while holding write_lock.

	write_lock: MUTEX

	secret_keys: SYM_SECRET_KEYS once create Result end

	debug_level: STRING_8 = "debug"

	info_level: STRING_8 = "info"

	warning_level: STRING_8 = "warning"

	error_level: STRING_8 = "error"

invariant
	clock_attached: clock /= Void
	write_lock_attached: write_lock /= Void

end
