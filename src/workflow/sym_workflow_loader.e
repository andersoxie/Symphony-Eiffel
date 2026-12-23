note
	description: "WORKFLOW.md discovery and YAML-front-matter loader."

class
	SYM_WORKFLOW_LOADER

create
	make

feature {NONE} -- Initialization

	make
		do
			create yaml.make
		ensure
			idle: not is_success and workflow = Void and error = Void
		end

feature -- Result

	workflow: detachable SYM_WORKFLOW

	error: detachable SYM_ERROR

	is_success: BOOLEAN
		do
			Result := workflow /= Void and error = Void
		ensure
			definition: Result = (workflow /= Void and error = Void)
		end

feature -- Loading

	load (a_path: PATH)
		local
			yaml_text, prompt_8: STRING_8
			config: detachable JSON_OBJECT
			yaml_start, closing_start, body_start: INTEGER
			prompt_32: STRING_32
		do
			workflow := Void
			error := Void
			if attached file_content (a_path) as content then
				if is_marker (content, 1) then
					yaml_start := line_end_after (content, 1)
					from closing_start := yaml_start until closing_start > content.count or else is_marker (content, closing_start) loop
						closing_start := line_end_after (content, closing_start)
					end
					if closing_start > content.count then
						set_error ("workflow_parse_error", "YAML front matter is missing its closing --- marker")
					else
						yaml_text := content.substring (yaml_start, closing_start - 1)
						yaml.parse (yaml_text)
						if not yaml.is_valid or else not attached yaml.root as r then
							if yaml.has_non_mapping_root then
								set_error ("workflow_front_matter_not_a_map", yaml.error_message)
							else
								set_error ("workflow_parse_error", yaml.error_message)
							end
						else
							config := r
							body_start := line_end_after (content, closing_start)
						end
					end
				else
					create config.make_empty
					body_start := 1
				end
				if attached config as parsed then
					prompt_8 := content.substring (body_start, content.count)
					if {SYM_STRINGS}.is_valid_utf_8 (prompt_8) then
						prompt_32 := {UTF_CONVERTER}.utf_8_string_8_to_string_32 (prompt_8)
						prompt_32.left_adjust
						prompt_32.right_adjust
						create workflow.make (parsed, prompt_32, a_path, hash.sha_256_bytes (content))
					else
						set_error ("workflow_parse_error", "Invalid UTF-8 in workflow prompt")
					end
				end
			end
		ensure
			complete_result: (workflow /= Void) /= (error /= Void)
			loaded_path_preserved: attached workflow as loaded implies
				loaded.path.is_equal (a_path.canonical_path)
		end

feature {NONE} -- File access

	file_content (a_path: PATH): detachable STRING_8
			-- A writer can lock or replace the file between the metadata check and open.
			-- Report one failed load and leave the next attempt to the workflow store.
		local
			f: RAW_FILE
			failed: BOOLEAN
			size: INTEGER
		do
			if failed then
				Result := Void
				set_error ("missing_workflow_file", "Cannot read workflow file: " + a_path.name)
			else
				create f.make_with_path (a_path)
				if not f.exists or else not f.is_plain or else not f.is_readable then
					set_error ("missing_workflow_file", "Cannot read workflow file: " + a_path.name)
				else
					f.open_read
					size := f.count
					f.read_stream (size)
					f.close
					if f.last_string.count = size then
						Result := f.last_string
					else
						set_error ("missing_workflow_file", "Incomplete read of workflow file: " + a_path.name)
					end
				end
			end
		rescue
			if attached f as open_file and then open_file.is_open_read then open_file.close end
			failed := True
			retry
		end

feature {NONE} -- Front matter splitting

	is_marker (s: STRING_8; a_start: INTEGER): BOOLEAN
			-- Is this line exactly "---"?
		require
			in_range: a_start >= 1 and a_start <= s.count + 1
		do
			Result := a_start + 2 <= s.count and then s.same_characters ("---", 1, 3, a_start) and then
				(a_start + 2 = s.count or else s [a_start + 3] = '%N' or else s [a_start + 3] = '%R')
		end

	line_end_after (s: STRING_8; a_start: INTEGER): INTEGER
			-- Advance over LF, CRLF or CR without changing the prompt or file signature.
		require
			within_line: s.valid_index (a_start)
		do
			from Result := a_start until Result > s.count or else s [Result] = '%N' or else s [Result] = '%R' loop
				Result := Result + 1
			end
			if Result <= s.count and then s [Result] = '%R' then Result := Result + 1 end
			if Result <= s.count and then s [Result] = '%N' then Result := Result + 1 end
		ensure
			advanced: Result > a_start
			in_range: Result <= s.count + 1
		end

	set_error (a_code, a_message: READABLE_STRING_GENERAL)
		do
			if error = Void then create error.make (a_code, a_message) end
		end

	yaml: SYM_YAML_PARSER

	hash: SYM_HASH once create Result end

invariant
	no_partial_workflow: error /= Void implies workflow = Void
	byte_signature: attached workflow as loaded implies loaded.signature.count = 64

end
