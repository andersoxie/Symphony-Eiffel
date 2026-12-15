note
	description: "EiffelStudio YAML reader with strict workflow mapping and scalar rules."
	license: "Apache-2.0"

class
	SYM_WORKFLOW_YAML_READER

inherit
	YAML_PARSER
		redefine
			parse_document, parse_value, parse_plain_or_mapping, parse_block_sequence, parse_flow_key,
			parse_single_quoted_scalar, parse_double_quoted_scalar,
			resolve_scalar, parse_escape_sequence, skip_blanks_and_comments, add_error
		end

create
	make

feature -- Parsing

	parse_document (a_yaml: READABLE_STRING_GENERAL): detachable YAML_DOCUMENT
		do
			Result := Precursor (a_yaml)
			skip_blanks_and_comments
			if not at_end then
				add_error ("unexpected content after the YAML document")
			end
		end

feature {NONE} -- Document and collection boundaries

	depth: INTEGER

	continuation_indent: INTEGER
			-- Minimum indentation inside the enclosing block entry.

	flow_end: CHARACTER_32
			-- Expected closing delimiter, or zero in block context.

	flow_key_count: INTEGER
			-- YAML_MAPPING replaces duplicate keys. Count the keys before insertion.

	parse_value (a_indent: INTEGER): detachable YAML_VALUE
		local
			outer_end: CHARACTER_32
			outer_count, start_column, start_line: INTEGER
		do
			skip_blanks_and_comments
			if at_end or else (depth = 0 and then is_document_end) then
				-- Empty document.
			elseif depth = 0 and then column /= 1 then
				add_error ("document root must start at indentation zero")
			elseif depth >= 100 then
				add_error ("too many nested YAML values")
			elseif flow_end = '}' and then (current_char = ',' or current_char = '}') then
				create {YAML_NULL} Result
			elseif flow_end /= '%U' and then (current_char = ',' or current_char = ']' or current_char = '}') then
				add_error ("expected a flow value")
			elseif current_char = '!' or current_char = '&' or current_char = '*' then
				add_error ("workflow values cannot use tags, anchors or aliases")
			elseif flow_end /= '%U' and then (current_char = '|' or current_char = '>' or is_sequence_item) then
				add_error ("block value in flow collection")
			elseif current_char = '|' or current_char = '>' then
				Result := block_string (a_indent)
			else
				outer_end := flow_end
				outer_count := flow_key_count
				start_column := column
				start_line := line
				if current_char = '[' then
					flow_end := ']'
				elseif current_char = '{' then
					flow_end := '}'
					flow_key_count := 0
				end
				depth := depth + 1
				Result := Precursor (a_indent)
				flow_end := outer_end
				if attached {YAML_MAPPING} Result as map and then map.is_flow_style and then map.count /= flow_key_count then
					add_error ("duplicate map key")
				end
				flow_key_count := outer_count
				if flow_end /= '%U' then
					skip_blanks_and_comments
					if not at_end and then current_char /= ',' and then current_char /= flow_end then
						add_error ("expected comma or closing flow delimiter")
					end
				elseif attached {YAML_STRING} Result as key then
					skip_blanks
					if not at_end and then current_char = ':' then
						if line /= start_line then
							add_error ("map key must be on one line")
						else
							Result := block_mapping (key, start_column - 1)
						end
					end
				end
				depth := depth - 1
			end
		end

	parse_flow_key: detachable YAML_STRING
			-- Count only keys with a separator. Reject malformed keys before the flow loop retries.
		do
			Result := mapping_key
			if not has_error then flow_key_count := flow_key_count + 1 end
		end

	mapping_key: YAML_STRING
			-- A sequence marker or node property must never become part of a setting name.
		local
			start_line: INTEGER
		do
			start_line := line
			if is_sequence_item or else ({STRING_32} "!&*|>[{").has (current_char) then
				add_error ("expected a string map key")
				create Result.make_plain ("")
			else
				inspect current_char
				when '%'' then Result := parse_single_quoted_scalar
				when '"' then Result := parse_double_quoted_scalar
				else create Result.make_plain (plain_text (flow_end /= '%U'))
				end
				skip_blanks
				if line /= start_line or else Result.value.is_empty or else at_end or else current_char /= ':' then
					add_error ("expected a single-line map key and ':'")
				end
			end
		end

	is_document_end: BOOLEAN
		do
			Result := column = 1 and then looking_at ("...") and then
				(at_position (position + 3) or else peek_char (3).is_space)
		end

	skip_blanks_and_comments
		local
			start_line, start: INTEGER
		do
			start_line := line
			start := position
			Precursor
			if not at_end and then flow_end = '%U' and then (line /= start_line or start = 1) and then
				column - 1 /= current_indent
			then
				add_error ("tabs are not allowed for YAML indentation")
			end
		end

	add_error (a_message: STRING_32)
			-- Fail fast. In particular, never retry an unconsumed flow delimiter.
		do
			if not has_error then
				if flow_end /= '%U' and then at_end then
					Precursor ("unterminated flow collection")
				else
					Precursor (a_message.as_lower)
				end
				if attached content as input then
					position := input.count + 1
				end
			end
		end

feature {NONE} -- Block collections

	parse_plain_or_mapping (a_indent: INTEGER): detachable YAML_VALUE
			-- Keep keys as strings. Quoted and plain keys both enter block_mapping in parse_value.
		local
			text: STRING_32
		do
			if is_sequence_item then
				-- The library dispatches "- " but treats a dash alone on a line as text.
				Result := parse_block_sequence (a_indent)
			else
				text := plain_text (False)
				Result := resolve_scalar (text, flow_end = '%U' and then not at_end and then current_char = ':')
			end
		end

	is_sequence_item: BOOLEAN
		do
			Result := current_char = '-' and then (at_position (position + 1) or else peek_char (1).is_space)
		end

	parse_block_sequence (a_indent: INTEGER): YAML_SEQUENCE
			-- Require sibling dashes at the same indentation, including bare dashes.
		local
			margin: INTEGER
		do
			create Result.make
			margin := column - 1
			from until at_end or else column - 1 /= margin or else not is_sequence_item loop
				Result.extend (block_value (margin))
				skip_blanks_and_comments
			end
		end

	block_value (a_indent: INTEGER): YAML_VALUE
			-- Read past ':' or '-'. An empty entry must not consume its sibling.
		local
			start_line, indent, outer_indent: INTEGER
			is_pair, inline_value: BOOLEAN
		do
			is_pair := current_char = ':'
			start_line := line
			advance (1)
			skip_blanks_and_comments
			inline_value := line = start_line
			indent := column - 1
			outer_indent := continuation_indent
			continuation_indent := a_indent + 1
				-- Only an empty mapping value can introduce an indentless sequence.
			if not at_end and then (inline_value or else indent > a_indent or else
				(is_pair and then indent = a_indent and then is_sequence_item)) and then
				attached parse_value (a_indent) as v
			then
				Result := v
				if is_pair and then inline_value and then
					((attached {YAML_MAPPING} v as map and then not map.is_flow_style) or else
					(attached {YAML_SEQUENCE} v as seq and then not seq.is_flow_style))
				then
					add_error ("nested block collection must start on a new line")
				end
			else
				create {YAML_NULL} Result
			end
			continuation_indent := outer_indent
		end

	plain_text (a_flow_key: BOOLEAN): STRING_32
			-- Punctuation in unquoted commands is significant outside flow collections.
		do
			create Result.make (32)
			from until
				at_end or else current_char = '%N' or else current_char = '%R' or else
				(current_char = '#' and then (Result.is_empty or else peek_char (-1).is_space)) or else
				(current_char = ':' and then (a_flow_key or else at_position (position + 1) or else peek_char (1).is_space)) or else
				(flow_end /= '%U' and then ({STRING_32} ",[]{}").has (current_char))
			loop
				Result.append_character (current_char)
				advance (1)
			end
			Result.right_adjust
		end

	block_mapping (a_first_key: YAML_STRING; a_indent: INTEGER): YAML_MAPPING
			-- Require one value per unique key, including quoted keys.
		local
			key: YAML_STRING
			done: BOOLEAN
		do
			create Result.make
			from key := a_first_key until done or at_end loop
				if key.value.is_empty or else current_char /= ':' then
					add_error ("expected a map entry")
				elseif Result.has_key (key) then
					add_error ("duplicate map key")
				else
					Result.put (block_value (a_indent), key)
					skip_blanks_and_comments
					if at_end or else column - 1 < a_indent or else is_document_end then
						done := True
					elseif column - 1 > a_indent then
						add_error ("unexpected indentation in map")
					else
						key := mapping_key
					end
				end
			end
		end

feature {NONE} -- Workflow scalar types

	parse_single_quoted_scalar: YAML_STRING
		do
			create Result.make_single_quoted (quoted_text ('%''))
		end

	parse_double_quoted_scalar: YAML_STRING
		do
			create Result.make_double_quoted (quoted_text ('"'))
		end

	quoted_text (a_quote: CHARACTER_32): STRING_32
			-- Fold physical breaks while we can still distinguish them from decoded escapes.
		local
			c: CHARACTER_32
			blanks: INTEGER
			closed: BOOLEAN
		do
			create Result.make (50)
			advance (1)
			from until at_end or closed loop
				c := current_char
				if c = a_quote then
					advance (1)
					if c = '%'' and then not at_end and then current_char = '%'' then
						Result.append_character (c)
						advance (1)
						blanks := 0
					else
						closed := True
					end
				elseif c = '\' and then a_quote = '"' then
					if peek_char (1) = '%N' then
						advance (1)
						append_quoted_break (Result, True)
					else
						Result.append_character (parse_escape_sequence)
					end
					blanks := 0
				elseif c = '%N' then
					Result.remove_tail (blanks)
					append_quoted_break (Result, False)
					blanks := 0
				else
					Result.append_character (c)
					if c = ' ' or c = '%T' then blanks := blanks + 1 else blanks := 0 end
					advance (1)
				end
			end
			if not closed then
				add_error ("unterminated quoted string")
			elseif not at_end and then current_char = '#' then
				add_error ("expected whitespace before a comment")
			end
		end

	append_quoted_break (a_text: STRING_32; a_escaped: BOOLEAN)
			-- Empty continuation lines each contribute one LF. Ignore indentation.
		do
			advance_line
			skip_blanks
			if not at_end and then current_char = '%N' then
				from until at_end or else current_char /= '%N' loop
					a_text.append_character ('%N')
					advance_line
					skip_blanks
				end
			elseif not a_escaped then
				a_text.append_character (' ')
			end
			if not at_end and then current_indent < continuation_indent then
				add_error ("insufficient indentation in quoted string")
			end
		end

	parse_escape_sequence: CHARACTER_32
			-- The library accepts unknown escapes and invalid hex as literal data.
			-- Check them before a malformed hook can turn into a different command.
		local
			digits: INTEGER
			hex: STRING_32
		do
			inspect peek_char (1)
			when '0', 'b', 't', 'n', 'f', 'r', ' ', '"', '/', '\' then Result := Precursor
			when 'a' then advance (2); Result := '%/7/'
			when 'v' then advance (2); Result := '%/11/'
			when 'e' then advance (2); Result := '%/27/'
			when '_' then advance (2); Result := '%/160/'
			when 'N' then advance (2); Result := '%/133/'
			when 'L' then advance (2); Result := '%/8232/'
			when 'P' then advance (2); Result := '%/8233/'
			when 'x' then digits := 2
			when 'u' then digits := 4
			when 'U' then digits := 8
			else add_error ("invalid escape in double-quoted string")
			end
			if digits > 0 and then attached content as input then
				advance (2)
				hex := input.substring (position, (position + digits - 1).min (input.count))
				if hex.count /= digits or else across hex as c some not c.item.is_hexa_digit end then
					add_error ("invalid hexadecimal escape")
				else
					Result := hex_to_char (hex)
					advance (digits)
					if Result.natural_32_code > 0x10FFFF or else (Result.code >= 0xD800 and Result.code <= 0xDFFF) then
						add_error ("invalid Unicode escape")
					end
				end
			end
		end

	resolve_scalar (a_text: STRING_32; for_key: BOOLEAN): YAML_SCALAR
			-- Only decimal integers, true/false and null are typed in workflow configuration.
		do
			if not for_key and then (a_text.is_empty or else a_text.same_string ("~") or else
				a_text.is_case_insensitive_equal ("null") or else a_text.is_case_insensitive_equal ("true") or else
				a_text.is_case_insensitive_equal ("false"))
			then
				Result := Precursor (a_text, False)
			elseif not for_key and then a_text.is_integer_64 then
				create {YAML_INTEGER} Result.make_integer_64 (a_text.to_integer_64)
			else
				if not for_key and then is_integer_string (a_text) and then a_text.count > 1 and then
					across a_text as c all c.item.is_digit or c.item = '+' or c.item = '-' end
				then
					add_error ("integer is outside the signed 64-bit range")
				end
				create {YAML_STRING} Result.make_plain (a_text)
			end
		end

	block_string (a_indent: INTEGER): YAML_STRING
			-- Preserve script whitespace. Chomp only physical line breaks, including at EOF.
		local
			fold, extra, previous_extra, done: BOOLEAN
			chomp: CHARACTER_32
			indent, margin, breaks: INTEGER
			text: STRING_32
		do
			fold := current_char = '>'
			advance (1)
			if not at_end and then (current_char = '-' or current_char = '+') then
				chomp := current_char
				advance (1)
			end
			skip_blanks
			if not at_end and then current_char = '#' then
				skip_to_end_of_line
			elseif not at_end and then current_char /= '%N' and then current_char /= '%R' then
				add_error ("invalid block scalar indicator")
			end
			advance_line
			create text.make (80)
			from until at_end or done loop
				indent := current_indent
					-- Spaces beyond the margin and tabs in the script are content.
				if (margin = 0 or indent <= margin) and then
					(at_position (position + indent) or else peek_char (indent) = '%N')
				then
					advance (indent)
				elseif indent <= a_indent or else indent < margin then
					done := True
				else
					if margin = 0 then margin := indent end
					extra := indent > margin or else peek_char (margin) = '%T'
					if fold and then not text.is_empty and then not previous_extra and then not extra then
						if breaks = 1 then text.append_character (' ') end
						breaks := breaks - 1
					end
					text.append (create {STRING_32}.make_filled ('%N', breaks))
					breaks := 0
					advance (margin)
					text.append (read_rest_of_line)
					previous_extra := extra
				end
				if not done and then not at_end then
					breaks := breaks + 1
					advance_line
				end
			end
			if chomp = '+' then
				text.append (create {STRING_32}.make_filled ('%N', breaks))
			elseif chomp /= '-' and then breaks > 0 and then not text.is_empty then
				text.append_character ('%N')
			end
			if fold then create Result.make_folded (text) else create Result.make_literal (text) end
		end

end
