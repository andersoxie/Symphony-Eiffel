note
	description: "String normalization helpers shared by the scheduler and adapters."

class
	SYM_STRINGS

feature -- Normalization

	normalized (a_value: READABLE_STRING_GENERAL): STRING_32
			-- Trimmed, lowercase comparison form of `a_value'.
		do
			Result := a_value.to_string_32.twin
			Result.left_adjust
			Result.right_adjust
			Result.to_lower
		ensure
			trimmed: has_no_outer_whitespace (Result)
			lowercase: Result.same_string (Result.as_lower)
			empty_iff_blank: Result.is_empty = trimmed (a_value).is_empty
		end

	trimmed (a_value: READABLE_STRING_GENERAL): STRING_32
		do
			Result := a_value.to_string_32.twin
			Result.left_adjust
			Result.right_adjust
		ensure
			no_outer_whitespace: has_no_outer_whitespace (Result)
			not_longer: Result.count <= a_value.count
		end

	is_blank (a_value: READABLE_STRING_GENERAL): BOOLEAN
		do
			Result := trimmed (a_value).is_empty
		ensure
			definition: Result = trimmed (a_value).is_empty
		end

	normalized_labels (a_labels: ITERABLE [READABLE_STRING_GENERAL]): ARRAYED_LIST [STRING_32]
		local
			l_label: STRING_32
		do
			create Result.make (5)
			Result.compare_objects
			across a_labels as c loop
				l_label := normalized (c.item)
				if not l_label.is_empty and then not Result.has (l_label) then
					Result.extend (l_label)
				end
			end
		ensure
			normalized_and_unique: labels_are_normalized_and_unique (Result)
		end

	has_all_labels (a_labels, a_required: ITERABLE [READABLE_STRING_GENERAL]): BOOLEAN
			-- Does normalized `a_labels' contain every configured required label?
		local
			l_labels: ARRAYED_LIST [STRING_32]
			l_required: STRING_32
		do
			l_labels := normalized_labels (a_labels)
			Result := True
			across a_required as c until not Result loop
				l_required := normalized (c.item)
				Result := not l_required.is_empty and then l_labels.has (l_required)
			end
		ensure
			empty_finite_requirements:
				attached {FINITE [READABLE_STRING_GENERAL]} a_required as finite_required and then
					finite_required.is_empty implies Result
		end

	is_valid_utf_8 (a_text: READABLE_STRING_8): BOOLEAN
			-- UTF-8 encoding of Unicode scalars. EiffelStudio 25.02's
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
				end
			end
		ensure
			instance_free: class
			empty_is_valid: a_text.is_empty implies Result
		end

	unicode_scalars (a_value: READABLE_STRING_GENERAL): STRING_32
			-- The JSON reader leaves escaped UTF-16 pairs as separate code units.
			-- Combine those pairs and replace isolated surrogates before UTF-8 encoding.
		local
			i: INTEGER
			code, next_code: NATURAL_32
		do
			create Result.make (a_value.count)
			from i := 1 until i > a_value.count loop
				code := a_value.code (i)
				if code >= 0xD800 and code <= 0xDBFF and i < a_value.count then
					next_code := a_value.code (i + 1)
					if next_code >= 0xDC00 and next_code <= 0xDFFF then
						code := ((code - 0xD800) |<< 10) + (next_code - 0xDC00) + 0x10000
						i := i + 1
					end
				end
				if (code >= 0xD800 and code <= 0xDFFF) or code > 0x10FFFF then
					code := 0xFFFD
				end
				Result.append_code (code)
				i := i + 1
			end
		ensure
			instance_free: class
			not_longer: Result.count <= a_value.count
			at_most_two_units_per_scalar: Result.count >= a_value.count - Result.count
			scalars_only: across Result as c all
				c.item.natural_32_code <= 0x10FFFF and then
				(c.item.natural_32_code < 0xD800 or c.item.natural_32_code > 0xDFFF)
			end
		end

	utf_8 (a_value: READABLE_STRING_GENERAL): STRING_8
		local
			u: UTF_CONVERTER
		do
			create u
			Result := u.utf_32_string_to_utf_8_string_8 (a_value.as_string_32)
		ensure
			empty_preserved: a_value.is_empty implies Result.is_empty
		end

feature {NONE} -- Contract support

	has_no_outer_whitespace (a_value: READABLE_STRING_GENERAL): BOOLEAN
		do
			Result := a_value.is_empty or else
				(not a_value [1].is_space and then not a_value [a_value.count].is_space)
		end

	labels_are_normalized_and_unique (a_labels: ARRAYED_LIST [STRING_32]): BOOLEAN
		local
			i: INTEGER
		do
			Result := a_labels.object_comparison
			from i := 1 until i > a_labels.count or else not Result loop
				Result := not a_labels [i].is_empty and then
					a_labels [i].same_string (a_labels [i].as_lower) and then
					a_labels.occurrences (a_labels [i]) = 1
				i := i + 1
			end
		end

end
