note
	description: "Read protocol field names independently of their JSON escape spelling."

class
	SYM_JSON_PARSER

inherit
	JSON_PARSER
		redefine
			next_json_object, next_json_value, next_json_string
		end

create
	make_with_string

feature {NONE} -- Object keys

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
		end

	next_json_string: detachable JSON_STRING
		local
			name: STRING_32
		do
			Result := Precursor
			if attached keys as seen and then attached Result as key then
				name := key.unescaped_string_32
				if key.item.has ('\') then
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
