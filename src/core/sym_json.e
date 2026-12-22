note
	description: "Small typed facade over Eiffel JSON values."

class
	SYM_JSON

feature -- Parsing

	parsed_value (a_text: READABLE_STRING_8): detachable JSON_VALUE
		local
			p: SYM_JSON_PARSER
		do
			if is_valid_wire_text (a_text) then
				create p.make_with_string (a_text.to_string_8)
				p.parse_content
				if p.is_valid then
					Result := p.parsed_json_value
				end
			end
		ensure
			attached_result_has_representation:
				attached Result as value implies not value.representation.is_empty
		end

	parsed_object (a_text: READABLE_STRING_8): detachable JSON_OBJECT
		do
			if attached {JSON_OBJECT} parsed_value (a_text) as o then
				Result := o
			end
		ensure
			object_returned_when_present:
				attached Result as object_result implies not object_result.representation.is_empty
			empty_text_not_parsed: a_text.is_empty implies Result = Void
		end

	cloned (a_value: JSON_VALUE): JSON_VALUE
			-- Structurally independent JSON value.
			-- Copy the encoded bytes directly. Re-encoding with EiffelStudio 25.02
			-- corrupts characters above U+FFFF in both keys and string values.
		local
			object_copy: JSON_OBJECT
			array_copy: JSON_ARRAY
		do
			if attached {JSON_OBJECT} a_value as object_value then
				create object_copy.make_empty
				across object_value as cursor loop
					object_copy.put (cloned (cursor.item), create {JSON_STRING}.make_from_escaped_json_string (cursor.key.item.twin))
				end
				Result := object_copy
			elseif attached {JSON_ARRAY} a_value as array_value then
				create array_copy.make_empty
				across array_value as cursor loop array_copy.extend (cloned (cursor.item)) end
				Result := array_copy
			elseif attached {JSON_STRING} a_value as string_value then
				create {JSON_STRING} Result.make_from_escaped_json_string (string_value.item.twin)
			elseif attached {JSON_NUMBER} a_value as number_value then
				if number_value.is_integer then
					create {JSON_NUMBER} Result.make_integer (number_value.integer_64_item)
				elseif number_value.is_natural then
					create {JSON_NUMBER} Result.make_natural (number_value.natural_64_item)
				else
					create {JSON_NUMBER} Result.make_real (number_value.real_64_item)
				end
			elseif attached {JSON_BOOLEAN} a_value as boolean_value then
				create {JSON_BOOLEAN} Result.make (boolean_value.item)
			else
				create {JSON_NULL} Result
			end
		ensure
			structurally_independent: Result /= a_value
		end

feature -- Typed access

	decoded_string (a_value: JSON_STRING): STRING_32
			-- A supplementary character has one comparison value whether the
			-- JSON contains UTF-8 bytes or a pair of escaped UTF-16 code units.
		do
			Result := {SYM_STRINGS}.unicode_scalars (a_value.unescaped_string_32)
		ensure
			instance_free: class
		end

	string (a_object: JSON_OBJECT; a_key: READABLE_STRING_8): detachable STRING_32
		do
			if attached {JSON_STRING} a_object.item (a_key) as v then
				Result := decoded_string (v)
			end
		ensure
			string_returned_when_present:
				attached {JSON_STRING} a_object.item (a_key) as value implies
					attached Result as text and then text.same_string (decoded_string (value))
			non_string_not_returned:
				not attached {JSON_STRING} a_object.item (a_key) implies Result = Void
		end

	integer_64 (a_object: JSON_OBJECT; a_key: READABLE_STRING_8): detachable INTEGER_64_REF
		local
			s: STRING_8
		do
			if attached {JSON_NUMBER} a_object.item (a_key) as v then
				s := v.item
				if s.is_integer_64 then
					create Result
					Result.set_item (s.to_integer_64)
				end
			end
		ensure
			attached_result_matches_source:
				attached Result as value implies
					attached {JSON_NUMBER} a_object.item (a_key) as number and then
					number.item.is_integer_64 and then value.item = number.item.to_integer_64
		end

	boolean (a_object: JSON_OBJECT; a_key: READABLE_STRING_8; a_default: BOOLEAN): BOOLEAN
		do
			if attached {JSON_BOOLEAN} a_object.item (a_key) as v then
				Result := v.item
			else
				Result := a_default
			end
		ensure
			boolean_returned_when_present:
				attached {JSON_BOOLEAN} a_object.item (a_key) as value implies Result = value.item
			default_returned_otherwise:
				not attached {JSON_BOOLEAN} a_object.item (a_key) implies Result = a_default
		end

	object (a_object: JSON_OBJECT; a_key: READABLE_STRING_8): detachable JSON_OBJECT
		do
			if attached {JSON_OBJECT} a_object.item (a_key) as v then
				Result := v
			end
		ensure
			object_returned_when_present:
				attached {JSON_OBJECT} a_object.item (a_key) as value implies Result = value
			non_object_not_returned:
				not attached {JSON_OBJECT} a_object.item (a_key) implies Result = Void
		end

	array (a_object: JSON_OBJECT; a_key: READABLE_STRING_8): detachable JSON_ARRAY
		do
			if attached {JSON_ARRAY} a_object.item (a_key) as v then
				Result := v
			end
		ensure
			array_returned_when_present:
				attached {JSON_ARRAY} a_object.item (a_key) as value implies Result = value
			non_array_not_returned:
				not attached {JSON_ARRAY} a_object.item (a_key) implies Result = Void
		end

	string_list (a_object: JSON_OBJECT; a_key: READABLE_STRING_8): ARRAYED_LIST [STRING_32]
		do
			create Result.make (5)
			if attached array (a_object, a_key) as a then
				across a as c loop
					if attached {JSON_STRING} c.item as s then
						Result.extend (decoded_string (s))
					end
				end
			end
		ensure
			missing_array_is_empty:
				not attached {JSON_ARRAY} a_object.item (a_key) implies Result.is_empty
			bounded_by_source:
				attached {JSON_ARRAY} a_object.item (a_key) as value implies Result.count <= value.count
		end

feature -- Construction

	encoded_string (a_value: READABLE_STRING_GENERAL): JSON_STRING
			-- Preserve non-BMP text as UTF-8. EiffelStudio 25.02 otherwise
			-- emits e.g. \u1F680, which a JSON reader consumes as \u1F68 and '0'.
		local
			escaped: STRING_8
			scalars: STRING_32
			i: INTEGER
			code: NATURAL_32
		do
			scalars := {SYM_STRINGS}.unicode_scalars (a_value)
			create escaped.make (a_value.count)
			from i := 1 until i > scalars.count loop
				code := scalars.code (i)
				inspect code
				when 0 .. 31, 0x85, 0x2028, 0x2029 then
						-- Keep Unicode line boundaries inside a single JSONL record.
					escaped.append ("\u")
					escaped.append (code.to_natural_16.to_hex_string)
				when 0x22, 0x5C then
					escaped.extend ('\')
					escaped.extend (code.to_character_8)
				else
					{UTF_CONVERTER}.utf_32_code_into_utf_8_string_8 (code, escaped)
				end
				i := i + 1
			end
			create Result.make_from_escaped_json_string (escaped)
		ensure
			instance_free: class
		end

	string_array (a_values: ITERABLE [READABLE_STRING_GENERAL]): JSON_ARRAY
		do
			create Result.make_empty
			across a_values as c loop
				Result.extend (encoded_string (c.item))
			end
		ensure
			string_elements: contains_only_strings (Result)
		end

feature {NONE} -- Wire encoding

	is_valid_wire_text (a_text: READABLE_STRING_8): BOOLEAN
			-- Reject the entire input before JSON_STRING can skip or reinterpret
			-- invalid bytes in a key, label or protocol value. EiffelStudio 25.02's
			-- UTF_CONVERTER accepts overlong sequences and non-scalar code points.
		local
			i, n, remaining: INTEGER
			lead, second: NATURAL_32
		do
			n := a_text.count
			Result := True
			from i := 1 until i > n or else not Result loop
				lead := a_text.code (i)
				i := i + 1
				if lead > 0x7F then
					inspect lead
					when 0xC2 .. 0xDF then remaining := 1
					when 0xE0 .. 0xEF then remaining := 2
					when 0xF0 .. 0xF4 then remaining := 3
					else Result := False
					end
					if Result and then n - i + 1 >= remaining then
						second := a_text.code (i)
						Result := (lead /= 0xE0 or second >= 0xA0) and
							(lead /= 0xED or second < 0xA0) and
							(lead /= 0xF0 or second >= 0x90) and
							(lead /= 0xF4 or second < 0x90)
						from until remaining = 0 or else not Result loop
							Result := (a_text.code (i) & 0xC0) = 0x80
							i := i + 1
							remaining := remaining - 1
						end
					else
						Result := False
					end
				elseif lead < 0x20 then
						-- Only TAB, LF and CR can occur as raw JSON whitespace.
						-- The parser rejects them inside strings, except after a
						-- backslash where it accepts a nonstandard escape.
					Result := (lead = 9 or lead = 10 or lead = 13) and then
						(i = 2 or else a_text [i - 2] /= '\')
				end
			end
		end

feature {NONE} -- Contract support

	contains_only_strings (a_values: JSON_ARRAY): BOOLEAN
		do
			Result := True
			across a_values as cursor until not Result loop
				Result := attached {JSON_STRING} cursor.item
			end
		end

end
