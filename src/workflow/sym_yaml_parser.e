note
	description: "Adapt EiffelStudio YAML documents to the JSON configuration used by Symphony."
	license: "Apache-2.0"

class
	SYM_YAML_PARSER

create
	make

feature {NONE} -- Initialization

	make
		do
			create error_message.make_empty
		end

feature -- Result

	root: detachable JSON_OBJECT

	error_message: STRING_32

	has_non_mapping_root: BOOLEAN

	is_valid: BOOLEAN
		do
			Result := root /= Void
		end

feature -- Parsing

	parse (a_yaml: READABLE_STRING_8)
			-- Keep the source text and intermediate YAML tree local to this load.
		local
			reader: SYM_WORKFLOW_YAML_READER
			document: detachable YAML_DOCUMENT
			source: STRING_32
			failed: BOOLEAN
		do
			root := Void
			has_non_mapping_root := False
			create error_message.make_empty
			if failed then
				error_message := "Unexpected error reading YAML front matter"
			elseif not {UTF_CONVERTER}.is_valid_utf_8_string_8 (a_yaml) then
				error_message := "Invalid UTF-8 in YAML front matter"
			else
				create reader.make
					-- The library scans for LF when advancing over a block scalar line.
					-- Normalize physical breaks before parsing any quoted escapes.
				source := {UTF_CONVERTER}.utf_8_string_8_to_string_32 (a_yaml)
				if source.has ('%R') then
					source.replace_substring_all ("%R%N", "%N")
					source.replace_substring_all ("%R", "%N")
				end
				document := reader.parse_document (source)
				if attached reader.errors as errors and then not errors.is_empty then
					error_message := errors.first
				elseif not attached document or else not attached document.root as value then
					create root.make_empty
				elseif not attached {YAML_MAPPING} value as mapping then
					has_non_mapping_root := True
					error_message := "document root must be a map"
				else
					root := json_object (mapping)
				end
			end
		ensure
			complete_result: is_valid = error_message.is_empty
			non_map_is_error: has_non_mapping_root implies not is_valid
		rescue
			failed := True
			retry
		end

feature {NONE} -- Conversion

	json_object (a_mapping: YAML_MAPPING): JSON_OBJECT
		do
			create Result.make_empty
			across a_mapping as entry loop
				Result.put (json_value (entry.item), json_string (entry.key.value))
			end
		end

	json_value (a_value: YAML_VALUE): JSON_VALUE
		local
			items: JSON_ARRAY
		do
			if attached {YAML_MAPPING} a_value as mapping then
				Result := json_object (mapping)
			elseif attached {YAML_SEQUENCE} a_value as sequence then
				create items.make (sequence.count)
				across sequence as entry loop
					items.extend (json_value (entry.item))
				end
				Result := items
			elseif attached {YAML_BOOLEAN} a_value as flag then
				create {JSON_BOOLEAN} Result.make (flag.value)
			elseif attached {YAML_INTEGER} a_value as number then
				create {JSON_NUMBER} Result.make_integer (number.value)
			elseif attached {YAML_SCALAR} a_value as scalar and then not scalar.is_null then
				Result := json_string (scalar.to_string_value)
			else
				create {JSON_NULL} Result
			end
		end

	json_string (a_text: STRING_32): JSON_STRING
			-- EiffelStudio 25.02's JSON encoder emits a single four-digit escape
			-- for non-Latin characters. Keep supplementary characters as UTF-8.
		local
			start, i: INTEGER
		do
			create Result.make_from_string ("")
			from start := 1; i := 1 until i > a_text.count loop
				if a_text.code (i) > 0xFFFF then
					Result.append_string_32 (a_text.substring (start, i - 1))
					{UTF_CONVERTER}.utf_32_code_into_utf_8_string_8 (a_text.code (i), Result.item)
					start := i + 1
				end
				i := i + 1
			end
			Result.append_string_32 (a_text.substring (start, a_text.count))
		end

end
