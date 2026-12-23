note
	description: "Small typed facade over Eiffel JSON values."

class
	SYM_JSON

feature -- Parsing

	parsed_value (a_text: READABLE_STRING_8): detachable JSON_VALUE
		do
			Result := parsed_wire_value (a_text, False)
		ensure
			attached_result_has_representation:
				attached Result as value implies not value.representation.is_empty
		end

	parsed_tracker_value (a_text: READABLE_STRING_8): detachable JSON_VALUE
			-- Never let a malformed escape become a valid U+FFFD label or issue ID.
		do
			Result := parsed_wire_value (a_text, True)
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
			preserved_string_bytes: attached {JSON_STRING} a_value as s implies
				attached {JSON_STRING} Result as copy_text and then copy_text.item.same_string (s.item)
			preserved_fields: attached {JSON_OBJECT} a_value as o implies
				attached {JSON_OBJECT} Result as copy_object and then copy_object.count = o.count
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

	protocol_id (a_object: JSON_OBJECT; a_key: READABLE_STRING_8): detachable STRING_32
			-- A malformed escape must never alias a literal replacement
			-- character in a thread or turn ID. Keep display text forgiving.
		require
			id_field_named: not a_key.is_empty
		local
			raw: STRING_32
		do
			if attached {JSON_STRING} a_object.item (a_key) as v then
				raw := v.unescaped_string_32
				if {SYM_JSON_PARSER}.has_paired_surrogates (raw) then
					Result := {SYM_STRINGS}.unicode_scalars (raw)
				end
			end
		ensure
			valid_id_only: attached Result as id implies
				attached {JSON_STRING} a_object.item (a_key) as source and then
				{SYM_JSON_PARSER}.has_paired_surrogates (source.unescaped_string_32) and then
				id.same_string (decoded_string (source))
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
				-- REAL_64.out can round a fractional wire value to integer text.
				-- Never let such a value impersonate an issue or request ID.
			if attached {JSON_NUMBER} a_object.item (a_key) as v and then (v.is_integer or v.is_natural) then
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
					(number.is_integer or number.is_natural) and then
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
			no_raw_breaks: not Result.item.has ('%N') and not Result.item.has ('%R')
			empty_preserved: Result.item.is_empty = a_value.is_empty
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

	parsed_wire_value (a_text: READABLE_STRING_8; a_tracker: BOOLEAN): detachable JSON_VALUE
		local
			p: SYM_JSON_PARSER
		do
			if not a_text.is_empty and then is_valid_wire_text (a_text) then
					-- The SDK trims mutable buffers in place. Keep process
					-- output and JSONL records intact, including their padding.
				if a_text [1].is_space or else a_text [a_text.count].is_space then
					create p.make_with_string (create {STRING_8}.make_from_string (a_text))
				else
					create p.make_with_string (a_text)
				end
				if a_tracker then p.require_scalar_values end
				p.parse_content
				if p.is_valid then
					Result := p.parsed_json_value
				end
			end
		ensure
			empty_rejected: a_text.is_empty implies Result = Void
			input_not_trimmed: a_text.count = old a_text.count
		end

	is_valid_wire_text (a_text: READABLE_STRING_8): BOOLEAN
			-- The SDK's string reader treats EOF like an embedded NUL. For an
			-- unterminated string it can continue appending until out of memory
			-- when assertions are off. Check boundaries before handing it bytes.
		require
			sdk_input_present: not a_text.is_empty
		local
			i: INTEGER
			c: CHARACTER_8
			quoted, escaped: BOOLEAN
			closers: ARRAYED_STACK [CHARACTER_8]
		do
			Result := {SYM_STRINGS}.is_valid_utf_8 (a_text)
			create closers.make (8)
			from i := 1 until i > a_text.count or else not Result loop
				c := a_text [i]
				if c.code < 0x20 then
					Result := not quoted and then (c = '%T' or c = '%N' or c = '%R')
				elseif escaped then
					escaped := False
					if c = 'u' then
							-- An incomplete key escape can otherwise consume the
							-- closing quote and brace and advance beyond EOF.
						Result := a_text.count - i >= 4 and then
							a_text [i + 1].is_hexa_digit and then a_text [i + 2].is_hexa_digit and then
							a_text [i + 3].is_hexa_digit and then a_text [i + 4].is_hexa_digit
						if Result then i := i + 4 end
					end
				elseif c = '"' then
					quoted := not quoted
				elseif c = '\' and then quoted then
					escaped := True
				elseif not quoted then
						-- A missing closer can also take the SDK past EOF when
						-- it advances to the next object key or value.
					inspect c
					when '{' then closers.extend ('}')
					when '[' then closers.extend (']')
					when '}', ']' then
						Result := not closers.is_empty and then closers.item = c
						if Result then closers.remove end
					else
					end
				end
				i := i + 1
			end
			Result := Result and then not quoted and then closers.is_empty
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
