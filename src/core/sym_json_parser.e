note
	description: "Read protocol field names independently of their JSON escape spelling."

class
	SYM_JSON_PARSER

inherit
	JSON_PARSER
		redefine
			next_json_object, next_json_value, next_json_string, is_valid_number
		end

create
	make_with_string

feature {SYM_JSON} -- Tracker input

	require_scalar_values
			-- A tracker string can participate in routing. Ordinary message text
			-- may still replace unpaired escapes when converted for display.
		do
			strict_values := True
		ensure
			enabled: strict_values
		end

feature {NONE} -- Numeric tokens

	is_valid_number (a_number: STRING_8): BOOLEAN
			-- The SDK reads one byte past a trailing decimal point or
			-- exponent marker. A minus must also be followed by a digit.
		do
			Result := not a_number.is_empty and then
				(a_number [1] /= '-' or else (a_number.count > 1 and then a_number [2].is_digit)) and then
				not a_number.ends_with (".") and then not a_number.ends_with ("e") and then
				not a_number.ends_with ("E") and then Precursor (a_number)
		ensure then
			digit_present: Result implies (a_number [1].is_digit or else a_number [2].is_digit)
		end

feature {NONE} -- Object keys

	strict_values: BOOLEAN

	keys: detachable HASH_TABLE [BOOLEAN, STRING_32]
			-- Present only while reading the keys of the current object.

	next_json_object: JSON_OBJECT
		do
			create keys.make (8)
			Result := Precursor
		end

	next_json_value: detachable JSON_VALUE
			-- A string read as a value must keep its original bytes. Nested
			-- objects get their own key set, restored on return to the parent.
		local
			parent_keys: like keys
		do
			parent_keys := keys
			keys := Void
			Result := Precursor
			keys := parent_keys
		ensure then
			parent_scope_restored: keys = old keys
		end

	next_json_string: detachable JSON_STRING
		local
			name: STRING_32
		do
			Result := Precursor
				-- The SDK silently stops the object when a key is absent,
				-- returning any earlier fields as a successful partial result.
			if not has_error and then keys /= Void and then Result = Void then
				report_error ("Expected a quoted JSON object key")
			elseif not has_error and then attached Result as token and then
				(keys /= Void or else (strict_values and then token.item.has_substring ("\u")))
			then
				name := token.unescaped_string_32
				if token.item.has ('\') and then not has_paired_surrogates (name) then
					report_error ("Unpaired surrogate in JSON string")
				elseif attached keys as seen then
					if token.item.has ('\') then
						name := {SYM_STRINGS}.unicode_scalars (name)
							-- JSON_STRING equality uses the encoded bytes. Canonicalize
							-- ASCII field names without re-encoding supplementary keys.
						if across name as c all c.item.natural_32_code <= 0x7F end then
							Result := {SYM_JSON}.encoded_string (name)
						end
					end
					seen.put (True, name)
					if seen.conflict then
						report_error ("Duplicate JSON object key")
					end
				end
			end
		end

feature {SYM_JSON} -- Unicode validation

	has_paired_surrogates (a_value: STRING_32): BOOLEAN
			-- Check decoded characters, so a literal backslash followed by uD800
			-- is distinct from an escaped UTF-16 code unit.
		local
			i: INTEGER
		do
			Result := True
			from i := 1 until i > a_value.count or else not Result loop
				inspect a_value.code (i)
				when 0xD800 .. 0xDBFF then
					i := i + 1
					Result := i <= a_value.count and then a_value.code (i) >= 0xDC00 and then a_value.code (i) <= 0xDFFF
				when 0xDC00 .. 0xDFFF then
					Result := False
				else
				end
				i := i + 1
			end
		ensure
			instance_free: class
			empty_is_valid: a_value.is_empty implies Result
		end

end
