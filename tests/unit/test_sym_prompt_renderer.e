note
	testing: "execution/serial/symphony"

class
	TEST_SYM_PROMPT_RENDERER

inherit
	EQA_TEST_SET

feature -- Rendering

	test_fields_nested_values_indices_and_filters
		local
			issue: SYM_ISSUE
			renderer: SYM_PROMPT_RENDERER
			native_ref, owner: JSON_OBJECT
			labels: ARRAYED_LIST [STRING_32]
			attempt: INTEGER_64_REF
		do
			create issue.make ("opaque-42", "EIFFEL-42", "Strict prompts", "Todo")
			issue.set_description ("  Mixed Case  ")
			create labels.make (2)
			labels.extend ("Backend")
			labels.extend ("Urgent")
			issue.set_labels (labels)
			create owner.make_empty
			owner.put_string ("Ada", "name")
			create native_ref.make_empty
			native_ref.put (owner, "owner")
			issue.set_native_ref (native_ref)
			create attempt
			attempt.set_item (3)
			create renderer.make

			renderer.render (
				"{{ issue.identifier | downcase }}|{{ issue.description | strip | upcase }}|{{ issue.native_ref.owner.name }}|{{ issue.labels[1] }}|{{ attempt }}|{{ issue.labels | json }}",
				issue,
				attempt
			)

			assert ("render succeeded", renderer.is_success)
			assert (
				"rendered values",
				renderer.rendered_prompt.same_string ("eiffel-42|MIXED CASE|Ada|urgent|3|[%"backend%",%"urgent%"]")
			)
		end

	test_unicode_member_names
			-- U+10400 is a Deseret letter. A JSON escape consumes exactly
			-- four hex digits, so "\u10400" means U+1040 followed by "0".
		local
			issue: SYM_ISSUE
			renderer: SYM_PROMPT_RENDERER
			json: SYM_JSON
			source: STRING_8
			prompt: STRING_32
		do
			create issue.make ("opaque-42", "EIFFEL-42", "Unicode keys", "Todo")
			create renderer.make
			create json
			prompt := {STRING_32} "{{ issue.native_ref.key%/66560/ }}"
			across <<json.encoded_string ({STRING_32} "key%/66560/").item, "key\ud801\udc00">> as key loop
				source := "{%"key\u10400%":%"other%",%"" + key.item + "%":%"expected%"}"
				issue.set_native_ref (json.parsed_object (source))
				renderer.render (prompt, issue, Void)
				assert ("literal and escaped supplementary key", renderer.is_success and then
					renderer.rendered_prompt.same_string ("expected"))
			end
			issue.set_native_ref (json.parsed_object ("{%"key\u10400%":%"other%"}"))
			renderer.render (prompt, issue, Void)
			assert ("no match for a five-digit escape", not renderer.is_success and renderer.rendered_prompt.is_empty)
			issue.set_native_ref (json.parsed_object ("{%"caf\u00e9%":%"coffee%"}"))
			renderer.render ({STRING_32} "{{ issue.native_ref.caf%/233/ }}", issue, Void)
			assert ("escaped BMP key renders after failure", renderer.is_success and then
				renderer.rendered_prompt.same_string ("coffee"))
		end

	test_json_control_characters
		local
			issue: SYM_ISSUE
			renderer: SYM_PROMPT_RENDERER
			json: SYM_JSON
			yaml: SYM_YAML_PARSER
		do
			create issue.make ("opaque-42", "EIFFEL-42", "Control characters", "Todo")
			create json
			create renderer.make
			issue.set_native_ref (json.parsed_object ("{%"key\u001b%":%"value\u001b%"}"))
			renderer.render ("{{ issue.native_ref | json }}", issue, Void)
			assert ("control characters stay escaped in filtered JSON", renderer.is_success and then
				renderer.rendered_prompt.same_string ("{%"key\u001B%":%"value\u001b%"}"))

			create yaml.make
			yaml.parse ("%"key\u001b%": %"value\u0001%"")
			assert ("workflow keys and values produce valid JSON", attached yaml.root as root and then
				root.representation.same_string ("{%"key\u001B%":%"value\u0001%"}"))

			across <<"%/0/", "%/1/", "%/11/", "%/27/", "%/31/", "\%T", "\%R">> as invalid loop
				assert ("raw controls rejected", json.parsed_object ("{%"key%":%"a" + invalid.item + "b%"}") = Void)
			end
			assert ("valid whitespace remains legal", json.parsed_object ("{%N%T%"key%": %"a\tb%"%R%N}") /= Void)
		end

	test_if_else_and_blocker_loop
		local
			issue: SYM_ISSUE
			renderer: SYM_PROMPT_RENDERER
			first, second: SYM_BLOCKER
		do
			create issue.make ("opaque-9", "EIFFEL-9", "Blocked issue", "Todo")
			create first.make ("dep-1", {STRING_32} "DEP-%/128640/", "In Progress")
			create second.make ("dep-2", Void, "Todo")
			issue.blocked_by.extend (first)
			issue.blocked_by.extend (second)
			create renderer.make

			renderer.render (
				"{%% if issue.description %%}has body{%% else %%}no body{%% endif %%}{%% for blocker in issue.blocked_by %%}[{{ blocker.identifier | default: 'unknown' }}]{%% endfor %%}",
				issue,
				Void
			)

			assert ("render succeeded", renderer.is_success)
			assert ("selected branch and loop", renderer.rendered_prompt.same_string ({STRING_32} "no body[DEP-%/128640/][unknown]"))
		end

	test_null_attempt_and_empty_loop
		local
			issue: SYM_ISSUE
			renderer: SYM_PROMPT_RENDERER
		do
			create issue.make ("opaque-1", "EIF-1", "First attempt", "Todo")
			create renderer.make
			renderer.render (
				"A={{ attempt | default: 0 }}{%% for label in issue.labels %%} {{ label }}{%% endfor %%}",
				issue,
				Void
			)
			assert ("render succeeded", renderer.is_success)
			assert ("null defaults and empty array iterates zero times", renderer.rendered_prompt.same_string ("A=0"))
		end

feature -- Strict failures

	test_unknown_variable_fails
		local
			issue: SYM_ISSUE
			renderer: SYM_PROMPT_RENDERER
		do
			create issue.make ("opaque-1", "EIF-1", "Strict", "Todo")
			create renderer.make
			renderer.render ("{{ missing.ticket_id }}", issue, Void)
			assert ("failed", not renderer.is_success)
			assert (
				"render error",
				attached renderer.error as e and then e.code.same_string ("template_render_error")
			)
			assert ("no partial result", renderer.rendered_prompt.is_empty)
		end

	test_unknown_filter_fails
		local
			issue: SYM_ISSUE
			renderer: SYM_PROMPT_RENDERER
		do
			create issue.make ("opaque-1", "EIF-1", "Strict", "Todo")
			create renderer.make
			renderer.render ("{{ issue.title | mystery }}", issue, Void)
			assert ("failed", not renderer.is_success)
			assert (
				"render error",
				attached renderer.error as e and then e.code.same_string ("template_render_error")
			)
		end

	test_malformed_in_unselected_branch_fails
		local
			issue: SYM_ISSUE
			renderer: SYM_PROMPT_RENDERER
		do
			create issue.make ("opaque-1", "EIF-1", "Strict", "Todo")
			create renderer.make
			renderer.render (
				"{%% if true %%}selected{%% else %%}{{ issue.title {%% endif %%}",
				issue,
				Void
			)
			assert ("failed", not renderer.is_success)
			assert (
				"parse error",
				attached renderer.error as e and then e.code.same_string ("template_parse_error")
			)
		end

end
