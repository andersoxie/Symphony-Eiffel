note
	description: "Workflow front matter parsing and reloads with the EiffelStudio YAML library."
	license: "Apache-2.0"
	testing: "execution/serial/symphony"

class
	TEST_SYM_YAML_PARSER

inherit
	EQA_TEST_SET

feature -- Tests

	test_strict_workflow_utf_8
			-- Invalid UTF-8 cannot turn into a different routing rule or prompt.
		local
			file: RAW_FILE
			store: SYM_WORKFLOW_STORE
			previous: detachable SYM_WORKFLOW
			config: detachable SYM_CONFIG
			header, rocket: STRING_8
			parser: SYM_YAML_PARSER
		do
			header := "---%Ntracker: {kind: memory, active_states: [Todo], terminal_states: [Done]}%N---%N"
			create file.make_open_temporary
			file.put_string (header + "Original")
			file.close
			create store.make (file.path)
			previous := store.workflow
			config := store.config
			assert ("valid starting pair", store.is_ready)

			create parser.make
			across <<"%/193/%/173/", "%/224/%/129/%/173/", "%/240/%/128/%/129/%/173/",
				"%/237/%/160/%/128/", "%/244/%/144/%/128/%/128/", "%/255/", "%/240/%/159/%/154/">> as invalid loop
				parser.parse ("required_labels: [%"ready" + invalid.item + "%"]")
				assert ("malformed YAML scalar rejected", not parser.is_valid)
				across <<"---%Ntracker: {kind: " + invalid.item + "emory, active_states: [Todo], terminal_states: [Done]}%N---%NChanged",
					header + "Changed" + invalid.item, "Plain prompt" + invalid.item>> as content loop
					file.open_write
					file.put_string (content.item)
					file.close
					store.reload
					assert ("malformed workflow rejected", attached store.last_error as err and then err.code.same_string ("workflow_parse_error"))
					assert ("last good pair retained", not store.changed and store.workflow = previous and store.config = config)
				end
			end
			rocket := "%/240/%/159/%/154/%/128/"
			file.open_write
			file.put_string (header + "Fixed " + rocket)
			file.close
			store.reload
			file.delete
			assert ("valid UTF-8 after malformed input", store.changed and then store.last_error = Void and then
				attached store.workflow as current_workflow and then current_workflow.prompt_template.same_string ({STRING_32} "Fixed %/128640/"))
		end

	test_generated_workflow_and_reload
		local
			root, tracker, hooks: YAML_MAPPING
			writer: YAML_WRITER
			state: STRING_32
			workflow_file: RAW_FILE
			store: SYM_WORKFLOW_STORE
			original_workflow: detachable SYM_WORKFLOW
			original_config: detachable SYM_CONFIG
		do
			state := {STRING_32} "P%/229/g%/229/r"
			create tracker.make
			tracker.put_string ("memory", "kind")
			tracker.put (create {YAML_SEQUENCE}.make_from_string_list (<<state>>), "active_states")
			tracker.put (create {YAML_SEQUENCE}.make_from_string_list (<<"Done">>), "terminal_states")
			create root.make
			root.put (tracker, "tracker")
			create hooks.make
			hooks.put_string ("echo original", "before_run")
			root.put (hooks, "hooks")
			create writer.make
			writer.write_document (create {YAML_DOCUMENT}.make (root))
			create workflow_file.make_open_temporary
			workflow_file.put_string ({UTF_CONVERTER}.utf_32_string_to_utf_8_string_8 (writer.output))
			workflow_file.put_string ("---%NOriginal prompt%N")
			workflow_file.close

			create store.make (workflow_file.path)
			original_workflow := store.workflow
			original_config := store.config
			assert ("generated workflow loaded", store.is_ready and store.changed and store.last_error = Void)
			assert ("UTF-8 state", attached original_config and then original_config.is_active_state (state))
			assert ("prompt separated", attached original_workflow and then original_workflow.prompt_template.same_string ("Original prompt"))

			workflow_file.open_write
			workflow_file.put_string ("---%Ntracker:%N  kind: memory%N  kind: github%N---%N")
			workflow_file.close
			store.reload
			assert ("duplicate key", attached store.last_error as duplicate and then duplicate.code.same_string ("workflow_parse_error"))
			assert ("duplicate keeps prior pair", not store.changed and store.workflow = original_workflow and store.config = original_config)

			workflow_file.open_write
			workflow_file.put_string ("---%Ntracker: {kind: memory, active_states: [Todo], terminal_states: [Done]}%N")
			workflow_file.put_string ("hooks:%N  after_run: echo after%N  - before_run: echo changed%N---%N")
			workflow_file.close
			store.reload
			assert ("mixed map and sequence", attached store.last_error as mixed and then mixed.code.same_string ("workflow_parse_error"))
			assert ("bad hook keeps prior pair", not store.changed and store.workflow = original_workflow and store.config = original_config)
			assert ("prior hook still active", attached store.config as kept and then
				attached kept.before_run_hook as before and then before.same_string ("echo original"))

			across <<"hooks: {before_run: %"echo first\0echo second%"}", "codex: {command: %"app\u0000-server%"}">> as invalid loop
				workflow_file.open_write
				workflow_file.put_string ("---%Ntracker: {kind: memory, active_states: [Todo], terminal_states: [Done]}%N")
				workflow_file.put_string (invalid.item + "%N---%N")
				workflow_file.close
				store.reload
				assert ("NUL in native command", attached store.last_error as nul and then nul.code.same_string ("invalid_config"))
				assert ("NUL keeps prior pair", not store.changed and store.workflow = original_workflow and store.config = original_config)
			end

			workflow_file.open_write
			workflow_file.put_string ("---%Ntracker: {kind: memory, active_states: [Todo], terminal_states: [Done]}%N")
			workflow_file.put_string ("workspace: {root: %"safe\u0000suffix%"}%N---%N")
			workflow_file.close
			store.reload
			assert ("reject NUL before native workspace path conversion",
				attached store.last_error as path_error and then path_error.code.same_string ("invalid_workspace_root"))
			assert ("invalid path keeps prior pair", not store.changed and store.workflow = original_workflow and store.config = original_config)

			workflow_file.open_write
			workflow_file.put_string ("---%N- memory%N---%N")
			workflow_file.close
			store.reload
			assert ("non-map root", attached store.last_error as failure and then failure.code.same_string ("workflow_front_matter_not_a_map"))
			assert ("non-map keeps prior pair", not store.changed and store.workflow = original_workflow and store.config = original_config)

			workflow_file.delete
			store.reload_if_changed
			assert ("missing during reload", attached store.last_error as missing and then missing.code.same_string ("missing_workflow_file"))
			assert ("missing keeps prior pair", not store.changed and store.workflow = original_workflow and store.config = original_config)

			workflow_file.open_write
			workflow_file.put_string ("---%Ntracker:%N  kind: memory%N  active_states: [Todo,%N    Review]%N  terminal_states: [Done]%N")
			workflow_file.put_string ("  provider: {path: %"\U0001F4C1/issues.json%", labels: {%"\U0001F4C1%": Todo}}%Nagent: {max_turns: 3}%N---%NNew prompt%N")
			workflow_file.close
			store.reload
			workflow_file.delete
			assert ("recovered", store.is_ready and store.changed and store.last_error = Void)
			assert ("workflow replaced", attached store.workflow as w and then w /= original_workflow and then w.prompt_template.same_string ("New prompt"))
			assert ("config replaced", attached store.config as c and then c /= original_config and then
				c.max_turns = 3 and then c.is_active_state ("Review") and then not c.is_active_state (state) and then c.before_run_hook = Void)
			assert ("provider path survives config copy", attached store.config as c and then
				attached c.tracker_provider.string_item ("path") as path and then path.same_string ({STRING_32} "%/128193//issues.json"))
			assert ("provider key survives config copy", attached store.config as c and then
				attached c.tracker_provider.object_item ("labels") as labels and then labels.count = 1 and then
				across labels as entry all entry.key.same_string ({STRING_32} "%/128193/") end)
		rescue
			if attached workflow_file as f then
				if not f.is_closed then f.close end
				if f.exists then f.delete end
			end
		end

	test_block_hook_line_breaks
		local
			script: STRING_32
		do
			script := "echo first%Necho second"
			assert_before_run ("|-%N    echo first%R    echo second", "%N", script, "first%Nsecond%N")
			assert_before_run ("|-%R    echo first%R    echo second", "%R", script, Void)
			assert_before_run ("|-%R%N    echo first%R%N    echo second", "%R%N", script, Void)
			assert_before_run ("|-%N    echo first%N    echo second", "%N", script, Void)
			assert_before_run ("|-%N    first%N      %N    %T%N    last", "%N", "first%N  %N%T%Nlast", Void)
			assert_before_run (">-%N    first%N    %Tsecond%N    last", "%N", "first%N%Tsecond%Nlast", Void)
		end

	test_quoted_hook_line_breaks
		do
			assert_before_run ("%"echo%N    second%"", "%N", "echo second", "second%N")
			assert_before_run ("'echo   %R%N    it''s folded'", "%R%N", "echo it's folded", Void)
			assert_before_run ("%"echo %T%R    first%R  %R    echo second%"", "%R", "echo first%Necho second", Void)
			assert_before_run ("%"echo fi\%N    rst\nnext\r\ %N    end%"", "%N", "echo first%Nnext%R  end", Void)
			assert_before_run ("%"echo \%N    first\%N%N    echo second%"", "%N", "echo first%Necho second", Void)
		end

	test_workflow_shaped_document
		local
			p: SYM_YAML_PARSER
		do
			create p.make
			p.parse ("---%Ntracker:%N  kind: linear%N  active_states:%N    - Todo%N    - In Progress%N  provider: {token: $TOKEN, enabled: true}%Nagent:%N  max_concurrent_agents: 4%Nhooks:%N  after_create: |-%N    git init%N    echo ready%N...")
			assert ("document is valid", p.is_valid)
			if attached p.root as r then
				if attached r.object_item ("tracker") as tracker then
					assert ("tracker kind", attached tracker.string_item ("kind") as kind and then kind.same_string ("linear"))
					assert ("states", attached tracker.array_item ("active_states") as states and then states.count = 2)
					if attached tracker.object_item ("provider") as provider then
						assert ("provider token", attached provider.string_item ("token") as token and then token.same_string ("$TOKEN"))
						assert ("provider boolean", attached provider.boolean_item ("enabled") as enabled and then enabled.item)
					else
						assert ("provider object", False)
					end
				else
					assert ("tracker object", False)
				end
				assert ("integer", attached r.object_item ("agent") as agent_config and then attached agent_config.number_item ("max_concurrent_agents") as maximum and then maximum.integer_64_item = 4)
				assert ("hook", attached r.object_item ("hooks") as hooks and then attached hooks.string_item ("after_create") as script and then script.same_string ("git init%Necho ready"))
			else
				assert ("root object", False)
			end
			p.parse ("clip_without_final_break: |%N  text")
			assert ("clip respects end of input", attached p.root as clipped_root and then attached clipped_root.string_item ("clip_without_final_break") as clipped and then clipped.same_string ("text"))
			p.parse ("empty_clip: >%N%Nnext: value")
			assert ("empty clip", attached p.root as empty_root and then attached empty_root.string_item ("empty_clip") as empty_value and then empty_value.same_string (""))
			p.parse ("folded_keep: >+%N  one%N%N%Nnext: value")
			assert ("fold keep", attached p.root as keep_root and then attached keep_root.string_item ("folded_keep") as folded_keep and then folded_keep.same_string ("one%N%N%N"))
			p.parse ("# empty document%N")
			assert ("empty map", attached p.root as empty and then empty.is_empty)
			p.parse ("items:%N  -%N    kind: memory%N  - # empty%N  - kind: github%Nnext: 1")
			assert ("sequence of maps and null", attached p.root as doc and then doc.has_key ("next") and then
				attached doc.array_item ("items") as items and then items.count = 3 and then
				items.i_th (1).is_object and then items.i_th (2).is_null and then items.i_th (3).is_object)
			p.parse ("states:%N- Todo%N- Active%N-next: ok%N'- literal': ok")
			assert ("indentless sequence and dash keys", attached p.root as doc and then
				attached doc.array_item ("states") as states and then states.count = 2 and then
				doc.has_key ("-next") and then doc.has_key ("- literal"))
		end

	test_scalars_and_flow_collections
		local
			p: SYM_YAML_PARSER
		do
			create p.make
			p.parse ("plain: hello # ignored%Nhash: value#part%Npunctuation: hello, [world] and {friends}%Nsingle: 'it''s fine'%Ndouble: %"line\nnext%"%Npositive: +42%Nnegative: -7%Ntruth: TRUE%Nfalsehood: false%Nnone: null%Ntilde: ~%Nempty_list: []%Nempty_map: {}%Nempty_flow_value: {value:}%Nflow: [one, {two: 2}, three,]")
			assert ("document is valid", p.is_valid)
			if attached p.root as r then
				assert ("plain comment", attached r.string_item ("plain") as plain and then plain.same_string ("hello"))
				assert ("embedded hash", attached r.string_item ("hash") as hash and then hash.same_string ("value#part"))
				assert ("block punctuation", attached r.string_item ("punctuation") as punctuation and then punctuation.same_string ("hello, [world] and {friends}"))
				assert ("single quote", attached r.string_item ("single") as single and then single.same_string ("it's fine"))
				assert ("double quote escape", attached r.string_item ("double") as double and then double.same_string ("line%Nnext"))
				assert ("positive integer", attached r.number_item ("positive") as positive and then positive.integer_64_item = 42)
				assert ("negative integer", attached r.number_item ("negative") as negative and then negative.integer_64_item = -7)
				assert ("true", attached r.boolean_item ("truth") as truth and then truth.item)
				assert ("false", attached r.boolean_item ("falsehood") as falsehood and then not falsehood.item)
				assert ("null", attached r.item ("none") as none and then none.is_null)
				assert ("tilde null", attached r.item ("tilde") as tilde and then tilde.is_null)
				assert ("empty list", attached r.array_item ("empty_list") as empty_list and then empty_list.is_empty)
				assert ("empty map", attached r.object_item ("empty_map") as empty_map and then empty_map.is_empty)
				assert ("empty flow value", attached r.object_item ("empty_flow_value") as empty_flow_value and then attached empty_flow_value.item ("value") as null_value and then null_value.is_null)
				assert ("nested flow", attached r.array_item ("flow") as flow and then flow.count = 3 and then attached {JSON_OBJECT} flow.i_th (2) as inner and then attached inner.number_item ("two") as two and then two.integer_64_item = 2)
			else
				assert ("root object", False)
			end
			p.parse ("'empty': # no value%R%Nnext: {labels: [on, off, 'true', '42', 1.5, 2026-01-02],%R%N  icon: %"\U0001F4C1%"}")
			assert ("empty value", attached p.root as doc and then attached doc.item ("empty") as v and then v.is_null)
			if attached p.root as doc and then attached doc.object_item ("next") as sibling then
				assert ("workflow strings", attached sibling.array_item ("labels") as labels and then
					labels.count = 6 and then across labels as label all label.item.is_string end)
				assert ("Unicode escape", attached sibling.string_item ("icon") as icon and then icon.same_string ({STRING_32} "%/128193/"))
			else
				assert ("missing sibling", False)
			end
		end

	test_block_scalar_styles_and_chomping
		local
			p: SYM_YAML_PARSER
		do
			create p.make
			p.parse ("literal: |%N  one%N  two%Nstripped: |-%N  one%Nkept: |+%N  one%N%N%Nfolded: >%N  one%N  two%N%N  three%Nscripts:%N  - |-%N    echo first%N    echo second")
			assert ("document is valid", p.is_valid)
			if attached p.root as r then
				assert ("literal", attached r.string_item ("literal") as literal and then literal.same_string ("one%Ntwo%N"))
				assert ("strip", attached r.string_item ("stripped") as stripped and then stripped.same_string ("one"))
				assert ("keep", attached r.string_item ("kept") as kept and then kept.same_string ("one%N%N%N"))
				assert ("fold", attached r.string_item ("folded") as folded and then folded.same_string ("one two%Nthree%N"))
				assert ("sequence block", attached r.array_item ("scripts") as scripts and then scripts.count = 1 and then attached {JSON_STRING} scripts.i_th (1) as script and then script.same_string ("echo first%Necho second"))
			else
				assert ("root object", False)
			end
		end

	test_rejects_malformed_documents
		local
			p: SYM_YAML_PARSER
		do
			create p.make
			p.parse ("a: 1%Na: 2")
			assert_invalid_with (p, "duplicate")
			p.parse ("flow: {a: 1, a: 2}")
			assert_invalid_with (p, "duplicate")
			p.parse ("- not%N- a%N- map")
			assert_invalid_with (p, "root")
			p.parse ("a:%N  b: one%N   c: two")
			assert_invalid_with (p, "indentation")
			p.parse ("a:%N%Tbad: 1")
			assert_invalid_with (p, "tabs")
			p.parse ("a: [one, two")
			assert_invalid_with (p, "unterminated")
			p.parse ("a: %"unterminated")
			assert_invalid_with (p, "unterminated")
			p.parse ("a: |x%N  value")
			assert_invalid_with (p, "indicator")
			p.parse ("a: |%N    first%N  less")
			assert_invalid_with (p, "indentation")
			p.parse ("a: {b: 1, 'b': 2}")
			assert_invalid_with (p, "duplicate")
			p.parse ("a: [one}")
			assert_invalid_with (p, "delimiter")
			p.parse ("a: {]")
			assert_invalid_with (p, "key")
			p.parse ("a: 9223372036854775808")
			assert_invalid_with (p, "64-bit")
			p.parse ("a: %"bad\q%"")
			assert_invalid_with (p, "escape")
			p.parse ("a: %"\uD800%"")
			assert_invalid_with (p, "unicode")
			p.parse ("a: 1%N...%Nb: 2")
			assert_invalid_with (p, "after")
			p.parse ("a: &shared [one, two]%Nb: *shared")
			assert_invalid_with (p, "anchors")
			p.parse ("a: 1%N&anchor b: 2")
			assert_invalid_with (p, "key")
			p.parse ("hooks: {!tag before_run: echo ignored}")
			assert_invalid_with (p, "key")
			p.parse ("hooks: {before_run # missing colon: echo ignored}")
			assert_invalid_with (p, "key")
			p.parse ("hooks: before_run: echo inline")
			assert_invalid_with (p, "block")
			p.parse ("hooks:%N  before_run: %"echo first%N  after_run: echo second%"")
			assert_invalid_with (p, "indentation")
			p.parse ("hooks: {%"before%N    run%": echo second}")
			assert_invalid_with (p, "key")
			p.parse ("hooks: {before_run: %"echo hi%"#missing space%N}")
			assert_invalid_with (p, "whitespace")
			p.parse ("a: 1")
			assert ("recovered", p.is_valid and p.error_message.is_empty and not p.has_non_mapping_root)
		end

feature {NONE} -- Assertions

	assert_before_run (a_scalar, a_break: STRING_8; a_script: STRING_32; a_output: detachable STRING_8)
			-- Check the exact script at the shell boundary. Optionally execute it as well.
		local
			f: RAW_FILE
			store: SYM_WORKFLOW_STORE
			runner: SYM_SHELL_RUNNER
			output: STRING_8
		do
			create f.make_open_temporary
			f.put_string ("---" + a_break + "tracker: {kind: memory, active_states: [Todo], terminal_states: [Done]}" + a_break)
			f.put_string ("hooks:" + a_break + "  before_run: " + a_scalar + a_break + "---" + a_break + "First%R%NSecond")
			f.close
			create store.make (f.path)
			f.delete
			assert ("prompt line endings preserved", attached store.workflow as w and then w.prompt_template.same_string ("First%R%NSecond"))
			if attached store.config as config and then attached config.before_run_hook as hook then
				assert ("exact before_run script", hook.same_string (a_script))
				if attached a_output then
					create runner.make
					runner.run_hook (hook, f.path.parent, 10_000)
					assert ("hook succeeded", runner.last_result.is_success)
					output := runner.last_result.output.twin
					output.replace_substring_all ("%R%N", "%N")
					assert ("exact hook output", output.same_string (a_output))
				end
			else
				assert ("workflow has a before_run hook", False)
			end
		rescue
			if attached f then
				if not f.is_closed then f.close end
				if f.exists then f.delete end
			end
		end

	assert_invalid_with (a_parser: SYM_YAML_PARSER; a_fragment: READABLE_STRING_GENERAL)
		do
			assert ("invalid document", not a_parser.is_valid)
			assert ("root cleared", a_parser.root = Void)
			assert ("useful error", a_parser.error_message.has_substring (a_fragment.as_string_32))
		end

end
