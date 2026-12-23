note
	description: "GitHub Issues polling and optional completion comments through the host GitHub CLI."

class
	SYM_GITHUB_TRACKER

inherit
	SYM_TRACKER_ADAPTER
		redefine
			secret_environment_names,
			can_report_completion,
			report_completion
		end

create
	make,
	make_with_logger,
	make_with_runner

feature {NONE} -- Initialization

	make
		do
			make_with_logger ({SYM_LOGGER}.default_logger)
		end

	make_with_logger (a_logger: SYM_LOGGER)
		local
			request_runner: SYM_SHELL_RUNNER
		do
			create request_runner.make_with_output_limit_and_logger (16_777_216, a_logger)
			make_with_runner (request_runner)
		end

	make_with_runner (a_runner: SYM_SHELL_RUNNER)
		do
			runner := a_runner
			create repository.make_empty
			hostname := "github.com"
			request_timeout_ms := 30_000
			create request_directory.make_empty
			create last_issues.make (0)
			create codec.make
		ensure
			unconfigured: not is_configured and completion_config = Void
			idle: last_issues.is_empty and last_error = Void
		end

feature -- Access

	kind: STRING_32 = "github"

	repository: STRING_32

	hostname: STRING_32

	request_timeout_ms: INTEGER_64

	last_issues: ARRAYED_LIST [SYM_ISSUE]

	last_error: detachable SYM_ERROR

	secret_environment_names: ARRAYED_LIST [STRING_32]
		do
			create Result.make (4)
			Result.extend ("GH_TOKEN")
			Result.extend ("GITHUB_TOKEN")
			Result.extend ("GH_ENTERPRISE_TOKEN")
			Result.extend ("GITHUB_ENTERPRISE_TOKEN")
		end

feature -- Configuration

	validate_config (a_config: SYM_CONFIG)
			-- Local validation only: never invoke gh or contact GitHub here.
		local
			provider: JSON_OBJECT
		do
			-- Revalidation invalidates the old source even when the new config fails.
			is_configured := False
			completion_config := Void
			last_error := Void
			last_issues.wipe_out
			create repository.make_empty
			hostname := "github.com"
			request_timeout_ms := 30_000
			create request_directory.make_empty
			provider := a_config.tracker_provider
			if not a_config.tracker_kind.is_case_insensitive_equal (kind) then
				create last_error.make ("unsupported_tracker_kind", "Expected tracker.kind=github")
			elseif not attached json.string (provider, "repository") as repo or else
				not is_repository (strings.trimmed (repo))
			then
				invalid_config ("GitHub provider.repository must be owner/repo")
			else
				repository := strings.normalized (repo)
				if provider.has_key ("hostname") then
					if attached json.string (provider, "hostname") as host and then is_hostname (strings.trimmed (host)) then
						hostname := strings.normalized (host)
					else
						invalid_config ("GitHub provider.hostname must be a DNS hostname without scheme, port, or path")
					end
				end
				if provider.has_key ("request_timeout_ms") then
					if attached json.integer_64 (provider, "request_timeout_ms") as timeout and then
						timeout.item > 0 and then timeout.item <= {INTEGER}.max_value
					then
						request_timeout_ms := timeout.item
					else
						invalid_config ("GitHub provider.request_timeout_ms must be an integer from 1 through 2147483647")
					end
				end
				if provider.has_key ("comment_on_completion") and then
					not attached {JSON_BOOLEAN} provider.item ("comment_on_completion")
				then
					invalid_config ("GitHub provider.comment_on_completion must be a boolean")
				end
				if not supported_states (a_config.active_states) or else not supported_states (a_config.terminal_states) then
					invalid_config ("GitHub tracker states must use open or closed")
				end
				if last_error = Void then
					if json.boolean (provider, "comment_on_completion", False) then
						completion_config := a_config
					end
					request_directory := a_config.workflow_path.parent
					is_configured := True
				end
			end
		ensure then
			configured_iff_success: (last_error = Void) = is_configured
			current_opt_in_only: attached completion_config as selected implies
				selected = a_config and then json.boolean (a_config.tracker_provider, "comment_on_completion", False)
			no_stale_issues: last_issues.is_empty
		end

feature -- Reads

	fetch_issues_by_states (a_states: LIST [STRING_32])
		do
			create last_issues.make (10)
			last_error := Void
			if not a_states.is_empty then read_and_filter (a_states, Void) end
		end

	fetch_issues_by_ids (a_ids: LIST [STRING_32])
			-- Read all states without a mutable ID-to-number cache. Fresh adapters
			-- can refresh previously dispatched IDs after workflow replacement.
		do
			create last_issues.make (a_ids.count)
			last_error := Void
			if not a_ids.is_empty then read_and_filter (Void, a_ids) end
		end

feature -- Completion

	can_report_completion (a_config: SYM_CONFIG): BOOLEAN
		do
			Result := completion_config /= Void and then a_config.tracker_kind.is_case_insensitive_equal (kind) and then
				json.boolean (a_config.tracker_provider, "comment_on_completion", False)
		end

	report_completion (a_config: SYM_CONFIG; a_issue: SYM_ISSUE; a_text: STRING_32;
		a_workflow_is_current, a_revision_is_current: FUNCTION [BOOLEAN])
			-- Both the dispatch workflow and the current adapter must allow comments.
			-- Use only the decoded issue number and validated host/repo, never html_url.
		local
			context: SYM_LOG_CONTEXT
			policy: SYM_DISPATCH_POLICY
			failed: BOOLEAN
		do
			if not failed and then can_report_completion (a_config) and then attached completion_config as current_config and then
				attached a_issue.native_ref as ref and then
				attached json.string (ref, "hostname") as host and then hostname.same_string (host) and then
				attached json.string (ref, "repository") as repo and then repository.same_string (repo) and then
				attached json.integer_64 (ref, "number") as number and then number.item > 0 and then
				a_issue.identifier.same_string (hostname + "/" + repository + "#" + number.item.out) and then
				not strings.is_blank (a_text)
			then
				create context.make_with_values (a_issue.id, a_issue.identifier, Void)
				create policy
					-- The worker's snapshot predates after_run and the publication queue.
					-- The publisher owns this adapter independently of the polling gateway.
				if not attached refreshed_issue (number.item) as fresh then
					runner.logger.warning ("github_comment_refresh_failed", "Could not verify the issue before commenting", context)
				elseif not fresh.id.same_string (a_issue.id) or else not fresh.identifier.same_string (a_issue.identifier) or else
					not policy.is_candidate (fresh, a_config) or else not policy.is_candidate (fresh, current_config)
				then
					runner.logger.info ("github_comment_skipped", "Issue identity or eligibility changed", context)
				else
					post_comment (number.item, a_text, context, a_workflow_is_current, a_revision_is_current)
				end
			end
		rescue
			runner.logger.error_last_exception_type ("github_comment_failed")
			failed := True
			retry
		end

feature {NONE} -- Requests and atomic snapshots

	refreshed_issue (a_number: INTEGER_64): detachable SYM_ISSUE
			-- Read the intended issue directly so pagination cannot delay the final check.
		require
			configured: is_configured
			positive_issue_number: a_number > 0
		do
			runner.run_for_completion ("gh", request_arguments (a_number), request_directory, request_timeout_ms, Void, Void)
			if runner.last_result.is_success and then not runner.last_output_truncated and then
				attached {JSON_OBJECT} json.parsed_tracker_value (runner.last_result.output) as record
			then
				codec.decode (record, repository, hostname)
				Result := codec.issue
			end
		end

	post_comment (a_number: INTEGER_64; a_text: STRING_32; a_context: SYM_LOG_CONTEXT;
		a_workflow_is_current, a_revision_is_current: FUNCTION [BOOLEAN])
			-- Keep the answer out of command lines and the agent's reusable checkout.
		require
			positive_issue_number: a_number > 0
			answer_present: not a_text.is_empty
		local
			body: RAW_FILE
			args: ARRAYED_LIST [READABLE_STRING_GENERAL]
			environment: EXECUTION_ENVIRONMENT
			skipped, posted: BOOLEAN
		do
			create environment
			if attached environment.temporary_directory_path as temp then
				create body.make_open_temporary_with_prefix (temp.extended ("symphony-comment-").name)
				body.put_string (strings.utf_8 (a_text))
				body.flush
				body.close
				create args.make (7)
				args.extend ("issue")
				args.extend ("comment")
				args.extend (a_number.out)
				args.extend ("--repo")
				args.extend (hostname + "/" + repository)
				args.extend ("--body-file")
				args.extend (body.path.absolute_path.name)
					-- The issue GET can block while the operator revokes permission.
				if a_workflow_is_current.item ([]) then
						-- A Windows launch may queue behind another child. Revalidate
						-- again after any wait, before starting the CLI.
					runner.run_for_completion ("gh", args, request_directory, request_timeout_ms,
						a_workflow_is_current, a_revision_is_current)
					skipped := runner.last_launch_skipped
					posted := runner.last_result.is_success
				else
					skipped := True
				end
				remove_comment_body (body)
			end
			if skipped then
				runner.logger.warning ("completion_skipped", "Workflow changed or could not be verified before posting", a_context)
			elseif posted then
				runner.logger.info ("github_comment_posted", "Posted the Codex final answer", a_context)
			else
				runner.logger.warning ("github_comment_failed", "Could not post the Codex final answer", a_context)
			end
		rescue
			if attached body as file then remove_comment_body (file) end
		end

	remove_comment_body (a_file: RAW_FILE)
			-- A cleanup failure cannot undo an already posted comment.
		local
			failed: BOOLEAN
		do
			if not failed then
				if not a_file.is_closed then a_file.close end
				if a_file.path_exists then a_file.delete end
			end
		rescue
			runner.logger.error_last_exception_type ("github_comment_cleanup_failed")
			failed := True
			retry
		end

	read_and_filter (a_states, a_ids: detachable LIST [STRING_32])
		require
			one_filter: (a_states /= Void) /= (a_ids /= Void)
			fresh_read: last_error = Void and last_issues.is_empty
		local
			failed: BOOLEAN
		do
			if failed then
				last_issues.wipe_out
				create last_error.make ("tracker_request", "Unexpected GitHub request failure")
			elseif not is_configured then
				invalid_config ("GitHub tracker must be validated before reading")
			else
				runner.run ("gh", request_arguments (0), request_directory, request_timeout_ms)
				if runner.last_result.timed_out then
					create last_error.make ("tracker_request", "GitHub request exceeded provider.request_timeout_ms")
				elseif not runner.last_result.is_success then
					-- CLI output can include credentials or raw provider payloads. Do not
					-- place stdout, stderr, or command text in public errors.
					create last_error.make ("tracker_request", "GitHub request failed; check gh installation, authentication, repository access, and rate limits")
				elseif runner.last_output_truncated then
					response_error ("GitHub snapshot exceeds the 16 MiB capture limit")
				else
					decode_snapshot (runner.last_result.output, a_states, a_ids)
				end
			end
			if last_error /= Void then last_issues.wipe_out end
		rescue
			runner.logger.error_last_exception_type ("github_read_failed")
			failed := True
			retry
		end

	request_arguments (a_number: INTEGER_64): ARRAYED_LIST [READABLE_STRING_GENERAL]
			-- A positive issue number selects one record. Zero requests the complete snapshot.
		require
			configured: is_configured
			number_or_snapshot: a_number >= 0
		do
			create Result.make (13)
			Result.extend ("api")
			Result.extend ("--method")
			Result.extend ("GET")
			Result.extend ("--hostname")
			Result.extend (hostname)
			if a_number > 0 then
				Result.extend ("/repos/" + repository + "/issues/" + a_number.out)
			else
				Result.extend ("--paginate")
				Result.extend ("--slurp")
				Result.extend ("/repos/" + repository + "/issues?state=all&per_page=100&sort=created&direction=asc")
			end
			Result.extend ("--header")
			Result.extend ("Accept: application/vnd.github+json")
			Result.extend ("--header")
			Result.extend ("X-GitHub-Api-Version: 2022-11-28")
		ensure
			paginate_only_snapshots: (a_number = 0) =
				(across Result as arg some arg.item.as_string_32.same_string ("--paginate") end)
		end

	decode_snapshot (a_text: READABLE_STRING_8; a_states, a_ids: detachable LIST [STRING_32])
		local
			seen_ids, seen_identifiers, seen_keys: HASH_TABLE [BOOLEAN, STRING_32]
			identifier_key, workspace_key: STRING_32
		do
			if attached {JSON_ARRAY} json.parsed_tracker_value (a_text) as pages and then not pages.is_empty then
				create seen_ids.make (100)
				create seen_identifiers.make (100)
				create seen_keys.make (100)
				seen_ids.compare_objects
				seen_identifiers.compare_objects
				seen_keys.compare_objects
				across pages as page_cursor until last_error /= Void loop
					if attached {JSON_ARRAY} page_cursor.item as records then
						across records as record_cursor until last_error /= Void loop
							if attached {JSON_OBJECT} record_cursor.item as record then
								codec.decode (record, repository, hostname)
								if attached codec.issue as issue then
									identifier_key := filesystem_key (issue.identifier)
									workspace_key := filesystem_key (safety.workspace_key (issue.identifier))
									if seen_ids.has (issue.id) or else seen_identifiers.has (identifier_key) or else seen_keys.has (workspace_key) then
										response_error ("GitHub snapshot contains duplicate issue or workspace identities")
									else
										seen_ids.force (True, issue.id)
										seen_identifiers.force (True, identifier_key)
										seen_keys.force (True, workspace_key)
										if (attached a_states as states and then normalized_has (states, issue.state)) or else
											(attached a_ids as ids and then exact_has (ids, issue.id))
										then
											last_issues.extend (issue)
										end
									end
								elseif attached codec.error as decode_error then
									last_error := decode_error
								end
							else
								response_error ("Every GitHub issue record must be an object")
							end
						end
					else
						response_error ("Every GitHub response page must be an array")
					end
				end
			else
				response_error ("GitHub response must be a nonempty array of issue pages")
			end
		end

feature {NONE} -- Validation and filtering

	is_repository (a_value: STRING_32): BOOLEAN
		local
			parts: LIST [STRING_32]
		do
			parts := a_value.split ('/')
			Result := parts.count = 2 and then is_repository_component (parts.first) and then
				is_repository_component (parts.last)
		end

	is_repository_component (a_value: STRING_32): BOOLEAN
		do
			Result := not a_value.is_empty and then not a_value.same_string (".") and then not a_value.same_string ("..") and then
				across a_value as cursor all
					is_ascii_alphanumeric (cursor.item) or else cursor.item = '-' or else cursor.item = '_' or else cursor.item = '.'
				end
		end

	is_hostname (a_value: STRING_32): BOOLEAN
		local
			parts: LIST [STRING_32]
		do
			parts := a_value.split ('.')
			Result := not a_value.is_empty and then a_value.count <= 253
			across parts as cursor until not Result loop
				Result := not cursor.item.is_empty and then cursor.item.count <= 63 and then
					is_ascii_alphanumeric (cursor.item [1]) and then
					is_ascii_alphanumeric (cursor.item [cursor.item.count]) and then
					across cursor.item as character_cursor all
						is_ascii_alphanumeric (character_cursor.item) or else character_cursor.item = '-'
					end
			end
		end

	is_ascii_alphanumeric (a_character: CHARACTER_32): BOOLEAN
		do
			Result := (a_character >= 'a' and a_character <= 'z') or else
				(a_character >= 'A' and a_character <= 'Z') or else (a_character >= '0' and a_character <= '9')
		end

	supported_states (a_states: LIST [STRING_32]): BOOLEAN
		local
			state: STRING_32
		do
			Result := not a_states.is_empty
			across a_states as cursor until not Result loop
				state := strings.normalized (cursor.item)
				Result := state.same_string ("open") or else state.same_string ("closed")
			end
		end

	normalized_has (a_values: LIST [STRING_32]; a_value: READABLE_STRING_GENERAL): BOOLEAN
		local
			value: STRING_32
		do
			value := strings.normalized (a_value)
			across a_values as cursor until Result loop Result := strings.normalized (cursor.item).same_string (value) end
		end

	exact_has (a_values: LIST [STRING_32]; a_value: STRING_32): BOOLEAN
		do
			across a_values as cursor until Result loop Result := cursor.item.same_string (a_value) end
		end

	filesystem_key (a_value: STRING_32): STRING_32
		do
			Result := a_value.twin
			if {PLATFORM}.is_windows or else {PLATFORM}.is_mac then Result.to_lower end
		end

	invalid_config (a_message: READABLE_STRING_GENERAL)
		do
			if last_error = Void then create last_error.make ("invalid_tracker_config", a_message) end
		end

	response_error (a_message: READABLE_STRING_GENERAL)
		do
			create last_error.make ("tracker_response", a_message)
		end

feature {NONE} -- Storage

	is_configured: BOOLEAN

	completion_config: detachable SYM_CONFIG
			-- Current routing rules, present only for a validated workflow that opted in.

	request_directory: PATH

	runner: SYM_SHELL_RUNNER

	codec: SYM_GITHUB_ISSUE_CODEC

	json: SYM_JSON once create Result end

	strings: SYM_STRINGS once create Result end

	safety: SYM_PATH_SAFETY once create Result end

invariant
	bounded_timeout: request_timeout_ms > 0 and request_timeout_ms <= {INTEGER}.max_value
	completion_requires_configuration: completion_config /= Void implies is_configured
	configured_destination: is_configured implies not repository.is_empty and not hostname.is_empty

end
