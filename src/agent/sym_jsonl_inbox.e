note
	description: "Thread-safe partial-line buffer for Codex JSONL stdout and diagnostic stderr."

class
	SYM_JSONL_INBOX

create
	make

feature {NONE} -- Initialization

	make
		do
			create mutex.make
			create partial.make_empty
			create lines.make (20)
			create diagnostics.make_empty
			last_activity_ms := clock.monotonic_milliseconds
		ensure
			no_pending_lines: lines.is_empty and partial.is_empty
			no_diagnostics: diagnostic_snapshot.is_empty
			not_overflowed: not has_overflowed
			activity_initialized: last_activity_ms >= 0
		end

feature -- Callback input

	append_stdout (a_chunk: READABLE_STRING_8)
		local
			i: INTEGER
			line: STRING_8
			locked: BOOLEAN
		do
			mutex.lock
			locked := True
			last_activity_ms := clock.monotonic_milliseconds
			if not overflowed then
				partial.append (a_chunk)
				from i := partial.index_of ('%N', 1) until i = 0 or overflowed loop
					line := partial.substring (1, i - 1)
					if line.ends_with ("%R") then line.remove_tail (1) end
					if line.count > max_line_size then
						overflowed := True
						lines.wipe_out
						partial.wipe_out
					else
						lines.extend ([line, last_activity_ms])
						partial.remove_head (i)
						i := partial.index_of ('%N', 1)
					end
				end
					-- CRLF can straddle two callbacks. Only a possible
					-- delimiter CR may exceed the payload limit.
				if not overflowed and then not partial_is_bounded then
					overflowed := True
					lines.wipe_out
					partial.wipe_out
				end
			end
			check
				partial_line_bounded: partial_is_bounded
				overflow_clears_pending_input: overflowed implies partial.is_empty and lines.is_empty
			end
			mutex.unlock
			locked := False
		rescue
			if locked then mutex.unlock end
		end

	append_stderr (a_chunk: READABLE_STRING_8)
		local
			locked: BOOLEAN
		do
			mutex.lock
			locked := True
			last_activity_ms := clock.monotonic_milliseconds
			diagnostics.append (a_chunk)
			if diagnostics.count > max_diagnostic_size then diagnostics.remove_head (diagnostics.count - max_diagnostic_size) end
			check diagnostics_bounded: diagnostics.count <= max_diagnostic_size end
			mutex.unlock
			locked := False
		rescue
			if locked then mutex.unlock end
		end

feature -- Consumption

	next_line: detachable STRING_8
		do
			if attached next_record as record then Result := record.text end
		ensure
			line_size_bounded: attached Result as line implies line.count <= max_line_size
			line_terminator_removed: attached Result as line implies not line.ends_with ("%N")
		end

	next_record: detachable TUPLE [text: STRING_8; received_ms: INTEGER_64]
			-- Preserve the time the complete line arrived, even when the worker
			-- is still handling an earlier event.
		local
			locked: BOOLEAN
		do
			mutex.lock
			locked := True
			if not lines.is_empty then
				lines.start
				Result := lines.item
				lines.remove
			end
			mutex.unlock
			locked := False
		ensure
			receipt_nonnegative: attached Result as record implies record.received_ms >= 0
			line_size_bounded: attached Result as record implies record.text.count <= max_line_size
			line_terminator_removed: attached Result as record implies not record.text.ends_with ("%N")
		rescue
			if locked then mutex.unlock end
		end

	activity_milliseconds: INTEGER_64
		local
			locked: BOOLEAN
		do
			mutex.lock
			locked := True
			Result := last_activity_ms
			mutex.unlock
			locked := False
		ensure
			non_negative: Result >= 0
		rescue
			if locked then mutex.unlock end
		end

	diagnostic_snapshot: STRING_8
		local
			locked: BOOLEAN
		do
			mutex.lock
			locked := True
			Result := diagnostics.twin
			mutex.unlock
			locked := False
		ensure
			bounded: Result.count <= max_diagnostic_size
			independent_copy: Result /= diagnostics
		rescue
			if locked then mutex.unlock end
		end

	has_overflowed: BOOLEAN
		local
			locked: BOOLEAN
		do
			mutex.lock
			locked := True
			Result := overflowed
			check overflow_clears_pending_input: Result implies partial.is_empty and lines.is_empty end
			mutex.unlock
			locked := False
		rescue
			if locked then mutex.unlock end
		end

feature {NONE} -- Storage

	partial_is_bounded: BOOLEAN
			-- Called only while holding `mutex'.
		do
			Result := partial.count <= max_line_size or else
				(partial.count = max_line_size + 1 and then partial.ends_with ("%R"))
		end

	mutex: MUTEX

	partial: STRING_8

	lines: ARRAYED_LIST [TUPLE [text: STRING_8; received_ms: INTEGER_64]]

	diagnostics: STRING_8

	last_activity_ms: INTEGER_64

	overflowed: BOOLEAN

	max_line_size: INTEGER = 10_485_760

	max_diagnostic_size: INTEGER = 65_536

	clock: SYM_CLOCK once create Result end

invariant
		-- Both listeners can run between calls. Mutable bounds are checked under the mutex.
	inbox_lock_available: mutex.is_set
	separate_streams: partial /= diagnostics
	room_for_split_crlf: max_line_size < {INTEGER}.max_value

end
