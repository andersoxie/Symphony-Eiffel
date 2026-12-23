note
	description: "GitHub snapshot, process-boundary, configuration, and refresh lifecycle tests."
	testing: "execution/serial/symphony"

class
	TEST_SYM_GITHUB_TRACKER

inherit
	EQA_TEST_SET

feature -- Configuration lifecycle

	test_configuration_invalidates_previous_source
		local
			runner: SYM_FAKE_SHELL_RUNNER
			tracker: SYM_GITHUB_TRACKER
			p: JSON_OBJECT
		do
			create runner.make
			create tracker.make_with_runner (runner)
			tracker.fetch_issues_by_states (strings (<<"open">>))
			assert ("unconfigured read fails without launching", tracker.last_error /= Void and runner.call_count = 0)
			tracker.validate_config (config (provider ("Old/Repo"), "open", "closed"))
			assert ("valid config", tracker.last_error = Void)
			runner.enqueue_success (snapshot (<<page (<<record (101, 1, "open")>>)>>))
			tracker.fetch_issues_by_states (strings (<<"open">>))
			assert ("old source read", tracker.last_issues.count = 1)
			tracker.validate_config (config (provider ("not-a-repository"), "open", "closed"))
			assert ("invalid revalidation clears result", tracker.last_error /= Void and tracker.last_issues.is_empty)
			tracker.fetch_issues_by_states (strings (<<"open">>))
			assert ("invalid source cannot fall back", tracker.last_error /= Void and tracker.last_issues.is_empty and runner.call_count = 1)
			tracker.fetch_issues_by_ids (strings (<<"github:github.com:101">>))
			assert ("invalid source also blocks id refresh", tracker.last_error /= Void and runner.call_count = 1)
			p := provider ("New/Repo")
			p.put_string ("GitHub.Example.Com", "hostname")
			tracker.validate_config (config (p, "open", "closed"))
			runner.enqueue_success (snapshot (<<page (<<record (202, 2, "open")>>)>>))
			tracker.fetch_issues_by_states (strings (<<"open">>))
			assert ("revalidated source recovers", tracker.last_error = Void and tracker.last_issues.count = 1 and runner.call_count = 2)
			assert ("new source identity", tracker.last_issues.first.identifier.same_string ("github.example.com/new/repo#2"))
		end

	test_configuration_boundaries
		local
			runner: SYM_FAKE_SHELL_RUNNER
			tracker: SYM_GITHUB_TRACKER
			p: JSON_OBJECT
		do
			create runner.make
			create tracker.make_with_runner (runner)
			across <<"", "owner", "owner/repo/extra", "/repo", "owner/", "owner/repo?x=1", "owner/repo#1", "../repo">> as invalid_repo loop
				tracker.validate_config (config (provider (invalid_repo.item), "open", "closed"))
				assert ("unsafe repository rejected", tracker.last_error /= Void)
			end
			across <<"", "https://github.com", "github.com/path", "github.com?x=1", "-github.com">> as invalid_host loop
				p := provider ("Owner/Repo")
				p.put_string (invalid_host.item, "hostname")
				tracker.validate_config (config (p, "open", "closed"))
				assert ("unsafe hostname rejected", tracker.last_error /= Void)
			end
			across <<{INTEGER_64} 0, {INTEGER_64} -1, {INTEGER_64} 2_147_483_648>> as invalid_timeout loop
				p := provider ("Owner/Repo")
				p.put_integer (invalid_timeout.item, "request_timeout_ms")
				tracker.validate_config (config (p, "open", "closed"))
				assert ("timeout outside process range rejected", tracker.last_error /= Void)
			end
			p := provider ("Owner/Repo")
			p.put_string ("30000", "request_timeout_ms")
			tracker.validate_config (config (p, "open", "closed"))
			assert ("string timeout rejected", tracker.last_error /= Void)
			p.replace (create {JSON_NUMBER}.make_real (0.5), "request_timeout_ms")
			tracker.validate_config (config (p, "open", "closed"))
			assert ("fractional timeout rejected", tracker.last_error /= Void)
			p := provider ("Owner/Repo")
			p.put_string ("true", "comment_on_completion")
			tracker.validate_config (config (p, "open", "closed"))
			assert ("comment opt-in must be boolean", tracker.last_error /= Void)
			tracker.validate_config (config (provider ("Owner/Repo"), "Todo", "closed"))
			assert ("unsupported active state rejected", tracker.last_error /= Void)
			tracker.validate_config (config (provider ("Owner/Repo"), "open", "Done"))
			assert ("unsupported terminal state rejected", tracker.last_error /= Void)
			tracker.fetch_issues_by_states (strings (<<"open">>))
			assert ("all invalid configs avoid process launch", tracker.last_error /= Void and runner.call_count = 0)
			p := provider ("Owner/Repo")
			p.put_integer (2_147_483_647, "request_timeout_ms")
			tracker.validate_config (config (p, " OPEN ", "CLOSED"))
			assert ("process max and normalized states accepted", tracker.last_error = Void)
		end

feature -- Completion comments

	test_publisher_reservations
			-- Hold the consumer until all admission and reload checks are complete.
		local
			publisher: SYM_COMPLETION_PUBLISHER
			first, second: SYM_ISSUE
			c: SYM_CONFIG
		do
			create publisher.make ({SYM_LOGGER}.default_logger)
			c := config (provider ("owner/repo"), "open", "closed")
			create first.make ("1", "owner/repo#1", "First", "open")
			create second.make ("2", "owner/repo#2", "Second", "open")
			publisher.enqueue (c, c, first, "first")
			publisher.enqueue (c, c, first, "duplicate")
			assert ("same issue waits for delivery", not publisher.can_dispatch ("1", 0, 1))
			assert ("duplicate did not consume a slot", publisher.can_dispatch ("2", 0, 1))
			publisher.enqueue (c, c, second, "second")
			assert ("capacity includes running jobs", not publisher.can_dispatch ("3", 2, 2))
			assert ("limit reduction defers new work", not publisher.can_dispatch ("3", 0, 1))
			publisher.invalidate
			assert ("revocation releases both reservations", publisher.can_dispatch ("1", 0, 1) and then
				publisher.can_dispatch ("2", 0, 1) and then publisher.can_dispatch ("3", 0, 1))
			publisher.launch
			assert ("publisher launched", publisher.is_last_launch_successful)
			publisher.finish
			assert ("idle publisher joined and closed", publisher.terminated and then not publisher.can_dispatch ("1", 0, 1))
		end

	test_comment_requires_opt_in_across_reloads
		local
			runner: SYM_FAKE_SHELL_RUNNER
			tracker, replacement: SYM_GITHUB_TRACKER
			gateway: SYM_TRACKER_GATEWAY
			p: JSON_OBJECT
			original, enabled: SYM_CONFIG
			issue: SYM_ISSUE
		do
			create runner.make
			create tracker.make_with_runner (runner)
			p := provider ("Owner/Repo")
			original := config (p, "open", "closed")
			tracker.validate_config (original)
			create gateway.make (tracker)
			runner.enqueue_success (snapshot (<<page (<<record (101, 42, "open")>>)>>))
			issue := gateway.fetch_issues_by_states (strings (<<"open">>)).issues.first
			assert ("default skips the completion check", not gateway.can_report_completion (original))
			tracker.report_completion (original, issue, "default", agent workflow_unchanged, agent workflow_unchanged)
			p.put_boolean (True, "comment_on_completion")
			enabled := config (p, "open", "closed")
			create replacement.make_with_runner (runner)
			replacement.validate_config (enabled)
			gateway.replace_adapter (replacement)
			assert ("require opt-in at dispatch and completion", not gateway.can_report_completion (original) and
				gateway.can_report_completion (enabled))
			replacement.report_completion (original, issue, "dispatched before opt-in", agent workflow_unchanged, agent workflow_unchanged)
			replacement.report_completion (enabled, issue, " %N ", agent workflow_unchanged, agent workflow_unchanged)
			p.replace_with_string ("Other/Repo", "repository")
			replacement.validate_config (config (p, "open", "closed"))
			replacement.report_completion (enabled, issue, "different repository", agent workflow_unchanged, agent workflow_unchanged)
			p.replace_with_string ("Owner/Repo", "repository")
			p.replace_with_boolean (False, "comment_on_completion")
			replacement.validate_config (config (p, "open", "closed"))
			assert ("opt-out revokes completion", not gateway.can_report_completion (enabled))
			replacement.report_completion (enabled, issue, "finished after opt-out", agent workflow_unchanged, agent workflow_unchanged)
			assert ("only the original read ran", runner.call_count = 1)
		end

	test_strict_utf_8_responses
			-- Invalid leaders, overlong encodings, encoded surrogates, out-of-range
			-- values and truncated sequences must never be treated as valid JSON.
		local
			padded: STRING_8
		do
			padded := "%T{%"id%":1}%R%N"
			assert ("padded detail accepted without mutating output", json.parsed_tracker_value (padded) /= Void and then
				padded.same_string ("%T{%"id%":1}%R%N"))
			padded := " {%"id%":} "
			assert ("malformed message rejected without mutating output", json.parsed_object (padded) = Void and then
				padded.same_string (" {%"id%":} "))
			across <<"%/128/", "%/255/", "%/192/%/128/", "%/193/%/161/", "%/224/%/159/%/191/",
				"%/237/%/160/%/128/", "%/240/%/143/%/191/%/191/", "%/244/%/144/%/128/%/128/",
				"%/245/%/128/%/128/%/128/", "%/194/", "%/226/A%/172/", "%/240/%/159/%/154/">> as invalid loop
				assert ("malformed key rejected", json.parsed_object ("{%"" + invalid.item + "%":1}") = Void)
				assert ("malformed value rejected", json.parsed_value ("[%"" + invalid.item + "%"]") = Void)
			end
			across <<"\uD800", "\uDC00", "\ud800\uD800", "\uDC00\ud800", "\ud800x\udc00", "\uD800\\uDC00">> as invalid loop
				assert ("malformed escape in field name rejected", json.parsed_object ("{%"" + invalid.item + "%":1}") = Void)
				assert ("malformed escape in tracker value rejected", json.parsed_tracker_value ("[%"" + invalid.item + "%"]") = Void)
			end
			assert ("literal backslash and real replacement character preserved",
				attached {JSON_OBJECT} json.parsed_tracker_value ("{%"label%":%"\\uD800|\uFFFD|\ud83d\ude80%"}") as valid_object and then
				attached json.string (valid_object, "label") as label and then label.same_string ({STRING_32} "\uD800|%/65533/|%/128640/"))
			across <<"{%"label", "{%"label%":%"ready", "[%"value\", "[%"value\%"", "[%"value\\", "[%"\u1234">> as incomplete loop
				assert ("truncated strings rejected before SDK decoding", json.parsed_value (incomplete.item) = Void)
			end
			across <<"{%"value%":1.}", "[10e]", "{%"value%":2E}", "[-.1]">> as invalid_number loop
				assert ("incomplete decimal or exponent rejected", json.parsed_value (invalid_number.item) = Void)
			end
			assert ("complete decimal and exponent still accepted", json.parsed_value ("[-0.1,1e2,2E-3]") /= Void)
			across <<"{%"id%":1,b:2", "{", "{%"id%"", "{%"id%":1,", "[{%"id%":1,b:2]",
				"{%"a%":[}]", "[]]", "{%"id%":1,}:2">> as invalid_object loop
				assert ("malformed container rejected", json.parsed_value (invalid_object.item) = Void)
			end
			assert ("quoted delimiters do not end containers", json.parsed_value ("[{%"key%":%"}][{%"}]") /= Void)
			across <<"{%"\u%"}", "{%"\u1%"}", "{%"\u12%"}", "{%"\u123%"}", "[%"\uZZZZ%"]">> as invalid_escape loop
				assert ("short or nonhex escape rejected", json.parsed_value (invalid_escape.item) = Void)
			end
			assert ("literal partial escape accepted", json.parsed_object ("{%"\\u1%":1}") /= Void)
			assert ("closing quotes distinguished from escaped quotes and backslashes",
				json.parsed_value ("[%"\%"%",%"\\%",%"\\\%"%"]") /= Void)
			across <<"%/194/%/128/", "%/223/%/191/", "%/224/%/160/%/128/", "%/237/%/159/%/191/",
				"%/238/%/128/%/128/", "%/240/%/144/%/128/%/128/", "%/244/%/143/%/191/%/191/">> as valid loop
				assert ("valid scalar boundary accepted", json.parsed_value ("[%"" + valid.item + "%"]") /= Void)
			end
		end

	test_comment_refresh_and_recovery
		local
			runner: SYM_FAKE_SHELL_RUNNER
			tracker: SYM_GITHUB_TRACKER
			gateway: SYM_TRACKER_GATEWAY
			p, source, changed: JSON_OBJECT
			dispatched, current_config: SYM_CONFIG
			issue: SYM_ISSUE
			before, remaining: INTEGER
			malformed: STRING_8
			policy: SYM_DISPATCH_POLICY
			labels: JSON_ARRAY
		do
			create runner.make
			create tracker.make_with_runner (runner)
			p := provider ("Owner/Repo")
			p.put_boolean (True, "comment_on_completion")
			dispatched := config (p, "open", "closed")
			dispatched.required_labels.extend ("ready")
			tracker.validate_config (dispatched)
			create gateway.make (tracker)
			source := record (101, 42, "open")
			source.put (json.string_array (<<"ready", "team">>), "labels")
			runner.enqueue_success (snapshot (<<page (<<source>>)>>))
			issue := gateway.fetch_issues_by_states (strings (<<"open">>)).issues.first

				-- Both the original and the replacement workflow must still match.
			current_config := config (p, "open", "closed")
			current_config.required_labels.extend ("team")
			tracker.validate_config (current_config)
			across <<record (101, 42, "closed"), record (102, 42, "open"), record (101, 43, "open")>> as invalid loop
				invalid.item.put (json.string_array (<<"ready", "team">>), "labels")
				runner.enqueue_success (invalid.item.representation)
			end
			across <<"ready", "team">> as label loop
				changed := record (101, 42, "open")
				changed.put (json.string_array (<<label.item>>), "labels")
				runner.enqueue_success (changed.representation)
			end
				-- The JSON library silently skips 0xFF when decoding a string.
				-- A malformed detail response must not regain the required label.
			malformed := source.representation
			malformed.replace_substring_all ("ready", "ready%/255/")
			runner.enqueue_success (malformed)
				-- Floating-point conversion can round a fractional ID or number
				-- into exactly the dispatched integer. Neither authorizes a post.
			malformed := source.representation
			malformed.replace_substring_all ("101", "101.00000000000000000001")
			runner.enqueue_success (malformed)
			malformed := source.representation
			malformed.replace_substring_all ("42", "42.00000000000000000001")
			runner.enqueue_success (malformed)
				-- The SDK previously accepted all earlier fields of this truncated
				-- detail, including the matching ID, number and required labels.
			malformed := source.representation
			runner.enqueue_success (malformed.substring (1, malformed.count - 1) + ",x:1")
			runner.enqueue_success ("{}")
			runner.enqueue_success ("{%"pull_request%":{}}")
			runner.enqueue_truncated_success (source.representation)
			runner.enqueue (create {SYM_PROCESS_RESULT}.make (True, True, 1, source.representation, "timeout"))
			runner.enqueue (create {SYM_PROCESS_RESULT}.make (True, False, 1, "", "missing issue"))
			from remaining := runner.pending_count until remaining = 0 loop
				before := runner.call_count
				tracker.report_completion (dispatched, issue, "stale", agent workflow_unchanged, agent workflow_unchanged)
				assert ("only one targeted refresh and no comment", runner.call_count = before + 1 and then
					runner.body_file = Void and then runner.arguments.first.same_string ("api") and then
					has_argument (runner.arguments, "/repos/owner/repo/issues/42") and then
					not has_argument (runner.arguments, "--paginate"))
				remaining := remaining - 1
			end
			runner.raise_after_queued_runs (create {DEVELOPER_EXCEPTION})
			tracker.report_completion (dispatched, issue, "refresh raised", agent workflow_unchanged, agent workflow_unchanged)
			assert ("refresh exception never reaches the body writer", runner.body_file = Void)
				-- The workflow is current up to the point where the GET consumes its response.
			before := runner.call_count
			runner.enqueue_success (source.representation)
			tracker.report_completion (dispatched, issue, "opted out", agent refresh_pending (runner), agent workflow_unchanged)
			assert ("revocation during refresh vetoes the write", runner.call_count = before + 1 and then
				runner.pending_count = 0 and then runner.body_file = Void and then runner.arguments.first.same_string ("api"))
			assert ("a skipped write leaves the invalidated polling snapshot empty", tracker.last_error = Void and then tracker.last_issues.is_empty)
			runner.enqueue_success (source.representation)
			runner.enqueue_success ("")
			tracker.report_completion (dispatched, issue, "eligible again", agent workflow_unchanged, agent workflow_unchanged)
			assert ("a subsequent eligible attempt posts and removes only its own body", runner.pending_count = 0 and then
				attached runner.body_file as sent and then sent.last_string.same_string ("eligible again") and then not sent.exists)

				-- The list and the detail request can spell the same scalar differently.
			current_config.required_labels.extend ({STRING_32} "%/128640/ ready")
			source := record (101, 42, "open")
			labels := json.string_array (<<{STRING_32} "team", {STRING_32} "%/128640/ ready">>)
			labels.extend (create {JSON_STRING}.make_from_escaped_json_string ("\uD83D\uDE80 Ready"))
			source.put (labels, "labels")
			runner.enqueue_success (snapshot (<<page (<<source>>)>>))
			issue := gateway.fetch_issues_by_states (strings (<<"open">>)).issues.first
			create policy
			assert ("literal and escaped labels deduplicate before dispatch", issue.labels.count = 2 and then
				policy.is_candidate (issue, current_config))
			source.replace (json.parsed_value ("[%"team%",{%"name%":%"\ud83d\ude80 READY%"}]"), "labels")
			runner.enqueue_success (source.representation)
			runner.enqueue_success ("")
			tracker.report_completion (current_config, issue, "same label", agent workflow_unchanged, agent workflow_unchanged)
			assert ("escaped object label permits the same comment", runner.pending_count = 0 and then
				attached runner.body_file as posted and then posted.last_string.same_string ("same label") and then not posted.exists)

				-- The replacement character is itself a valid routing label.
			current_config.required_labels.extend ({STRING_32} "%/65533/")
			source.replace (json.string_array (<<{STRING_32} "team", {STRING_32} "%/128640/ ready", {STRING_32} "%/65533/">>), "labels")
			runner.enqueue_success (snapshot (<<page (<<source>>)>>))
			issue := gateway.fetch_issues_by_states (strings (<<"open">>)).issues.first
			assert ("literal replacement label accepted", policy.is_candidate (issue, current_config))
			malformed := source.representation
			malformed.replace_substring_all ("%/239/%/191/%/189/", "\uD800")
			runner.enqueue_success ("[[" + malformed + "]]")
			tracker.fetch_issues_by_states (strings (<<"open">>))
			assert ("lone surrogate never dispatches", tracker.last_error /= Void and tracker.last_issues.is_empty)
			before := runner.call_count
			runner.enqueue_success (malformed)
			tracker.report_completion (current_config, issue, "stale", agent workflow_unchanged, agent workflow_unchanged)
			assert ("lone surrogate cannot authorize a comment", runner.call_count = before + 1 and runner.body_file = Void)
			runner.enqueue_success (source.representation)
			runner.enqueue_success ("")
			tracker.report_completion (current_config, issue, "valid", agent workflow_unchanged, agent workflow_unchanged)
			assert ("valid label still posts after malformed refresh", runner.pending_count = 0 and then
				attached runner.body_file as recovered and then recovered.last_string.same_string ("valid") and then not recovered.exists)
		end

	test_comment_failure_cleanup_and_recovery
		local
			runner: SYM_FAKE_SHELL_RUNNER
			tracker: SYM_GITHUB_TRACKER
			gateway: SYM_TRACKER_GATEWAY
			p, source: JSON_OBJECT
			c: SYM_CONFIG
			issue: SYM_ISSUE
			answer: STRING_32
		do
			create runner.make
			create tracker.make_with_runner (runner)
			p := provider ("Owner/Repo")
			p.put_string ("GitHub.Example.Com", "hostname")
			p.put_boolean (True, "comment_on_completion")
			p.put_integer (12_345, "request_timeout_ms")
			c := config (p, "open", "closed")
			tracker.validate_config (c)
			create gateway.make (tracker)
			source := record (101, 42, "open")
			source.put_string ("https://github.com/other/repo/issues/9", "html_url")
			runner.enqueue_success (snapshot (<<page (<<source>>)>>))
			issue := gateway.fetch_issues_by_states (strings (<<"open">>)).issues.first
			runner.enqueue_success (source.representation)
			runner.enqueue (create {SYM_PROCESS_RESULT}.make (True, False, 1, "", "private CLI error"))
			tracker.report_completion (c, issue, "first", agent workflow_unchanged, agent workflow_unchanged)
			assert ("nonzero exit removes body", attached runner.body_file as failed and then not failed.exists)
			runner.enqueue_success (source.representation)
			runner.raise_after_queued_runs (create {DEVELOPER_EXCEPTION})
			tracker.report_completion (c, issue, "second", agent workflow_unchanged, agent workflow_unchanged)
			assert ("exception removes new body", attached runner.body_file as raised and then
				raised.last_string.same_string ("second") and then not raised.exists)
			assert ("failed comments preserve read", tracker.last_error = Void and then tracker.last_issues.first = issue)

			answer := {STRING_32} "## Result %/9731/%N%N--repo other/repo $(echo) %"quoted%""
			runner.enqueue_success (source.representation)
			runner.enqueue_success ("")
			tracker.report_completion (c, issue, answer, agent workflow_unchanged, agent workflow_unchanged)
			assert ("one read and one write per report", runner.call_count = 7 and runner.pending_count = 0)
			assert ("only completion reads and writes require confirmed exit", runner.completion_call_count = 6)
			assert ("configured host command", runner.executable.same_string ("gh") and then
				runner.cwd.is_equal (c.workflow_path.parent) and then runner.timeouts.last = 12_345)
			assert ("target uses decoded issue and configured repository", runner.arguments.count = 7 and then
				runner.arguments [1].same_string ("issue") and then runner.arguments [2].same_string ("comment") and then
				runner.arguments [3].same_string ("42") and then runner.arguments [4].same_string ("--repo") and then
				runner.arguments [5].same_string ("github.example.com/owner/repo") and then runner.arguments [6].same_string ("--body-file"))
			assert ("fresh UTF-8 body removed after success", attached runner.body_file as sent and then
				sent.path.is_absolute and then sent.last_string.same_string ({UTF_CONVERTER}.utf_32_string_to_utf_8_string_8 (answer)) and then
				not sent.exists)
		end

feature -- Snapshot lifecycle

	test_replaced_tracker_logs_to_configured_sink
		local
			log_file: PLAIN_TEXT_FILE
			logger: SYM_LOGGER
			gateway: SYM_TRACKER_GATEWAY
			tracker: SYM_GITHUB_TRACKER
			runner: SYM_FAKE_SHELL_RUNNER
			failure: DEVELOPER_EXCEPTION
			read: SYM_TRACKER_RESULT
			event: detachable JSON_OBJECT
		do
			create log_file.make_open_temporary
			log_file.close
			create logger.make (log_file.path)
			create gateway.make (create {SYM_MEMORY_TRACKER}.make)
			create runner.make_with_logger (logger)
			create tracker.make_with_runner (runner)
			tracker.validate_config (config (provider ("Owner/Repo"), "open", "closed"))
			gateway.replace_adapter (tracker)

			create failure
			failure.set_description ("private tracker runner detail")
			runner.raise_after_queued_runs (failure)
			read := gateway.fetch_issues_by_states (strings (<<"open">>))
			assert ("failed read returns no stale issues", read.error /= Void and read.issues.is_empty)
			runner.enqueue_success (snapshot (<<page (<<record (101, 1, "open")>>)>>))
			read := gateway.fetch_issues_by_states (strings (<<"open">>))
			assert ("next read recovers", read.is_success and read.issues.count = 1)

			log_file.open_read
			log_file.read_stream (log_file.count)
			event := json.parsed_object (log_file.last_string)
			log_file.close
			log_file.delete
			assert ("replacement logs the failed read to the configured sink", attached event as line and then
				attached json.string (line, "event") as name and then name.same_string ("github_read_failed") and then
				attached json.string (line, "message") as message and then message.same_string_general (failure.generator))
			assert ("provider detail stays private", not log_file.last_string.has_substring ("private tracker runner detail"))
		end

	test_paginated_snapshot_and_process_arguments
		local
			runner: SYM_FAKE_SHELL_RUNNER
			tracker: SYM_GITHUB_TRACKER
			p, pull_request: JSON_OBJECT
			c: SYM_CONFIG
		do
			create runner.make
			create tracker.make_with_runner (runner)
			p := provider ("Owner/Repo")
			p.put_string ("GitHub.Example.Com", "hostname")
			p.put_integer (12_345, "request_timeout_ms")
			c := config (p, "open", "closed")
			tracker.validate_config (c)
			create pull_request.make_empty
			pull_request.put (create {JSON_OBJECT}.make_empty, "pull_request")
			runner.enqueue_success (snapshot (<<page (<<record (101, 1, "open"), pull_request>>), page (<<record (102, 2, "closed"), record (103, 3, "open")>>)>>))
			tracker.fetch_issues_by_states (strings (<<" OPEN ">>))
			assert ("all pages included and PR ignored", tracker.last_error = Void and tracker.last_issues.count = 2)
			assert ("first identity", tracker.last_issues.first.id.same_string ("github:github.example.com:101") and tracker.last_issues.first.identifier.same_string ("github.example.com/owner/repo#1"))
			assert ("later page retained", tracker.last_issues.last.id.same_string ("github:github.example.com:103"))
			assert ("one CLI invocation", runner.call_count = 1 and runner.pending_count = 0)
			assert ("executable and workflow cwd", runner.executable.same_string ("gh") and runner.cwd.is_equal (c.workflow_path.parent))
			assert ("configured timeout", runner.timeouts.first = 12_345)
			assert ("API command", has_argument (runner.arguments, "api") and has_argument (runner.arguments, "--method") and has_argument (runner.arguments, "GET"))
			assert ("hostname is explicit", has_argument (runner.arguments, "--hostname") and has_argument (runner.arguments, "github.example.com"))
			assert ("pagination and pinned API", has_argument (runner.arguments, "--paginate") and has_argument (runner.arguments, "--slurp") and has_argument (runner.arguments, "Accept: application/vnd.github+json") and has_argument (runner.arguments, "X-GitHub-Api-Version: 2022-11-28"))
			assert ("deterministic all-state endpoint", has_argument (runner.arguments, "/repos/owner/repo/issues?state=all&per_page=100&sort=created&direction=asc"))
		end

	test_refresh_failure_empty_recovery_and_missing_issue
		local
			runner: SYM_FAKE_SHELL_RUNNER
			tracker: SYM_GITHUB_TRACKER
			changed: JSON_OBJECT
			ids: ARRAYED_LIST [STRING_32]
		do
			create runner.make
			create tracker.make_with_runner (runner)
			tracker.validate_config (config (provider ("Owner/Repo"), "open", "closed"))
			ids := strings (<<"github:github.com:101">>)
			runner.enqueue_success (snapshot (<<page (<<record (101, 1, "open")>>)>>))
			tracker.fetch_issues_by_ids (ids)
			assert ("id refresh works before first poll", tracker.last_error = Void and tracker.last_issues.count = 1 and runner.call_count = 1)
			assert ("default timeout", runner.timeouts.first = 30_000)
			runner.enqueue (create {SYM_PROCESS_RESULT}.make (True, False, 1, "", "request failed"))
			tracker.fetch_issues_by_ids (ids)
			assert ("failed refresh removes old result", tracker.last_error /= Void and tracker.last_issues.is_empty)
			tracker.fetch_issues_by_ids (create {ARRAYED_LIST [STRING_32]}.make (0))
			assert ("empty after failure does not consume response", tracker.last_issues.is_empty and runner.call_count = 2)
			changed := record (101, 1, "closed")
			changed.put (json.string_array (<<" Ready ">>), "labels")
			runner.enqueue_success (snapshot (<<page (<<changed>>)>>))
			tracker.fetch_issues_by_ids (ids)
			assert ("fresh changed state and labels", tracker.last_error = Void and tracker.last_issues.count = 1 and then tracker.last_issues.first.state.same_string ("closed") and then tracker.last_issues.first.labels.has ("ready"))
			runner.enqueue_success (snapshot (<<page (<<changed>>), page (<<changed>>)>>))
			tracker.fetch_issues_by_ids (ids)
			assert ("later duplicate invalidates whole snapshot", tracker.last_error /= Void and tracker.last_issues.is_empty)
			runner.enqueue_success (snapshot (<<page (<<record (101, 1, "open")>>)>>))
			tracker.fetch_issues_by_states (strings (<<"open">>))
			assert ("poll recovers after duplicate", tracker.last_error = Void and tracker.last_issues.count = 1)
			runner.enqueue_success (snapshot (<<page (<<record (202, 2, "open")>>)>>))
			tracker.fetch_issues_by_ids (ids)
			assert ("missing issue has no stale cached fallback", tracker.last_error = Void and tracker.last_issues.is_empty and runner.call_count = 6)
		end

	test_transport_and_payload_failures_are_atomic
		local
			runner: SYM_FAKE_SHELL_RUNNER
			tracker: SYM_GITHUB_TRACKER
			good, malformed: JSON_OBJECT
			states: ARRAYED_LIST [STRING_32]
			payload: STRING_8
		do
			create runner.make
			create tracker.make_with_runner (runner)
			tracker.validate_config (config (provider ("Owner/Repo"), "open", "closed"))
			states := strings (<<"open">>)
			good := record (101, 1, "open")
			payload := snapshot (<<page (<<good>>)>>)
			runner.enqueue (create {SYM_PROCESS_RESULT}.make (True, False, 1, payload, "secret CLI detail"))
			runner.enqueue (create {SYM_PROCESS_RESULT}.make (True, True, 0, payload, "timeout"))
			runner.enqueue (create {SYM_PROCESS_RESULT}.make (False, False, -1, payload, "launch failure"))
			runner.enqueue_truncated_success (payload)
			across 1 |..| 4 as attempt loop
				tracker.fetch_issues_by_states (states)
				assert ("process failure cannot publish valid partial output", tracker.last_error /= Void and tracker.last_issues.is_empty)
				assert ("public error omits captured CLI data", attached tracker.last_error as failure and then not failure.message.has_substring ("secret CLI detail") and then not failure.message.has_substring ("A GitHub task"))
			end
			assert ("empty input does not invoke the SDK parser", json.parsed_value ("") = Void and then
				json.parsed_object ("") = Void and then json.parsed_tracker_value ("") = Void)
			runner.enqueue_success ("")
			tracker.fetch_issues_by_states (states)
			assert ("empty response is a payload error", tracker.last_issues.is_empty and then
				attached tracker.last_error as empty_error and then empty_error.code.same_string ("tracker_response"))
			across <<"not JSON", "{}", "[]", "[{}]", "[[1]]", "[[{}]]">> as bad_payload loop
				runner.enqueue_success (bad_payload.item)
				tracker.fetch_issues_by_states (states)
				assert ("malformed envelope or record fails", tracker.last_error /= Void and tracker.last_issues.is_empty)
			end
			malformed := record (202, 2, "closed")
			malformed.replace_with_string ("", "title")
			runner.enqueue_success (snapshot (<<page (<<good>>), page (<<malformed>>)>>))
			tracker.fetch_issues_by_states (states)
			assert ("malformed filtered-out issue invalidates preceding result", tracker.last_error /= Void and tracker.last_issues.is_empty)
			runner.enqueue_success (snapshot (<<page (<<good>>), page (<<record (101, 2, "closed")>>)>>))
			tracker.fetch_issues_by_states (states)
			assert ("duplicate id across states and pages rejected", tracker.last_error /= Void and tracker.last_issues.is_empty)
			runner.enqueue_success (snapshot (<<page (<<good>>), page (<<record (202, 1, "closed")>>)>>))
			tracker.fetch_issues_by_states (states)
			assert ("duplicate identifier across pages rejected", tracker.last_error /= Void and tracker.last_issues.is_empty)
			runner.enqueue_success ("[[],[]]")
			tracker.fetch_issues_by_states (states)
			assert ("empty successful snapshot recovers", tracker.last_error = Void and tracker.last_issues.is_empty and runner.pending_count = 0)
		end

	test_empty_reads_and_secret_environment_names
		local
			runner: SYM_FAKE_SHELL_RUNNER
			tracker: SYM_GITHUB_TRACKER
			names: ARRAYED_LIST [STRING_32]
		do
			create runner.make
			create tracker.make_with_runner (runner)
			tracker.fetch_issues_by_states (create {ARRAYED_LIST [STRING_32]}.make (0))
			tracker.fetch_issues_by_ids (create {ARRAYED_LIST [STRING_32]}.make (0))
			assert ("empty unconfigured reads skip process", tracker.last_issues.is_empty and runner.call_count = 0)
			tracker.validate_config (config (provider ("Owner/Repo"), "open", "closed"))
			runner.enqueue_success (snapshot (<<page (<<record (101, 1, "open")>>)>>))
			tracker.fetch_issues_by_states (strings (<<"open">>))
			assert ("preceding result exists", tracker.last_issues.count = 1)
			tracker.fetch_issues_by_states (create {ARRAYED_LIST [STRING_32]}.make (0))
			tracker.fetch_issues_by_ids (create {ARRAYED_LIST [STRING_32]}.make (0))
			assert ("empty reads clear preceding result and skip process", tracker.last_issues.is_empty and runner.call_count = 1)
			names := tracker.secret_environment_names
			assert ("four authentication environment variables", names.count = 4)
			assert ("standard token names", has_argument (names, "GH_TOKEN") and has_argument (names, "GITHUB_TOKEN"))
			assert ("enterprise token names", has_argument (names, "GH_ENTERPRISE_TOKEN") and has_argument (names, "GITHUB_ENTERPRISE_TOKEN"))
		end

feature -- Codec boundaries

	test_codec_mapping_native_reference_and_pull_request_reset
		local
			codec: SYM_GITHUB_ISSUE_CODEC
			o, assignee, label, supplied_native, pr: JSON_OBJECT
			labels: JSON_ARRAY
		do
			create codec.make
			o := record (9_007_199_254_740_993, 42, "open")
			o.put_string ("Detailed body", "body")
			o.put_string ("https://github.example.com/owner/repo/issues/42", "html_url")
			o.put_string ("2026-08-15T12:30:10Z", "created_at")
			o.put_string ("2026-08-15T14:30:10+02:00", "updated_at")
			create assignee.make_empty
			assignee.put_integer (123, "id")
			o.put (assignee, "assignee")
			create labels.make_empty
			labels.extend (create {JSON_STRING}.make_from_string (" Compiler "))
			create label.make_empty
			label.put_string (" READY ", "name")
			labels.extend (label)
			o.put (labels, "labels")
			create supplied_native.make_empty
			supplied_native.put_string ("must-not-enter-prompt", "token")
			o.put (supplied_native, "native_ref")
			o.put_string ("must-not-enter-prompt", "authorization")
			codec.decode (o, "owner/repo", "github.example.com")
			assert ("large integer identity decoded exactly", codec.error = Void and not codec.is_pull_request and attached codec.issue)
			if attached codec.issue as issue then
				assert ("provider identity", issue.id.same_string ("github:github.example.com:9007199254740993") and issue.identifier.same_string ("github.example.com/owner/repo#42"))
				assert ("body and URL mapped", attached issue.description as body and then body.same_string ("Detailed body") and then attached issue.url as url and then url.same_string ("https://github.example.com/owner/repo/issues/42"))
				assert ("assignee and labels mapped", attached issue.assignee_id as assignee_id and then assignee_id.same_string ("123") and then issue.labels.count = 2 and then issue.labels.has ("compiler") and then issue.labels.has ("ready"))
				assert ("dates mapped as equivalent instants", attached issue.created_at as created and then attached issue.updated_at as updated and then created.is_equal (updated))
				assert ("default dispatch behavior", issue.dispatchable and issue.priority = Void and issue.branch_name = Void and issue.blocked_by.is_empty)
				assert ("native reference is allowlisted", attached issue.native_ref as native and then native.count = 3 and then attached json.string (native, "hostname") as host and then host.same_string ("github.example.com") and then attached json.string (native, "repository") as repo and then repo.same_string ("owner/repo") and then attached json.integer_64 (native, "number") as number and then number.item = 42)
			end
			create pr.make_empty
			pr.put (create {JSON_OBJECT}.make_empty, "pull_request")
			codec.decode (pr, "owner/repo", "github.example.com")
			assert ("PR does not retain prior issue", codec.is_pull_request and codec.issue = Void and codec.error = Void)
			codec.decode (record (101, 1, "closed"), "owner/repo", "github.example.com")
			assert ("ordinary issue resets PR and optional state", not codec.is_pull_request and codec.error = Void and then attached codec.issue as next_issue and then next_issue.description = Void and then next_issue.url = Void and then next_issue.assignee_id = Void and then next_issue.labels.is_empty and then next_issue.created_at = Void and then next_issue.updated_at = Void)
		end

	test_codec_rejects_malformed_required_fields_and_recovers
		local
			codec: SYM_GITHUB_ISSUE_CODEC
			o: JSON_OBJECT
		do
			create codec.make
			across <<{INTEGER_64} 0, {INTEGER_64} -1>> as invalid_id loop
				codec.decode (record (invalid_id.item, 1, "open"), "owner/repo", "github.com")
				assert ("nonpositive id rejected", codec.error /= Void and codec.issue = Void)
				codec.decode (record (101, invalid_id.item, "open"), "owner/repo", "github.com")
				assert ("nonpositive issue number rejected", codec.error /= Void and codec.issue = Void)
			end
			o := record (101, 1, "open")
			o.replace_with_string ("101", "id")
			codec.decode (o, "owner/repo", "github.com")
			assert ("string id rejected", codec.error /= Void and codec.issue = Void)
			o := record (101, 1, "open")
			o.replace (create {JSON_NUMBER}.make_real (1.5), "number")
			codec.decode (o, "owner/repo", "github.com")
			assert ("fractional number rejected", codec.error /= Void and codec.issue = Void)
			o := record (101, 1, "open")
			o.replace (create {JSON_NUMBER}.make_natural (9_223_372_036_854_775_808), "id")
			codec.decode (o, "owner/repo", "github.com")
			assert ("overflow id rejected", codec.error /= Void and codec.issue = Void)
			o := record (101, 1, "open")
			o.replace_with_string (" %T ", "title")
			codec.decode (o, "owner/repo", "github.com")
			assert ("blank title rejected", codec.error /= Void and codec.issue = Void)
			codec.decode (record (101, 1, "Todo"), "owner/repo", "github.com")
			assert ("unknown GitHub state rejected", codec.error /= Void and codec.issue = Void)
			codec.decode (record (101, 1, "open"), "owner/repo", "github.com")
			assert ("valid decode clears preceding error", codec.error = Void and attached codec.issue and not codec.is_pull_request)
			o := record (101, 1, "closed")
			o.put (Void, "body")
			o.put (Void, "assignee")
			o.put (Void, "created_at")
			o.put (Void, "updated_at")
			codec.decode (o, "owner/repo", "github.com")
			assert ("nullable optional fields accepted", codec.error = Void and then attached codec.issue as issue and then issue.description = Void and then issue.assignee_id = Void and then issue.created_at = Void and then issue.updated_at = Void)
			o.replace_with_integer (42, "body")
			o.put_boolean (True, "html_url")
			o.replace_with_string ("wrong shape", "assignee")
			o.replace_with_string ("invalid timestamp", "created_at")
			o.replace_with_boolean (False, "updated_at")
			o.put_integer (42, "labels")
			codec.decode (o, "owner/repo", "github.com")
			assert ("malformed optionals do not invalidate core issue", codec.error = Void and then attached codec.issue as optional_issue and then optional_issue.description = Void and then optional_issue.url = Void and then optional_issue.assignee_id = Void and then optional_issue.created_at = Void and then optional_issue.updated_at = Void and then optional_issue.labels.is_empty)
		end

feature {NONE} -- Fixtures

	workflow_unchanged: BOOLEAN
		do
			Result := True
		end

	refresh_pending (a_runner: SYM_FAKE_SHELL_RUNNER): BOOLEAN
		do
			Result := a_runner.pending_count > 0
		end

	provider (a_repository: READABLE_STRING_GENERAL): JSON_OBJECT
		do
			create Result.make_empty
			Result.put_string (a_repository, "repository")
		end

	config (a_provider: JSON_OBJECT; a_active, a_terminal: READABLE_STRING_GENERAL): SYM_CONFIG
		local
			root, tracker: JSON_OBJECT
			workflow: SYM_WORKFLOW
			path: PATH
		do
			create root.make_empty
			create tracker.make_empty
			tracker.put_string ("github", "kind")
			tracker.put (a_provider, "provider")
			tracker.put (json.string_array (<<a_active>>), "active_states")
			tracker.put (json.string_array (<<a_terminal>>), "terminal_states")
			root.put (tracker, "tracker")
			create path.make_from_string ("tests/fixtures/github/WORKFLOW.md")
			create workflow.make (root, "prompt", path.absolute_path, "github-test")
			create Result.make (workflow)
		end

	record (a_id, a_number: INTEGER_64; a_state: READABLE_STRING_GENERAL): JSON_OBJECT
		do
			create Result.make_empty
			Result.put_integer (a_id, "id")
			Result.put_integer (a_number, "number")
			Result.put_string ("A GitHub task", "title")
			Result.put_string (a_state, "state")
		end

	page (a_records: ARRAY [JSON_OBJECT]): JSON_ARRAY
		do
			create Result.make_empty
			across a_records as c loop Result.extend (c.item) end
		end

	snapshot (a_pages: ARRAY [JSON_ARRAY]): STRING_8
		local
			root: JSON_ARRAY
		do
			create root.make_empty
			across a_pages as c loop root.extend (c.item) end
			Result := root.representation
		end

	strings (a_values: ARRAY [STRING_32]): ARRAYED_LIST [STRING_32]
		do
			create Result.make (a_values.count)
			Result.compare_objects
			across a_values as c loop Result.extend (c.item) end
		end

	has_argument (a_arguments: ITERABLE [STRING_32]; a_value: READABLE_STRING_GENERAL): BOOLEAN
		do
			across a_arguments as c until Result loop Result := c.item.same_string_general (a_value) end
		end

	json: SYM_JSON once create Result end

end
