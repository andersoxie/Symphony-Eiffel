note
	testing: "execution/serial/symphony"

class
	TEST_SYM_CORE

inherit
	EQA_TEST_SET

feature -- Hash/path tests

	test_sha_256
		local
			h: SYM_HASH
		do
			create h
			assert ("sha256 abc", h.sha_256_hex ("abc").same_string ("ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"))
		end

	test_workspace_key_collision_resistance
		local
			p: SYM_PATH_SAFETY
			first, second, dot_key: STRING_32
		do
			create p
			assert ("safe unchanged", p.workspace_key ("EIFFEL-42").same_string ("EIFFEL-42"))
			first := p.workspace_key ("TEAM/A")
			second := p.workspace_key ("TEAM?A")
			assert ("sanitized", first.starts_with ("TEAM_A-") and second.starts_with ("TEAM_A-"))
			assert ("distinct", not first.same_string (second))
			assert ("safe", p.is_safe_key (first) and p.is_safe_key (second))
			dot_key := p.workspace_key ("..")
			assert ("parent component disambiguated", not dot_key.same_string ("..") and p.is_safe_key (dot_key))
			if {PLATFORM}.is_windows then
				assert ("trailing dot disambiguated", not p.workspace_key ("EIFFEL-42.").same_string ("EIFFEL-42."))
				assert ("device name disambiguated", not p.workspace_key ("CON.txt").same_string ("CON.txt"))
			end
		end

	test_jsonl_complete_line_limit
		local
			inbox: SYM_JSONL_INBOX
			oversized: STRING_8
		do
			create inbox.make
			create oversized.make_filled ('x', 10_485_761)
			oversized.append_character ('%N')
			inbox.append_stdout (oversized)
			assert ("complete oversized line rejected", inbox.has_overflowed)
			assert ("oversized line not queued", inbox.next_line = Void)
		end

feature -- Observability tests

	test_rescued_exception_logging
		local
			logger: SYM_LOGGER
			log_file: PLAIN_TEXT_FILE
			detailed, untagged: DEVELOPER_EXCEPTION
			description: STRING_32
			lines: LIST [STRING_8]
		do
			create log_file.make_open_temporary
			log_file.close
			create logger.make (log_file.path)
			create detailed
			description := "First line%Nsecond line %"C:\work%" %/27/"
			description.append_code (0x1F4C1)
			detailed.set_description (description)
			log_rescued_exception (detailed, agent logger.error_last_exception ("test_failure"))
			create untagged
			log_rescued_exception (untagged, agent logger.error_last_exception ("test_failure"))
			log_rescued_exception (detailed, agent logger.error_last_exception_type ("test_failure"))

			log_file.open_read
			log_file.read_stream (log_file.count)
			lines := log_file.last_string.split ('%N')
			log_file.close
			create logger.make (log_file.path.extended ("child.log"))
			log_rescued_exception (untagged, agent logger.error_last_exception ("test_failure"))
			log_file.delete
			assert ("caller recovered after file sink failed", logger.file_sink_failed)
			assert ("one JSON line per exception", lines.count = 4 and then lines.last.is_empty)
			assert ("control character escaped", not lines [1].has ('%/27/'))
			assert ("original description preserved", is_rescue_event (lines [1], "test_failure", description))
			assert ("missing description falls back to tag", is_rescue_event (lines [2], "test_failure", untagged.tag))
			assert ("type only", is_rescue_event (lines [3], "test_failure", detailed.generator))
			assert ("description excluded from entire type-only event", not lines [3].has_substring ("First line"))
		end

	test_log_json_escaped_unicode
		local
			logger: SYM_LOGGER
			log_file: PLAIN_TEXT_FILE
			wire_value: JSON_STRING
			message, expected: STRING_32
			line: STRING_8
		do
			create wire_value.make_from_escaped_json_string ("\uD83D\uDCC1|\uDC00|\uD800|")
			message := wire_value.unescaped_string_32
			message.append_code (0x1F4C1)
			message.append_code (0xD800)
			message.append ({STRING_32} "|\u0085\u2028\u2029|%/133/%/8232/%/8233/")
			expected := {STRING_32} "%/128193/|%/65533/|%/65533/|%/128193/%/65533/"

			create log_file.make_open_temporary
			log_file.close
			create logger.make (log_file.path)
			logger.error ("test_unicode", message, Void)
			log_file.open_read
			log_file.read_line
			line := log_file.last_string.twin
			log_file.close
			log_file.delete

			assert ("message contains scalar UTF-8 bytes", line.has_substring (
				{UTF_CONVERTER}.utf_32_string_to_utf_8_string_8 (expected)))
			assert ("literal escapes and Unicode line boundaries stay distinct",
				line.has_substring ("|\\u0085\\u2028\\u2029|\u0085\u2028\u2029"))
			expected.append ({STRING_32} "|\u0085\u2028\u2029|%/133/%/8232/%/8233/")
			assert ("JSON message decodes to scalar values", is_rescue_event (line, "test_unicode", expected))
		end

	test_runner_logs_hook_callback_exception
		local
			log_file: PLAIN_TEXT_FILE
			workspaces, issue_dir: DIRECTORY
			root, workspace, hooks: JSON_OBJECT
			workflow: SYM_WORKFLOW
			issue: SYM_ISSUE
			runner: SYM_AGENT_RUNNER
			lines: LIST [STRING_8]
		do
			create log_file.make_open_temporary
			log_file.close
			create workspaces.make_with_path (log_file.path.absolute_path.appended_with_extension ("workspaces"))
			workspaces.create_dir
			root := base_memory_config
			create workspace.make_empty
			workspace.put_string (workspaces.path.name, "root")
			root.put (workspace, "workspace")
			create hooks.make_empty
			hooks.put_string ("exit 1", "before_run")
			root.put (hooks, "hooks")
			create workflow.make (root, "prompt", workspaces.path.extended ("WORKFLOW.md"), "runner-rescue")
			create issue.make ("opaque", "TEST-1", "Hook callback", "Todo")
			create runner.make_with_logger (create {SYM_LOGGER}.make (log_file.path))
			runner.set_event_handler (agent raise_at_hook_start)
			runner.run (issue, Void, workflow, create {SYM_CONFIG}.make (workflow),
				create {SYM_TRACKER_GATEWAY}.make (create {SYM_MEMORY_TRACKER}.make))

			log_file.open_read
			log_file.read_stream (log_file.count)
			lines := log_file.last_string.split ('%N')
			log_file.close
			log_file.delete
			create issue_dir.make_with_path (workspaces.path.extended (issue.identifier))
			if issue_dir.exists then issue_dir.delete end
			workspaces.delete

			assert ("runner returned to idle before launch", not runner.is_running and runner.client = Void)
			assert ("retryable runner failure", attached runner.outcome as outcome and then outcome.should_retry and then
				attached outcome.error as failure and then failure.code.same_string ("agent_runner_error"))
			assert ("one runner error", lines.count = 2 and then lines.last.is_empty and then
				is_rescue_event (lines.first, "runner_run_failed", "DEVELOPER_EXCEPTION"))
			assert ("callback details excluded", not lines.first.has_substring (hook_failure_detail))
		end


	test_runner_logs_workspace_marker_failure
			-- A lower-level workspace error must reach the runner's file sink.
		local
			log_file: PLAIN_TEXT_FILE
			workspaces, issue_dir: DIRECTORY
			root, workspace, hooks: JSON_OBJECT
			workflow: SYM_WORKFLOW
			issue: SYM_ISSUE
			runner: SYM_AGENT_RUNNER
			entries: LIST [STRING_8]
			workspace_removed: BOOLEAN
		do
			create log_file.make_open_temporary
			log_file.close
			create workspaces.make_with_path (log_file.path.absolute_path.appended_with_extension ("workspaces"))
			workspaces.create_dir
			create issue.make ("opaque", "MARKER-1", "Workspace marker", "Todo")
			create issue_dir.make_with_path (workspaces.path.extended (issue.identifier))
			root := base_memory_config
			create workspace.make_empty
			workspace.put_string (workspaces.path.name, "root")
			root.put (workspace, "workspace")
			create hooks.make_empty
			hooks.put_string ("exit 0", "after_create")
			hooks.put_string ("exit 1", "before_run")
			root.put (hooks, "hooks")
			create workflow.make (root, "prompt", workspaces.path.extended ("WORKFLOW.md"), "marker-rescue")
			create runner.make_with_logger (create {SYM_LOGGER}.make (log_file.path))
			runner.set_event_handler (agent replace_marker_at_hook_start (?, issue_dir.path))
			runner.run (issue, Void, workflow, create {SYM_CONFIG}.make (workflow),
				create {SYM_TRACKER_GATEWAY}.make (create {SYM_MEMORY_TRACKER}.make))

			log_file.open_read
			log_file.read_stream (log_file.count)
			entries := log_file.last_string.split ('%N')
			log_file.close
			log_file.delete
			workspace_removed := not issue_dir.exists
			if issue_dir.exists then issue_dir.delete end
			workspaces.delete

			assert ("partial workspace removed", workspace_removed)
			assert ("initialization failed before launch", runner.client = Void and then
				attached runner.outcome as outcome and then attached outcome.error as failure and then
				failure.code.same_string ("workspace_error"))
			assert ("marker diagnostic in configured file", entries.count = 2 and then entries.last.is_empty and then
				attached json.parsed_object (entries.first) as entry and then
				attached json.string (entry, "event") as event and then event.same_string ("workspace_clear_incomplete_failed"))
		end

feature -- Configuration tests

	test_config_defaults
		local
			root, tracker: JSON_OBJECT
			active, terminal: JSON_ARRAY
			workflow: SYM_WORKFLOW
			config: SYM_CONFIG
			path: PATH
		do
			create root.make_empty
			create tracker.make_empty
			tracker.put_string ("memory", "kind")
			create active.make_empty
			active.extend (create {JSON_STRING}.make_from_string ("Todo"))
			tracker.put (active, "active_states")
			create terminal.make_empty
			terminal.extend (create {JSON_STRING}.make_from_string ("Done"))
			tracker.put (terminal, "terminal_states")
			root.put (tracker, "tracker")
			create path.make_from_string ("WORKFLOW.md")
			create workflow.make (root, "{{ issue.title }}", path.absolute_path, "test")
			create config.make (workflow)
			assert ("valid", config.is_valid)
			assert ("poll default", config.poll_interval_ms = 30_000)
			assert ("hooks default", config.hook_timeout_ms = 60_000)
			assert ("turns default", config.max_turns = 20)
			assert ("active normalization", config.is_active_state (" todo "))
			assert ("terminal normalization", config.is_terminal_state ("DONE"))
		end

	test_blank_workspace_root_is_rejected
		local
			root, workspace: JSON_OBJECT
			workflow: SYM_WORKFLOW
			config: SYM_CONFIG
			path: PATH
		do
			root := base_memory_config
			create workspace.make_empty
			workspace.put_string ("", "root")
			root.put (workspace, "workspace")
			create path.make_from_string ("WORKFLOW.md")
			create workflow.make (root, "prompt", path.absolute_path, "blank-root")
			create config.make (workflow)
			assert ("blank root invalid", not config.is_valid)
			assert ("typed root error", attached config.error as e and then e.code.same_string ("invalid_workspace_root"))
		end

feature -- Model/adapter tests

	test_issue_codec_and_memory_tracker
		local
			o: JSON_OBJECT
			labels: JSON_ARRAY
			codec: SYM_ISSUE_CODEC
			tracker: SYM_MEMORY_TRACKER
			states, ids: ARRAYED_LIST [STRING_32]
		do
			create o.make_empty
			o.put_string ("opaque-1", "id")
			o.put_string ("EIF-1", "identifier")
			o.put_string ("Compile feature", "title")
			o.put_string ("Todo", "state")
			o.put_boolean (True, "dispatchable")
			create labels.make_empty
			labels.extend (create {JSON_STRING}.make_from_string (" Compiler "))
			o.put (labels, "labels")
			create codec.make
			codec.decode (o)
			assert ("decoded", attached codec.issue)
			if attached codec.issue as issue then
				assert ("label normalized", issue.labels.count = 1 and then issue.labels.first.same_string ("compiler"))
				create tracker.make
				tracker.put (issue)
				create states.make (1)
				states.extend (" todo ")
				tracker.fetch_issues_by_states (states)
				assert ("state fetch", tracker.last_issues.count = 1)
				create ids.make (0)
				tracker.fetch_issues_by_ids (ids)
				assert ("empty ids short circuit", tracker.last_issues.is_empty)
			end
		end

	test_secret_native_ref_normalizes_to_null
		local
			o, native: JSON_OBJECT
			codec: SYM_ISSUE_CODEC
		do
			create o.make_empty
			o.put_string ("opaque-secret", "id")
			o.put_string ("EIF-SECRET", "identifier")
			o.put_string ("Do not expose secrets", "title")
			o.put_string ("Todo", "state")
			o.put_boolean (True, "dispatchable")
			create native.make_empty
			native.put_string ("must-not-enter-prompt", "proxy_authorization")
			native.put_string ("must-not-enter-prompt", "set_cookie")
			o.put (native, "native_ref")
			create codec.make
			codec.decode (o)
			assert ("decoded", attached codec.issue)
			assert ("secret native ref removed", attached codec.issue as issue and then issue.native_ref = Void)
		end

	test_json_tracker_rejects_duplicate_identity
		local
			root, tracker_object, provider: JSON_OBJECT
			workflow: SYM_WORKFLOW
			config: SYM_CONFIG
			tracker: SYM_JSON_FILE_TRACKER
			path: PATH
			states: ARRAYED_LIST [STRING_32]
		do
			create root.make_empty
			create tracker_object.make_empty
			tracker_object.put_string ("json_file", "kind")
			create provider.make_empty
			provider.put_string ("tests/fixtures/duplicate_issues.json", "path")
			tracker_object.put (provider, "provider")
			tracker_object.put (json.string_array (<<"Todo">>), "active_states")
			tracker_object.put (json.string_array (<<"Done">>), "terminal_states")
			root.put (tracker_object, "tracker")
			create path.make_from_string ("WORKFLOW.md")
			create workflow.make (root, "prompt", path.absolute_path, "duplicate-tracker")
			create config.make (workflow)
			assert ("config valid", config.is_valid)
			create tracker.make
			tracker.validate_config (config)
			assert ("tracker config valid", tracker.last_error = Void)
			create states.make (1)
			states.extend ("Todo")
			tracker.fetch_issues_by_states (states)
			assert ("duplicate rejected", attached tracker.last_error as e and then e.code.same_string ("tracker_response"))
			assert ("atomic empty result", tracker.last_issues.is_empty)
		end

	test_rfc3339_offsets
		local
			p: SYM_RFC3339
			expected: DATE_TIME
			padded, long_fraction, midpoint: STRING_8
		do
			create p
			create expected.make_fine (2024, 2, 29, 23, 45, 10.25)
			padded := " 2024-02-29T23:45:10.250z "
			assert ("fractional UTC", p.parsed (padded) ~ expected)
			assert ("input preserved", padded.same_string (" 2024-02-29T23:45:10.250z "))
			assert ("positive offset crosses midnight", p.parsed ("2024-03-01T00:15:10.25+00:30") ~ expected)
			assert ("negative offset", p.parsed ("2024-02-29T22:45:10.25-01:00") ~ expected)
			assert ("invalid timestamp", p.parsed ("not-a-time") = Void)
			assert ("invalid leap day", p.parsed ("2023-02-29T12:30:10Z") = Void)
			assert ("invalid hour", p.parsed ("2024-02-29T24:30:10Z") = Void)
			assert ("space in place of T", p.parsed ("2024-02-29 12:30:10Z") = Void)
			assert ("slash in place of hyphen", p.parsed ("2024/02/29T12:30:10Z") = Void)
			assert ("unpadded hour", p.parsed ("2024-02-29T2:30:10+00:00") = Void)
			assert ("non-ASCII byte rejected", p.parsed ("2026-08-15T12:30:10Z%/233/") = Void)
			assert ("non-ASCII padding rejected", p.parsed ({STRING_32} "%/8195/2024-02-29T12:30:10Z") = Void)
			assert ("full-width zero in seconds", p.parsed ({STRING_32} "2024-02-29T12:30:1%/65296/Z") = Void)
			assert ("Vai zero in seconds", p.parsed ({STRING_32} "2024-02-29T12:30:1%/42528/.20+00:30") = Void)
			assert ("non-ASCII digit in fraction", p.parsed ({STRING_32} "2024-02-29T12:30:10.2%/65296/Z") = Void)
			assert ("non-ASCII digit in offset", p.parsed ({STRING_32} "2024-02-29T12:30:10+00:3%/65296/") = Void)
			assert ("valid wide string after invalid digits", p.parsed ({STRING_32} "2024-03-01T01:45:10.250+02:00") ~ expected)
			assert ("empty fraction", p.parsed ("2024-02-29T12:30:10.Z") = Void)
			assert ("literal second 60 remains invalid", p.parsed ("2024-02-29T12:30:60.0Z") = Void)
			create long_fraction.make_filled ('9', 314)
			assert ("last instant of UTC year stays in range",
				attached p.parsed ("9999-12-31T23:59:59." + long_fraction + "Z") as last_in_year and then
				last_in_year.year = 9999 and then last_in_year.fine_second = 60.0 - 2.0 ^ (-47))
			long_fraction.fill_with ('0')
			assert ("long fractional UTC", p.parsed ("2024-02-29T23:45:10.25" + long_fraction + "Z") ~ expected)
				-- The closest representable second below 60.
			create expected.make_fine (2026, 8, 15, 12, 30, 60.0 - 2.0 ^ (-47))
			assert ("trailing zero preserves fractional seconds near the next minute",
				attached p.parsed ("2026-08-15T12:30:59.99999999999999635Z") as older and then
				attached p.parsed ("2026-08-15T12:30:59.999999999999996350Z") as padded_older and then
				older ~ expected and then padded_older ~ expected and then
				older.fine_second = expected.fine_second and then padded_older.fine_second = expected.fine_second)
			assert ("rounded below the next minute", p.parsed ("2026-08-15T12:30:59.9999999999999964Z") ~ expected)
			assert ("rounding to 60 stays below the next minute",
				attached p.parsed ("2026-08-15T12:30:59.99999999999999645Z") as rounded and then
				rounded ~ expected and then rounded.fine_second = expected.fine_second)
			assert ("rounding before an offset crosses midnight",
				attached p.parsed ("2026-08-16T00:30:59.999999999999996450+12:00") as shifted and then
				shifted ~ expected and then shifted.fine_second = expected.fine_second)
			create long_fraction.make_filled ('0', 2000)
			assert ("long zero padding preserves the UTC instant across an offset",
				p.parsed ("2026-08-15T14:30:59.99999999999999635" + long_fraction + "+02:00") ~ expected)
				-- Halfway between 1 and the next DOUBLE. A distant nonzero digit breaks the tie.
			midpoint := "2026-08-15T12:30:01.00000000000000011102230246251565404236316680908203125" + long_fraction
			assert ("exact tie rounds to even", attached p.parsed (midpoint + "Z") as tie and then tie.fine_second = 1.0)
			assert ("nonzero tail breaks tie", attached p.parsed (midpoint + "1Z") as above and then
				above.fine_second = 1.0 + 2.0 ^ (-52))
			assert ("trailing characters", p.parsed ("2024-02-29T12:30:10Zx") = Void)
			assert ("invalid offset minute", p.parsed ("2024-02-29T12:30:10+00:60") = Void)
			assert ("missing zone", p.parsed ("2024-02-29T12:30:10.25") = Void)
			assert ("unrepresentable UTC year", p.parsed ("0000-01-01T00:00:00+00:01") = Void)
			assert ("UTC year exceeds four digits", p.parsed ("9999-12-31T23:59:00-00:01") = Void)
			create expected.make (2024, 2, 29, 12, 30, 10)
			assert ("whole seconds UTC", p.parsed ("2024-02-29T12:30:10Z") ~ expected)
			create expected.make (0, 1, 1, 0, 0, 0)
			assert ("earliest UTC date", p.parsed ("0000-01-01T01:00:00+01:00") ~ expected)
		end

feature -- Scheduling policy tests

	test_label_routing_uses_value_comparison
		local
			issue: SYM_ISSUE
			labels, required: ARRAYED_LIST [STRING_32]
			strings: SYM_STRINGS
		do
			create issue.make ("opaque", "EIFFEL-1", "Route labels", "Todo")
			create strings
			assert ("normalized copy", strings.normalized (issue.identifier).same_string ("eiffel-1"))
			assert ("identifier spelling preserved", issue.identifier.same_string ("EIFFEL-1"))
			assert ("state comparison copy", issue.normalized_state.same_string ("todo") and then issue.state.same_string ("Todo"))
			create labels.make (1)
			labels.extend (" Symphony ")
			issue.set_labels (labels)
			create required.make (1)
			required.extend ("symphony")
			assert ("equal label values route", strings.has_all_labels (issue.labels, required))
			required.extend ("backend")
			assert ("missing label blocks", not strings.has_all_labels (issue.labels, required))
		end

	test_retry_backoff_and_dispatch_order
		local
			policy: SYM_DISPATCH_POLICY
			first, second, invalid: SYM_ISSUE
			older, middle, newer: SYM_ISSUE
			parser: SYM_RFC3339
			priority: INTEGER_64_REF
			issues, ordered: ARRAYED_LIST [SYM_ISSUE]
		do
			create policy
			assert ("attempt one", policy.failure_delay_ms (1, 300_000) = 10_000)
			assert ("attempt two", policy.failure_delay_ms (2, 300_000) = 20_000)
			assert ("cap", policy.failure_delay_ms (6, 300_000) = 300_000)
			assert ("small cap", policy.failure_delay_ms (1, 5_000) = 5_000)
			create first.make ("1", "EIFFEL-1", "First", "Todo")
			create priority
			priority.set_item (1)
			first.set_priority (priority)
			create second.make ("2", "EIFFEL-2", "Second", "Todo")
			priority.set_item (2)
			second.set_priority (priority)
			create invalid.make ("3", "EIFFEL-0", "Default bucket", "Todo")
			priority.set_item (0)
			invalid.set_priority (priority)
			create issues.make (3)
			issues.extend (invalid)
			issues.extend (second)
			issues.extend (first)
			ordered := policy.sorted_for_dispatch (issues)
			assert ("priority order", ordered.count = 3 and then ordered [1] = first and then ordered [2] = second and then ordered [3] = invalid)

				-- Adjacent timestamps are closer than TIME's comparison tolerance.
				-- The identifiers would put these issues in the opposite order.
			create parser
			create older.make ("4", "Z-OLDER", "Oldest", "Todo")
			create middle.make ("5", "M-MIDDLE", "Middle", "Todo")
			create newer.make ("6", "A-NEWER", "Newest", "Todo")
			older.set_created_at (parser.parsed ("2026-08-15T12:30:01Z"))
			middle.set_created_at (parser.parsed ("2026-08-15T12:30:01.00000000007Z"))
			newer.set_created_at (parser.parsed ("2026-08-15T12:30:01.00000000014Z"))
			ordered := policy.sorted_for_dispatch (<<newer, middle, older>>)
			assert ("fractional dispatch order", ordered [1] = older and ordered [2] = middle and ordered [3] = newer)
			assert ("transitive across close instants", policy.comes_before (older, middle) and
				policy.comes_before (middle, newer) and policy.comes_before (older, newer))

			older.set_created_at (parser.parsed ("2026-08-15T12:30:59.99999999999999635Z"))
			newer.set_created_at (parser.parsed ("2026-08-15T14:30:59.999999999999996350+02:00"))
			assert ("identical instants use identifier", attached older.created_at and attached newer.created_at and
				policy.comes_before (newer, older) and not policy.comes_before (older, newer))

			older.set_created_at (parser.parsed ("2026-08-15T12:30:59.99999999999999645Z"))
			newer.set_created_at (parser.parsed ("2026-08-15T12:31:00Z"))
			assert ("a rounded fraction still dispatches before the next minute",
				policy.sorted_for_dispatch (<<newer, older>>).first = older and
				policy.sorted_for_dispatch (<<older, newer>>).first = older)
		end

	test_clock_rfc3339_shape
		local
			clock: SYM_CLOCK
			stamp: STRING_8
			before, after: INTEGER_64
		do
			create clock
			stamp := clock.iso_8601_now
			assert ("timestamp shape", stamp.count = 24 and then stamp [5] = '-' and then stamp [11] = 'T' and then stamp [24] = 'Z')
			before := clock.monotonic_milliseconds
			execution_environment.sleep (1_000_000)
			after := clock.monotonic_milliseconds
			assert ("monotonic nondecreasing", after >= before)
		end

feature {NONE} -- Fixtures

	log_rescued_exception (a_exception: EXCEPTION; a_log_error: PROCEDURE)
		local
			retried: BOOLEAN
		do
			if not retried then a_exception.raise end
		rescue
			retried := True
			a_log_error.call ([])
			retry
		end

	replace_marker_at_hook_start (a_event: SYM_AGENT_EVENT; a_directory: PATH)
			-- A nonempty directory cannot be unlinked as a marker on either host.
		local
			marker, child: PLAIN_TEXT_FILE
			directory: DIRECTORY
		do
			if attached a_event.message as message and then message.same_string ("hook=after_create status=started") then
				create marker.make_with_path (a_directory.extended (".symphony-incomplete"))
				marker.delete
				create directory.make_with_path (marker.path)
				directory.create_dir
				create child.make_with_path (directory.path.extended ("child"))
				child.open_write
				child.close
			end
		end

	raise_at_hook_start (a_event: SYM_AGENT_EVENT)
		local
			failure: DEVELOPER_EXCEPTION
		do
			assert ("before_run starts", attached a_event.message as message and then message.same_string ("hook=before_run status=started"))
			create failure
			failure.set_description (hook_failure_detail)
			failure.raise
		end

	hook_failure_detail: STRING_8 = "private callback detail"

	is_rescue_event (a_line: STRING_8; a_event, a_message: READABLE_STRING_GENERAL): BOOLEAN
		do
			Result := attached json.parsed_object (a_line) as record and then
				attached json.string (record, "level") as level and then level.same_string ("error") and then
				attached json.string (record, "event") as event and then event.same_string_general (a_event) and then
				attached json.string (record, "message") as message and then message.same_string_general (a_message)
		end

	base_memory_config: JSON_OBJECT
		local
			tracker: JSON_OBJECT
		do
			create Result.make_empty
			create tracker.make_empty
			tracker.put_string ("memory", "kind")
			tracker.put (json.string_array (<<"Todo">>), "active_states")
			tracker.put (json.string_array (<<"Done">>), "terminal_states")
			Result.put (tracker, "tracker")
		end

	json: SYM_JSON
		once
			create Result
		end

	execution_environment: EXECUTION_ENVIRONMENT
		once
			create Result
		end

end
