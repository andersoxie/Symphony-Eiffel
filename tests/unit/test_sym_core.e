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
			first, second, dot_key, expected: STRING_32
			hash: SYM_HASH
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
			create hash
			across <<"CON.txt", "NUL.suffix", "Com1..", "lPt9.file", "aux.data", "PRN.">> as name loop
				expected := name.item.to_string_32
				if {PLATFORM}.is_windows then
					expected := "_" + expected + "-" + hash.sha_256_64 (name.item).to_string_32
				end
				assert ("device stem with extension", p.workspace_key (name.item).same_string (expected))
			end
			across <<"CON", "EIFFEL-42.">> as name loop
				expected := name.item.to_string_32
				if {PLATFORM}.is_windows then
					expected := expected + "-" + hash.sha_256_64 (name.item).to_string_32
				end
				assert ("existing keys unchanged", p.workspace_key (name.item).same_string (expected))
			end
			assert ("ordinary stem unchanged", p.workspace_key ("COM10.txt").same_string ("COM10.txt"))
		end

feature -- App-server messages

	test_jsonl_complete_line_limit
		local
			inbox: SYM_JSONL_INBOX
			oversized, full_line: STRING_8
		do
			create inbox.make
			create oversized.make_filled ('x', 10_485_761)
			oversized.append_character ('%N')
			inbox.append_stdout (oversized)
			assert ("complete oversized line rejected", inbox.has_overflowed)
			assert ("oversized line not queued", inbox.next_line = Void)

				-- The pipe may split a CRLF delimiter between two callbacks.
			create full_line.make_filled (' ', 10_485_760)
			full_line.put ('{', 1)
			full_line.put ('}', 2)
			create inbox.make
			inbox.append_stdout (full_line + "%R%N")
			assert ("full line with CRLF", attached inbox.next_line as whole and then whole.same_string (full_line))
			inbox.append_stdout ("{}%N")
			inbox.append_stdout (full_line + "%R")
			assert ("possible delimiter does not discard queued records", not inbox.has_overflowed)
			inbox.append_stdout ("%N")
			assert ("earlier record retained", attached inbox.next_line as first and then first.same_string ("{}"))
			assert ("full line with split CRLF", attached inbox.next_line as split and then split.same_string (full_line))

				-- Only the final CR belongs to the delimiter. Any preceding
				-- CR is legal JSON whitespace and counts against the byte limit.
			inbox.append_stdout ("{}%R%R%N[]%N")
			assert ("trailing whitespace preserved", attached inbox.next_line as padded and then padded.same_string ("{}%R"))
			assert ("next record intact", attached inbox.next_line as following and then following.same_string ("[]"))
			inbox.append_stdout ("{}%N")
			inbox.append_stdout (full_line + "%R")
			inbox.append_stdout ("%R%N")
			assert ("payload CR exceeds limit", inbox.has_overflowed and then inbox.next_line = Void)
		end

	test_drain_messages_on_exit
		local
			transport: SYM_TEST_BUFFERED_TRANSPORT
		do
			create transport.make
			transport.set_exit_output ("{%"method%":%"item/completed%"}%N{%"method%":%"turn/completed%"}%N")
			across <<"item/completed", "turn/completed">> as expected loop
				transport.next_message (5_000)
				assert ("last notifications in order", attached transport.last_message as message and then
					attached json.string (message, "method") as name and then name.same_string_general (expected.item))
			end
			transport.next_message (5_000)
			assert ("exit only after draining", attached transport.last_error as failure and then
				failure.code.same_string ("codex_process_exit") and then transport.last_message = Void)

			create transport.make
			transport.set_exit_output ("{%"id%":1,%"result%":{}}%N")
			transport.next_message_with_absolute_timeout (5_000)
			assert ("request reply preserved", transport.last_message /= Void and transport.last_error = Void)
			transport.queue_reply
			transport.request_cancel
			transport.next_message (5_000)
			assert ("cancellation still takes precedence", attached transport.last_error as cancelled and then
				cancelled.code.same_string ("agent_cancelled") and then transport.last_message = Void)

				-- Indented protocol failures must not be skipped like plain log
				-- lines, allowing a later completion to hide the malformed event.
			across <<" %T{%"item%":%"truncated", "%T %R{%"item%":%"bad%/255/%"}">> as invalid loop
				create transport.make
				transport.set_exit_output ("%N %T%N trace: {not a record}%N" + invalid.item +
					"%N %T{%"method%":%"turn/completed%"} %T%N")
				transport.next_message (5_000)
				assert ("malformed object after padding", transport.last_message = Void and then
					attached transport.last_error as malformed and then malformed.code.same_string ("codex_malformed_message"))
				transport.next_message_with_absolute_timeout (5_000)
				assert ("padded valid object still queued", transport.last_error = Void and then
					attached transport.last_message as following and then attached json.string (following, "method") as method and then
					method.same_string ("turn/completed"))
			end
		end

	test_app_server_request_ids
			-- A malformed request must not prompt a reply carrying an ID
			-- that could be mistaken for another caller's.
		local
			client: SYM_TEST_LAUNCH_CLIENT
			peer: SYM_TEST_LAUNCH_TRANSPORT
		do
			create peer.make_with_deferred_close
			create client.make_with_peer (peer)
			across <<"101.00000000000000000001", "1e2", "%"bad\uD800%"", "%"bad\uDC00%"">> as invalid loop
				check attached json.parsed_object ("{%"method%":%"item/tool/requestUserInput%",%"id%":" + invalid.item + "}") as request then
					client.handle_async_message (request, Void)
				end
				assert ("invalid ID did not provoke a reply", client.last_error = Void and then peer.write_count = 0)
			end
			across <<"101", "-1", "%"valid\uFFFD%"", "%"\uD83D\uDE80%"">> as valid loop
				create client.make_with_peer (peer)
				check attached json.parsed_object ("{%"method%":%"item/tool/requestUserInput%",%"id%":" + valid.item + "}") as request then
					client.handle_async_message (request, Void)
				end
				assert ("valid request still answered", attached client.last_error as refusal and then
					refusal.code.same_string ("codex_input_required"))
			end
			assert ("only valid requests answered", peer.write_count = 4)
		end

	test_reply_during_live_poll
			-- A listener can queue a reply while the reader is descheduled
			-- after an empty read, before the child status is sampled.
		local
			transport: SYM_TEST_BUFFERED_TRANSPORT
			timer: SYM_CODEX_STALL_TIMER
			client: SYM_TEST_LAUNCH_CLIENT
			message, params, usage: JSON_OBJECT
		do
			create transport.make
			transport.start_live_poll (False)
			create timer.make (250)
			transport.set_stall_timer (timer)
			transport.begin_activity_window
			transport.next_message (5_000)
			assert ("on-time reply during poll", transport.last_message /= Void and then not timer.detected)
			create transport.make
			transport.start_live_poll (False)
			transport.next_message_with_absolute_timeout (250)
			assert ("absolute deadline unchanged", transport.last_message = Void and then
				attached transport.last_error as timeout and then timeout.code.same_string ("codex_timeout"))

				-- The monitor can publish exit after a True sample. Contracts
				-- must not read the native state a second time.
			create transport.make
			create client.make_with_peer (transport)
			transport.start_live_poll (True)
			assert ("session snapshots are stable", client.is_started and then not client.is_started)
			transport.start_live_poll (True)
			assert ("liveness snapshots are stable", client.has_live_process and then not client.has_live_process)

				-- Ignore a malformed cumulative update without losing a valid
				-- snapshot or aborting the next message in checked builds.
			create client.make_with_peer (create {SYM_CODEX_TRANSPORT}.make)
			create message.make_empty
			message.put_string ("thread/tokenUsage/updated", "method")
			create params.make_empty
			create usage.make_empty
			usage.put_integer (3, "inputTokens")
			usage.put_integer (4, "totalTokens")
			params.put (usage, "tokenUsage")
			message.put (params, "params")
			client.handle_async_message (message, Void)
			usage.put_integer (-1, "output_tokens")
			usage.replace (create {JSON_NUMBER}.make_integer (10), "totalTokens")
			client.handle_async_message (message, Void)
			assert ("invalid update skipped", attached client.last_event as valid and then
				valid.input_tokens = 3 and then valid.output_tokens = 0 and then valid.total_tokens = 4)
			usage.put_integer (1, "outputTokens")
			client.handle_async_message (message, Void)
			assert ("telemetry resumes", attached client.last_event as next and then next.output_tokens = 1)
		end

	test_stall_timeout_reload
		local
			timer: SYM_CODEX_STALL_TIMER
			transport: SYM_TEST_BUFFERED_TRANSPORT
		do
			create timer.make (0)
			timer.record_activity (100)
			assert ("disabled", not timer.check_expired (2_000))
			timer.set_timeout (2_000)
			assert ("enable preserves activity time", not timer.check_expired (2_100))
			timer.record_activity (2_100)
			assert ("fresh activity", not timer.check_expired (3_800))
			timer.set_timeout (1_500)
			assert ("reduced timeout applies to active turn", timer.check_expired (3_800))
			timer.record_activity (3_801)
			timer.set_timeout (0)
			assert ("late activity and reload cannot revive the attempt", timer.detected)

				-- Simulate a slow logger delaying the consumer. Only the first
				-- reply arrived inside the inactivity window.
			create transport.make
			create timer.make (250)
			transport.set_stall_timer (timer)
			transport.begin_activity_window
			transport.queue_reply
			execution_environment.sleep (400_000_000)
			transport.queue_reply
			transport.next_message (5_000)
			assert ("on-time buffered reply accepted", transport.last_message /= Void and then not timer.detected)
			transport.record_activity
			transport.next_message (5_000)
			assert ("late buffered reply rejected", transport.last_message = Void and then timer.detected)
		end

	test_handshake_deadline_after_slow_event
		local
			runner: SYM_TEST_TIMED_RUNNER
		do
			create runner.make
			runner.set_event_handler (agent delay_handshake_event)
			delayed_handshake := False
			run_test_peer (runner, "handshake")
			assert ("event handler delayed consumption of initialize reply", delayed_handshake)
			assert ("fresh window for thread/start", attached runner.outcome as result_info and then
				result_info.is_success and then result_info.turn_count = 1)
		end

	test_stop_before_stall_diagnostic
		local
			runner: SYM_TEST_TIMED_RUNNER
		do
			across <<"silent", "silent-start">> as mode loop
				create runner.make
				diagnostic_count := 0
				runner.set_event_handler (agent observe_stall (?, runner))
				run_test_peer (runner, mode.item)
				assert ("delivered one diagnostic with original PID", diagnostic_count = 1 and then diagnostic_has_pid)
				assert ("process stopped before diagnostic", not alive_at_diagnostic and not resumed)
				assert ("retryable stall without an answer", attached runner.outcome as info and then
					info.should_retry and then info.final_answer = Void and then attached info.error as failure and then
					failure.code.same_string ("codex_stall_timeout"))
			end
		end

	test_failed_app_server_writes
			-- initialize, initialized, thread/start and turn/start. The peer
			-- receives the bytes and can send valid replies despite a write error.
		local
			runner: SYM_TEST_TIMED_RUNNER
			peer: SYM_TEST_LAUNCH_TRANSPORT
		do
			across 1 |..| 4 as stage loop
				create peer.make_with_failed_write (stage.item)
				create runner.make_with_peer (peer)
				run_test_peer (runner, "hook-write")
				assert ("retained write failure", attached runner.outcome as info and then
					info.is_failure and then info.should_retry and then info.turn_count = 0 and then
					info.final_answer = Void and then attached info.error as failure and then
					failure.code.same_string ("codex_write_error"))
				assert ("no later messages sent", peer.write_count = stage.item)
				assert ("only cleanup ran", attached hook_status as status and then status.same_string ("0"))
				assert ("peer released", peer.process_id = Void and then not peer.has_pending_cleanup)
			end
		end

	test_cancel_before_hook_launch
		local
			runner: SYM_TEST_TIMED_RUNNER
			peer: SYM_TEST_LAUNCH_TRANSPORT
		do
			create runner.make
			run_test_peer (runner, "hook-publish")
			assert ("eligible hook ran exactly once", attached hook_status as granted and then granted.same_string ("1"))
			create runner.make
			runner.set_event_handler (agent cancel_at_hook (?, runner))
			run_test_peer (runner, "hook-cancel")
			assert ("cancelled at start callback", hook_cancelled)
			assert ("only cleanup ran", attached hook_status as denied and then denied.same_string ("0"))

				-- The tracker moved this ID while Codex was in its original
				-- workspace. Do not start a second turn or authorize publication.
			create runner.make
			run_test_peer (runner, "hook-renamed")
			assert ("renamed workspace denies publication", attached hook_status as refused and then refused.same_string ("0"))
			assert ("stop at refresh and retain current tracker identity",
				attached runner.outcome as moved and then moved.is_success and then moved.turn_count = 1 and then
				moved.final_answer = Void and then attached moved.latest_issue as current_issue and then
				current_issue.identifier.same_string ("TIME-2"))

				-- The group is already empty but still owned after the first
				-- close. Retry cleanup without reviving the successful handoff.
			create peer.make_with_deferred_close
			create runner.make_with_peer (peer)
			run_test_peer (runner, "hook-close")
			assert ("retried and released group", attached peer.guard as group and then
				group.close_attempts = 2 and then not group.is_attached)
			assert ("session released", peer.process_id = Void and then attached runner.client as client and then
				client.session_id.is_empty and then not client.has_live_process)
			assert ("first cleanup failure retained", attached runner.outcome as info and then info.is_failure and then
				attached info.error as failure and then failure.code.same_string ("codex_termination_error"))
			assert ("failed stop denies publication", attached hook_status as status and then status.same_string ("0"))
		end

	test_cancel_before_pending_recovery
			-- A cancelled attempt and a graceful stop must both preserve a
			-- pending journal. A later eligible attempt may consume it once.
		local
			runner: SYM_TEST_TIMED_RUNNER
		do
			create runner.make
			run_test_peer (runner, "hook-prepare")
			assert ("both cleanups and one eligible handoff", attached hook_status as status and then status.same_string ("001"))
			assert ("eligible attempt recovered", attached runner.outcome as info and then info.is_success)
		end

	test_stall_during_event_delivery
			-- A callback takes longer than the peer's three-second timer.
			-- The child must be stopped before it can touch the workspace.
		local
			runner: SYM_TEST_TIMED_RUNNER
			events: ARRAYED_LIST [STRING_32]
		do
			across <<"busy-init", "busy-session", "busy-message", "turn-timeout">> as mode loop
				create runner.make
				create events.make (4)
				callback_delayed := False
				runner.set_event_handler (agent observe_busy_peer (?, runner, mode.item, events))
				run_test_peer (runner, mode.item)
				assert ("observer blocked, no late write: " + mode.item, callback_delayed and not resumed)
				assert ("timeout, no handoff: " + mode.item, attached runner.outcome as info and then
					info.should_retry and then info.final_answer = Void and then attached info.error as failure and then
					failure.code.same_string (if mode.item.same_string ("turn-timeout") then "codex_timeout" else "codex_stall_timeout" end))
				assert ("startup notification delivered", events.first.same_string ("notification"))
				if not mode.item.same_string ("busy-init") then
					assert ("events drained in order", events.count = (if mode.item.same_string ("busy-message") then 4 else 3 end)
						and then events [2].same_string ("session_started") and then events.last.same_string ("turn_ended_with_error"))
					assert ("read error delivered only after exit", not alive_at_diagnostic)
				end
			end
		end

	test_event_dispatch_backpressure
			-- Stop reading on saturation, retain the first rejected event
			-- and drain the queue despite one observer exception.
		local
			runner: SYM_TEST_TIMED_RUNNER
		do
			create runner.make
			progress_count := 0
			progress_ordered := True
			runner.set_event_handler (agent observe_backlog)
			run_test_peer (runner, "backlog")
			assert ("backlog causes retry", attached runner.outcome as info and then info.should_retry and then
				attached info.error as failure and then failure.code.same_string ("codex_event_backlog"))
			assert ("bounded drain, in order", progress_ordered and then progress_count = {SYM_AGENT_EVENT_DISPATCHER}.capacity + 1)
			assert ("no late workspace write", not resumed)
		end

feature {NONE} -- Timed app-server fixture

	callback_delayed, progress_ordered: BOOLEAN

	progress_count: INTEGER

	observer_ready: detachable RAW_FILE

	observe_backlog (a_event: SYM_AGENT_EVENT)
		do
			if a_event.event.same_string ("session_started") and then attached observer_ready as marker then
				marker.open_write
				marker.close
				execution_environment.sleep (3_500_000_000)
			elseif attached a_event.message as method and then method.is_integer then
				progress_count := progress_count + 1
				progress_ordered := progress_ordered and then method.to_integer = progress_count
				if progress_count = 1 then
					(create {DEVELOPER_EXCEPTION}).raise
				end
			end
		end

	observe_busy_peer (a_event: SYM_AGENT_EVENT; a_runner: SYM_AGENT_RUNNER; a_mode: STRING_8; a_events: ARRAYED_LIST [STRING_32])
		do
			a_events.extend (a_event.event)
			if a_event.event.same_string ("turn_ended_with_error") then
				alive_at_diagnostic := attached a_runner.client as client and then client.has_live_process
			end
			if (a_mode.same_string ("busy-init") and a_event.event.same_string ("notification")) or else
				(a_mode.same_string ("busy-session") and a_event.event.same_string ("session_started")) or else
				(a_mode.same_string ("busy-message") and then attached a_event.message as method and then method.same_string ("heartbeat")) or else
				(a_mode.same_string ("turn-timeout") and a_event.event.same_string ("turn_ended_with_error"))
			then
				callback_delayed := True
				execution_environment.sleep (3_500_000_000)
			end
		end

	hook_status: detachable STRING_8

	hook_cancelled: BOOLEAN

	cancel_at_hook (a_event: SYM_AGENT_EVENT; a_runner: SYM_AGENT_RUNNER)
		do
			if a_event.event.same_string ("workspace_hook_started") and then
				attached a_event.message as detail and then detail.has_substring ("after_run")
			then
				a_runner.cancel
				hook_cancelled := True
			end
		end

	prepare_stopped: BOOLEAN

	revoke_prepare (a_event: SYM_AGENT_EVENT; a_runner: SYM_AGENT_RUNNER; a_stop: BOOLEAN; a_phase: STRING_32)
		do
			if a_event.event.same_string ("workspace_hook_started") and then
				attached a_event.message as detail and then detail.has_substring (a_phase)
			then
				if a_stop then prepare_stopped := True else a_runner.cancel end
			end
		end

	check_revoked_preparation (a_issue: SYM_ISSUE; a_workflow: SYM_WORKFLOW; a_config: SYM_CONFIG; a_tracker: SYM_MEMORY_TRACKER)
		local
			manager: SYM_WORKSPACE_MANAGER
			runner: SYM_TEST_TIMED_RUNNER
			pending, published, marker: RAW_FILE
			directory: DIRECTORY
		do
			create marker.make_with_path (a_config.workspace_root.extended ("created"))
			create directory.make_with_path (a_config.workspace_root.extended (a_issue.identifier))
			across <<False, True>> as stop loop
				create runner.make
				prepare_stopped := False
				runner.set_stop_check (agent: BOOLEAN do Result := prepare_stopped end)
				runner.set_event_handler (agent revoke_prepare (?, runner, stop.item, "after_create"))
				runner.run (a_issue, Void, a_workflow, a_config, create {SYM_TRACKER_GATEWAY}.make (a_tracker))
				assert ("creation stopped before launch and workspace removed", not marker.exists and not directory.exists)
				assert ("cancelled creation without retry", runner.client = Void and then attached runner.outcome as info and then
					not info.should_retry and then attached info.error as failure and then failure.code.same_string ("agent_cancelled"))
			end
			create manager.make
			manager.create_for_issue (a_issue.identifier, a_config)
			assert ("eligible creation still runs", marker.exists)
			marker.delete
			check attached manager.workspace as workspace then
				create pending.make_with_path (workspace.path.extended ("pending"))
				create published.make_with_path (workspace.path.extended ("published"))
				pending.open_write
				pending.close
				across <<False, True>> as stop loop
					create runner.make
					prepare_stopped := False
					runner.set_stop_check (agent: BOOLEAN do Result := prepare_stopped end)
					runner.set_event_handler (agent revoke_prepare (?, runner, stop.item, "before_run"))
					runner.run (a_issue, Void, a_workflow, a_config, create {SYM_TRACKER_GATEWAY}.make (a_tracker))
					assert ("no recovery on revocation", pending.exists and not published.exists)
					assert ("cancelled without launch or retry", runner.client = Void and then attached runner.outcome as info and then
						not info.should_retry and then attached info.error as failure and then failure.code.same_string ("agent_cancelled"))
				end
			end
		end

	diagnostic_count: INTEGER

	diagnostic_has_pid, alive_at_diagnostic, resumed: BOOLEAN

	observe_stall (a_event: SYM_AGENT_EVENT; a_runner: SYM_AGENT_RUNNER)
		do
			if (a_event.event.same_string ("turn_ended_with_error") or a_event.event.same_string ("startup_failed"))
				and then attached a_event.message as detail and then detail.same_string ("codex stall timeout")
			then
				diagnostic_count := diagnostic_count + 1
				diagnostic_has_pid := attached a_event.codex_app_server_pid as pid and then not pid.is_empty
				alive_at_diagnostic := attached a_runner.client as client and then client.has_live_process
				execution_environment.sleep (2_000_000_000)
			end
		end

	delayed_handshake: BOOLEAN

	delay_handshake_event (a_event: SYM_AGENT_EVENT)
		do
			if attached a_event.message as method and then method.same_string ("ready-for-init") then
				delayed_handshake := True
				execution_environment.sleep (2_000_000_000)
			end
		end

	run_test_peer (a_runner: SYM_TEST_TIMED_RUNNER; a_mode: STRING_8)
			-- Use a real child and an isolated workspace with no remote tracker.
		local
			file, script, workflow_file: RAW_FILE
			hooks: JSON_OBJECT
			hash: SYM_HASH
			folder: DIRECTORY
			root, workspace, codex, settings: JSON_OBJECT
			workflow: SYM_WORKFLOW
			config: SYM_CONFIG
			tracker: SYM_MEMORY_TRACKER
			issue: SYM_ISSUE
			manager: SYM_WORKSPACE_MANAGER
		do
			create file.make_open_temporary
			file.close
			create folder.make_with_path (file.path.absolute_path.appended_with_extension ("peer"))
			folder.create_dir
			file.delete
			create script.make_with_path (folder.path.extended ("peer.sh"))
			script.open_write
			script.put_string (peer_script)
			script.close
			root := base_memory_config
			create workspace.make_empty
			workspace.put_string (folder.path.name, "root")
			root.put (workspace, "workspace")
			create codex.make_empty
			codex.put_string ("bash ../peer.sh " + a_mode, "command")
			codex.put_integer (1_500, "stall_timeout_ms")
			codex.put_integer (if a_mode.same_string ("turn-timeout") then 900 else 8_000 end, "turn_timeout_ms")
			root.put (codex, "codex")
			create settings.make_empty
			settings.put_integer (if a_mode.same_string ("hook-renamed") then 2 else 1 end, "max_turns")
			root.put (settings, "agent")
			create workflow_file.make_with_path (folder.path.extended ("WORKFLOW.md"))
			if a_mode.starts_with ("hook-") then
				hook_status := Void
				hook_cancelled := False
				create hooks.make_empty
				if {PLATFORM}.is_windows then
					hooks.put_string ("[IO.File]::AppendAllText((Join-Path $PWD 'status'), $env:SYMPHONY_RUN_SUCCEEDED)", "after_run")
				else
					hooks.put_string ("printf %"%%s%" %"$SYMPHONY_RUN_SUCCEEDED%" >> status", "after_run")
				end
				if a_mode.same_string ("hook-prepare") then
					if {PLATFORM}.is_windows then
						hooks.put_string ("Set-Content -LiteralPath ../created -Value ready", "after_create")
						hooks.put_string ("if ($env:SYMPHONY_RUN_SUCCEEDED -ne '0') {exit 1}; Move-Item pending published -ErrorAction Stop", "before_run")
					else
						hooks.put_string (": > ../created", "after_create")
						hooks.put_string ("[ %"$SYMPHONY_RUN_SUCCEEDED%" = 0 ] && mv pending published", "before_run")
					end
				end
				root.put (hooks, "hooks")
				workflow_file.open_write
				workflow_file.put_string ("prompt")
				workflow_file.close
			end
			create hash
			create workflow.make (root, "prompt", workflow_file.path, hash.sha_256_hex ("prompt"))
			create config.make (workflow)
			create issue.make ("test", "TIME-1", "Timed peer", "Todo")
			create tracker.make
			tracker.put (issue)
			if a_mode.same_string ("hook-renamed") then
				tracker.put (create {SYM_ISSUE}.make ("test", "TIME-2", "Renamed", "Todo"))
			end
			if a_mode.same_string ("hook-prepare") then
				check_revoked_preparation (issue, workflow, config, tracker)
			end
			create observer_ready.make_with_path (folder.path.extended (issue.identifier).extended ("observer-ready"))
			a_runner.set_stall_timer (create {SYM_CODEX_STALL_TIMER}.make (config.stall_timeout_ms))
			a_runner.run (issue, Void, workflow, config, create {SYM_TRACKER_GATEWAY}.make (tracker))
			observer_ready := Void
			create file.make_with_path (folder.path.extended (issue.identifier).extended ("late-write"))
			resumed := file.exists
			if a_mode.same_string ("hook-prepare") then
				create file.make_with_path (folder.path.extended (issue.identifier).extended ("published"))
				assert ("pending journal recovered", file.exists)
			end
			if a_mode.starts_with ("hook-") then
				create file.make_with_path (folder.path.extended (issue.identifier).extended ("status"))
				if file.exists then
					file.open_read
					file.read_stream (file.count)
					hook_status := file.last_string.twin
					file.close
				end
				workflow_file.delete
			end
			assert ("peer stopped before fixture cleanup",
				not attached a_runner.client as active or else not active.has_live_process)
			create manager.make
			manager.remove_for_issue (issue.identifier, config)
			assert ("peer workspace removed", manager.error = Void)
			delete_peer_script (script)
			folder.delete
		end

	delete_peer_script (a_script: RAW_FILE)
			-- A Windows reader can still deny deletion briefly after the peer
			-- exits. Retry only the unlink, never the run or its assertions.
		require
			closed: a_script.is_closed
		local
			attempts: INTEGER
		do
			if attempts > 0 then execution_environment.sleep (50_000_000) end
			a_script.delete
		ensure
			removed: not a_script.exists
		rescue
			if {PLATFORM}.is_windows and then attempts < 10 and then
				attached {EXCEPTION_MANAGER}.last_exception as failure and then
				attached {OPERATING_SYSTEM_FAILURE} failure.original
			then
				attempts := attempts + 1
				retry
			end
		end

	peer_script: STRING_8 = "[
		set -eu
		resume_after_stall() {
		  IFS= read -r -t 3 unexpected || :
		  : > late-write
		}
		while IFS= read -r line; do
		  case "$line" in
		    *'"method":"initialize"'*)
		      echo '{"method":"ready-for-init","params":{}}'
		      if [[ $1 == busy-init ]]; then resume_after_stall; fi
		      echo '{"id":1,"result":{}}' ;;
		    *'"method":"thread/start"'*)
		      if [[ $1 == id-* ]]; then
		        thread='t\uFFFD'
		        if [[ $1 == id-bad-thread ]]; then thread='t\uD800'; fi
		        printf '{"id":2,"result":{"thread":{"id":"%s"}}}\n' "$thread"
		        continue
		      fi
		      if [[ $1 == silent-start ]]; then resume_after_stall; fi
		      echo '{"id":2,"result":{"thread":{"id":"offline"}}}' ;;
		    *'"method":"turn/start"'*)
		      if [[ $1 == id-* ]]; then
		        echo '{"id":3.00000000000000000001,"error":{"code":-1}}'
		        turn='r\uFFFD'
		        if [[ $1 == id-bad-turn ]]; then turn='r\uDC00'; fi
		        printf '{"id":3,"result":{"turn":{"id":"%s"}}}\n' "$turn"
		        printf '%s\n' \
		          '{"method":"turn/failed","params":{"threadId":"t\uFFFD","turnId":"r\uD800"}}' \
		          '{"method":"turn/completed","params":{"threadId":"t\uD800","turn":{"id":"r\uFFFD","status":"completed"}}}' \
		          '{"method":"turn/completed","params":{"threadId":"t\uFFFD","turn":{"id":"r\uDC00","status":"completed"}}}' \
		          '{"method":"item/completed","params":{"threadId":"t\uFFFD","turnId":"r\uFFFD","item":{"type":"agentMessage","text":"ok\uD800\uD83D\uDE80"}}}' \
		          '{"method":"item/completed","params":{"threadId":"t\uD800","turnId":"r\uFFFD","item":{"type":"agentMessage","text":"wrong thread"}}}' \
		          '{"method":"item/completed","params":{"threadId":"t\uFFFD","turnId":"r\uDC00","item":{"type":"agentMessage","text":"wrong turn"}}}' \
		          '{"method":"turn/completed","params":{"threadId":"t\uFFFD","turn":{"id":"r\uFFFD","status":"completed"}}}'
		        continue
		      fi
		      echo '{"id":3,"result":{"turn":{"id":"one"}}}'
		      if [[ $1 == hook-renamed || $1 == hook-write ]]; then
		        echo '{"method":"item/completed","params":{"threadId":"offline","turnId":"one","item":{"type":"agentMessage","text":"old workspace"}}}'
		      fi
		      if [[ $1 == busy-message ]]; then echo '{"method":"heartbeat","params":{}}'; fi
		      if [[ $1 == backlog ]]; then
		        while [[ ! -f observer-ready ]]; do sleep .01; done
		        for i in {1..1200}; do echo '{"method":"'"$i"'","params":{}}'; done
		      fi
		      if [[ $1 == silent || $1 == busy-* || $1 == turn-timeout || $1 == backlog ]]; then resume_after_stall; fi
		      echo '{"method":"turn/completed","params":{"threadId":"offline","turn":{"id":"one","status":"completed"}}}' ;;
		  esac
		done
	]"

feature -- Turn answers

	test_turn_answer_selection
		local
			answer: SYM_TURN_ANSWER
			notification, params, item, moderation, display: JSON_OBJECT
			folder, replacement: STRING_8
			runner: SYM_TEST_TIMED_RUNNER
		do
				-- U+FFFD is a valid ID character. A malformed surrogate in an
				-- unrelated item or terminal event must never resolve to that ID.
			create runner.make
			run_test_peer (runner, "id-valid")
			assert ("only exact IDs match, display text retains replacement fallback",
				attached runner.outcome as valid and then valid.is_success and then
				attached valid.final_answer as body_text and then body_text.same_string ({STRING_32} "ok%/65533/%/128640/"))
			across <<"id-bad-thread", "id-bad-turn">> as mode loop
				create runner.make
				run_test_peer (runner, mode.item)
				assert ("malformed acknowledgement rejected", attached runner.outcome as failed and then
					failed.is_failure and then failed.turn_count = 0 and then failed.final_answer = Void and then
					attached failed.error as failure and then failure.code.same_string ("codex_protocol_error"))
			end

			create answer.make ("main", "second")
			create notification.make_empty
			create params.make_empty
			create item.make_empty
			notification.put (params, "params")
			params.put_string ("main", "threadId")
			params.put_string ("second", "turnId")
			params.put (item, "item")
			item.put_string ("agentMessage", "type")
			item.put_string ("legacy", "text")
			answer.record_item (notification)
			assert ("legacy message accepted", attached answer.text as legacy and then legacy.same_string ("legacy"))
			item.put_string ("final_answer", "phase")
			item.replace_with_string ("result", "text")
			answer.record_item (notification)

			item.replace_with_string ("unrelated", "text")
			params.replace_with_string ("helper", "threadId")
			answer.record_item (notification)
			params.replace_with_string ("main", "threadId")
			params.replace_with_string ("first", "turnId")
			answer.record_item (notification)
			params.replace_with_string ("second", "turnId")
			item.replace_with_string ("commandExecution", "type")
			answer.record_item (notification)
			item.replace_with_string ("agentMessage", "type")
			item.put_string ("async", "delivery")
			answer.record_item (notification)
			item.replace (Void, "delivery")
			item.replace_with_string ("commentary", "phase")
			answer.record_item (notification)
			item.replace (Void, "phase")
			answer.record_item (notification)
			assert ("only active final answer retained", attached answer.text as text and then text.same_string ("result"))

			create moderation.make_empty
			create display.make_empty
			display.put_string ("hide", "mode")
			moderation.put (display, "display")
			item.put (moderation, "moderation")
			item.replace_with_string ("final_answer", "phase")
			answer.record_item (notification)
			assert ("hidden answer invalidates previous text", answer.text = Void)

				-- Exercise both wire encodings through the app-server JSON reader.
			folder := "%/240/%/159/%/147/%/129/"
			replacement := "%/239/%/191/%/189/"
			if attached json.parsed_object ("{%"type%":%"agentMessage%",%"phase%":%"final_answer%",%"text%":%"" +
				folder + "|\ud83d\udcc1|\udc00|\ud800%"}") as wire_item
			then
				params.replace (wire_item, "item")
				answer.record_item (notification)
				assert ("direct and escaped supplementary characters yield identical UTF-8", attached answer.text as body and then
					{UTF_CONVERTER}.utf_32_string_to_utf_8_string_8 (body).same_string (
						folder + "|" + folder + "|" + replacement + "|" + replacement))
			else
				assert ("valid wire item", False)
			end

			create answer.make ("main", "second")
			record_wire_item (answer, "%"ph\u0061se%":%"commentary%"")
			assert ("escaped phase is not a legacy answer", answer.text = Void)
			record_wire_item (answer, "%"d\u0065livery%":%"async%"")
			assert ("escaped asynchronous delivery ignored", answer.text = Void)
			record_wire_item (answer, "%"ph\u0061se%":%"final_answer%", %"moderation%":{%"display%":{%"m\u006fde%":%"show%"}}")
			assert ("escaped visible answer accepted", attached answer.text as shown and then shown.same_string ("result"))
			record_wire_item (answer, "%"phase%":%"final_answer%", %"mo\u0064eration%":{%"displ\u0061y%":{%"mode%":%"hide%"}}")
			assert ("hidden final invalidates visible answer", answer.text = Void)
			record_wire_item (answer, "%"phase%":%"final_answer%", %"moderation%":{%"display%":%"hide%"}")
			assert ("malformed display withheld", answer.text = Void)
			record_wire_item (answer, "%"phase%":%"final_answer%", %"moderation%":false")
			assert ("malformed moderation withheld", answer.text = Void)
			assert ("nested keys normalize independently and string values retain wire bytes",
				attached json.parsed_object ("{%"phase%":{%"ph\u0061se%":%"ph\u0061se%"}}") as outer and then
				attached json.object (outer, "phase") as inner and then
				attached {JSON_STRING} inner.item ("phase") as field and then field.item.same_string ("ph\u0061se"))
			assert ("aliased keys rejected across nested objects",
				json.parsed_object ("{%"phase%":null,%"item%":{%"phase%":null},%"ph\u0061se%":%"commentary%"}") = Void)
			assert ("repeated keys rejected", json.parsed_object ("{%"phase%":null,%"phase%":%"commentary%"}") = Void)
			record_wire_item (answer, "%"phase%":%"final_answer%", %"moderation%":null")
			assert ("subsequent visible answer accepted", attached answer.text as later and then later.same_string ("result"))
		end

feature -- Workspace lifecycle tests

	test_reset_incomplete_workspace_with_read_only_git_object
		local
			temporary, marker, git_object, initialized: PLAIN_TEXT_FILE
			workspaces, issue_dir: DIRECTORY
			root, workspace, hooks: JSON_OBJECT
			workflow: SYM_WORKFLOW
			config: SYM_CONFIG
			manager: SYM_WORKSPACE_MANAGER
		do
			create temporary.make_open_temporary
			temporary.close
			create workspaces.make_with_path (temporary.path.absolute_path.appended_with_extension ("workspaces"))
			create issue_dir.make_with_path (workspaces.path.extended ("RESET-1"))
			create git_object.make_with_path (issue_dir.path.extended ("repository").extended (".git").extended ("objects").extended ("ab").extended ("cdef"))
			{FILE_UTILITIES}.create_directory_path (git_object.path.parent)
			temporary.delete
			git_object.open_write
			git_object.put_string ("old object")
			git_object.close
			git_object.change_mode (0x100) -- Owner read permission only (0400).
			assert ("object has no owner write bit", git_object.protection.bit_and (0x80) = 0)
			create marker.make_with_path (issue_dir.path.extended (".symphony-incomplete"))
			marker.open_write
			marker.close

			root := base_memory_config
			create workspace.make_empty
			workspace.put_string (workspaces.path.name, "root")
			root.put (workspace, "workspace")
			create hooks.make_empty
			hooks.put_string ("echo initialized > initialized.txt", "after_create")
			root.put (hooks, "hooks")
			create workflow.make (root, "prompt", workspaces.path.extended ("WORKFLOW.md"), "reset-workspace")
			create config.make (workflow)
			create manager.make
			manager.create_for_issue ("RESET-1", config)
			if attached manager.error as failure then assert (failure.out, False) end
			assert ("incomplete workspace recreated", manager.is_success and then attached manager.workspace as fresh and then fresh.created_now)
			assert ("old object and marker gone", not git_object.exists and not marker.exists)
			create initialized.make_with_path (issue_dir.path.extended ("initialized.txt"))
			assert ("after_create ran in fresh workspace", initialized.exists)
			manager.remove_for_issue ("RESET-1", config)
			assert ("terminal workspace removed", manager.error = Void and not issue_dir.exists)
			workspaces.delete
		end

feature -- Observability tests

	test_rescued_exception_logging
		local
			logger: SYM_LOGGER
			writer: WORKER_THREAD
			directory: DIRECTORY
			sink: RAW_FILE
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
				-- The path becomes writable again. Neither a worker nor the
				-- main thread should reopen a failed sink on subsequent events.
			create directory.make_with_path (log_file.path)
			directory.create_dir
			create writer.make (agent logger.info ("worker", "After sink failure", Void))
			writer.launch
			logger.info ("scheduler", "After sink failure", Void)
			writer.join
			create sink.make_with_path (log_file.path.extended ("child.log"))
			assert ("failed sink stays disabled across threads", logger.file_sink_failed and not sink.exists)
			directory.delete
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
			fields: JSON_OBJECT
			label: STRING_32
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
			label := {STRING_32} "%/128640/ feature"
			create fields.make_empty
			fields.put (json.encoded_string (label), "label")
			logger.error_with_fields ("test_unicode", message, create {SYM_LOG_CONTEXT}.make_with_values (Void, Void, label), fields)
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
			assert ("diagnostic context and fields preserve Unicode", attached json.parsed_object (line) as record and then
				attached json.string (record, "session_id") as session and then session.same_string (label) and then
				attached json.object (record, "fields") as data and then
				attached json.string (data, "label") as value and then value.same_string (label))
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

	test_concurrency_limits_by_state
		local
			root, settings, limits: JSON_OBJECT
			config: SYM_CONFIG
			path: PATH
		do
			root := base_memory_config
			create settings.make_empty
			create limits.make_empty
			limits.put_integer (2, "Open")
			limits.put_integer (1, "review")
			settings.put_integer (5, "max_concurrent_agents")
			settings.put (limits, "max_concurrent_agents_by_state")
			root.put (settings, "agent")
			create path.make_from_string ("WORKFLOW.md")
			create config.make (create {SYM_WORKFLOW}.make (root, "prompt", path.absolute_path, "limits"))
			assert ("valid state limits", config.is_valid)
			assert ("configured state", config.state_limit (" open ") = 2)
			assert ("global fallback", config.state_limit ("other") = 5)
			assert ("independent state", config.state_limit ("REVIEW") = 1)
			assert ("repeat lookup", config.state_limit ("Open") = 2)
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

			config.tracker_provider.replace ({SYM_JSON}.encoded_string ("examples/issues.json"), "path")
			tracker.validate_config (config)
			tracker.fetch_issues_by_states (states)
			assert ("snapshot available", not tracker.last_issues.is_empty)
			config.tracker_provider.replace ({SYM_JSON}.encoded_string (""), "path")
			tracker.validate_config (config)
			assert ("rejected source invalidates snapshot", tracker.last_error /= Void and then
				tracker.source_path.is_empty and then tracker.last_issues.is_empty)
			tracker.fetch_issues_by_states (states)
			assert ("no read of previous source", tracker.last_error /= Void and tracker.last_issues.is_empty)
			config.tracker_provider.replace ({SYM_JSON}.encoded_string ("examples/issues.json%Uignored"), "path")
			tracker.validate_config (config)
			assert ("native path cannot truncate at NUL", tracker.last_error /= Void and tracker.source_path.is_empty)
			config.tracker_provider.replace ({SYM_JSON}.encoded_string ("examples/issues.json"), "path")
			tracker.validate_config (config)
			tracker.fetch_issues_by_states (states)
			assert ("new validation enables fresh read", tracker.last_error = Void and not tracker.last_issues.is_empty)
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
			runner: SYM_TEST_TIMED_RUNNER
			config: SYM_CONFIG
			path: PATH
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

			create runner.make
			create path.make_from_string ("WORKFLOW.md")
			create config.make (create {SYM_WORKFLOW}.make (base_memory_config, "prompt", path.absolute_path, "test"))
			config.required_labels.extend ({STRING_32} "%/128640/ feature")
			issue.set_labels (<<{STRING_32} "%/9733/ changed">>)
			assert ("routing diagnostic decodes both UTF-8 arrays", runner.routability_message (issue, config).has_substring (
				{STRING_32} "labels=[%"%/9733/ changed%"], required_labels=[%"%/128640/ feature%"]"))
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

	record_wire_item (a_answer: SYM_TURN_ANSWER; a_metadata: STRING_8)
		do
			if attached json.parsed_object ("{%"params%":{%"threadId%":%"main%",%"turnId%":%"second%",%"item%":{" +
				"%"type%":%"agentMessage%",%"text%":%"result%"," + a_metadata + "}}}") as notification
			then
				a_answer.record_item (notification)
			else
				assert ("valid wire notification", False)
			end
		end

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
