note
	description: "RFC 3339 instant parser used by tracker adapters."

class
	SYM_RFC3339

feature -- Parsing

	parsed (a_text: READABLE_STRING_GENERAL): detachable DATE_TIME
			-- UTC instant represented by `a_text', if valid.
		local
			s: STRING_8
		do
			if across 1 |..| a_text.count as i all a_text.code (i.item) <= 127 end then
				create s.make (a_text.count)
				s.append_string_general (a_text)
				s.left_adjust
				s.right_adjust
				Result := parsed_ascii (s)
			end
		ensure
			empty_text_not_parsed: a_text.is_empty implies Result = Void
			attached_result_is_valid:
				attached Result as value implies
					value.is_correct_date_time (value.year, value.month, value.day, value.hour,
						value.minute, value.fine_second, False)
		end

feature {NONE} -- Implementation

	parsed_ascii (s: STRING_8): detachable DATE_TIME
			-- Parse the trimmed ASCII timestamp and apply its zone.
		local
			zone, hours, minutes, offset: INTEGER
		do
			if s.count >= 20 then
				if s [s.count] = 'Z' or s [s.count] = 'z' then
					Result := parsed_local (s, s.count - 1)
				elseif s.count >= 25 then
					zone := s.count - 5
					if (s [zone] = '+' or s [zone] = '-') and then matches (s, zone + 1, "00:00") then
						hours := s.substring (zone + 1, zone + 2).to_integer
						minutes := s.substring (zone + 4, s.count).to_integer
						if hours < 24 and minutes < 60 and then attached parsed_local (s, zone - 1) as value then
							offset := hours * 60 + minutes
							if s [zone] = '-' then offset := -offset end
							Result := normalized_utc (value, offset)
						end
					end
				end
			end
		end

	normalized_utc (value: DATE_TIME; offset: INTEGER): detachable DATE_TIME
			-- Apply the offset in place and return the UTC value if its year fits four digits.
		do
				-- DATE_TIME cannot represent a negative year, even temporarily.
			if value.year /= 0 or else value.month /= 1 or else value.day /= 1 or else
				value.hour * 60 + value.minute >= offset
			then
				value.minute_add (-offset)
				if value.year <= 9999 then Result := value end
			end
		end

	parsed_local (s: STRING_8; last: INTEGER): detachable DATE_TIME
			-- Calendar and clock fields up to `last', before applying the zone.
		require
			has_base: 19 <= last and last <= s.count
		local
			base: STRING_8
			seconds: DOUBLE
			parser: DATE_TIME_PARSER
			constants: DATE_CONSTANTS
		do
				-- DATE_TIME_PARSER reads field values without enforcing widths or separators.
			if matches (s, 1, "0000-00-00T00:00:00") and then
				(last = 19 or else (last > 20 and then s [20] = '.' and then
					across 21 |..| last as i all is_ascii_digit (s [i.item]) end))
			then
				base := s.substring (1, 19)
					-- The time library accepts a space as a separator but has no literal T code.
				base [11] := ' '
				create parser.make (base_format.value)
				create constants
				parser.set_day_array (constants.days_text)
				parser.set_month_array (constants.months_text)
				parser.set_source_string (base)
				parser.parse
				if parser.is_date_time then
					if last > 19 then
						seconds := decimal_seconds (s, last)
							-- A validated 59.xxx can round to 60 in binary64.
							-- Keep it at the last representable instant of this minute.
						if seconds = 60.0 then
							seconds := 60.0 - 2.0 ^ (-47)
						end
					else
						seconds := parser.fine_second
					end
					if seconds >= 0 and seconds < 60 then
						create Result.make_fine (parser.year, parser.month, parser.day, parser.hour, parser.minute, seconds)
					end
				end
			end
		end

	base_format: DATE_TIME_CODE_STRING
		once
			create Result.make ("yyyy-[0]mm-[0]dd [0]hh:[0]mi:[0]ss")
		end

	decimal_seconds (s: STRING_8; last: INTEGER): DOUBLE
			-- Round the validated seconds and fraction together. Rounding the
			-- fraction first can push an instant just below the next minute to 60.
		local
			digits: STRING_8
			buffer: C_STRING
			first, places: INTEGER
		do
				-- A binary64 midpoint needs at most 1075 decimal places and 768
				-- significant digits. Windows strtod can drop digits beyond that.
			digits := s.substring (18, 19)
			digits.append_substring (s, 21, last.min (20 + 1075))
			from first := 1 until first > digits.count or else digits [first] /= '0' loop
				first := first + 1
			end
			digits.keep_head (first - 1 + 768)
			places := digits.count - 2
				-- A midpoint ends in 5 or in padding zeros. A nonzero tail puts
				-- the value above that tie without crossing another midpoint.
			if last > 20 + places and then (digits [digits.count] = '0' or digits [digits.count] = '5') and then
				across (21 + places) |..| last as i some s [i.item] /= '0' end
			then
				digits [digits.count] := digits [digits.count] + 1
			end
				-- An integer with an exponent avoids a locale-specific decimal separator.
			digits.append ("e-")
			digits.append_integer (places)
			create buffer.make (digits)
			Result := c_decimal_seconds (buffer.item)
		end

	c_decimal_seconds (text: POINTER): DOUBLE
			-- Convert the complete number, or return an invalid second on failure.
		external
			"C inline use <stdlib.h>"
		alias "[
			char *end;
			double value = strtod ((const char *) $text, &end);
			return end != (const char *) $text && *end == 0 ? value : -1.0;
		]"
		end

	is_ascii_digit (c: CHARACTER_8): BOOLEAN
			-- RFC 3339 permits only ASCII digits in numeric fields.
		do
			Result := c >= '0' and c <= '9'
		end

	matches (s: STRING_8; start: INTEGER; pattern: STRING_8): BOOLEAN
			-- Does `s' match `pattern' at `start', with 0 standing for an ASCII digit?
		require
			valid_start: start >= 1
		local
			i: INTEGER
		do
			Result := s.count - start + 1 >= pattern.count
			from i := 1 until i > pattern.count or not Result loop
				if pattern [i] = '0' then
					Result := is_ascii_digit (s [start + i - 1])
				else
					Result := s [start + i - 1] = pattern [i]
				end
				i := i + 1
			end
		end

end
