note
	description: "Version-aware Codex app-server JSONL client implementing the Symphony session contract."

class
	SYM_APP_SERVER_CLIENT

create
	make,
	make_with_logger

feature {NONE} -- Initialization

	make
		do
			make_with_logger ({SYM_LOGGER}.default_logger)
		ensure
			thread_not_started: thread_id.is_empty
			turn_not_started: turn_id.is_empty
			session_not_started: session_id.is_empty
			no_completed_turns: turn_count = 0
			no_error: last_error = Void
			no_event: last_event = Void
			not_started: not is_started
			no_live_process: not has_live_process
		end

	make_with_logger (a_logger: SYM_LOGGER)
		do
			create transport.make_with_logger (a_logger)
			create thread_id.make_empty
			create turn_id.make_empty
			create session_id.make_empty
		ensure
			thread_not_started: thread_id.is_empty
			turn_not_started: turn_id.is_empty
			session_not_started: session_id.is_empty
			no_completed_turns: turn_count = 0
			no_error: last_error = Void
			no_event: last_event = Void
			not_started: not is_started
			no_live_process: not has_live_process
		end

feature -- Session state

	thread_id: STRING_32

	turn_id: STRING_32

	session_id: STRING_32

	turn_count: INTEGER

	final_answer: detachable STRING_32
			-- Answer from the last successful turn, kept separate from log events.

	last_error: detachable SYM_ERROR

	last_event: detachable SYM_AGENT_EVENT

	event_handler: detachable PROCEDURE [SYM_AGENT_EVENT]

	is_started: BOOLEAN
		do
			Result := not thread_id.is_empty and transport.is_running
		ensure
			started_has_thread: Result implies not thread_id.is_empty
		end

	has_live_process: BOOLEAN
			-- Does this client still own an app-server process that has not exited?
		do
			Result := transport.has_live_processes
		end

	set_event_handler (a_handler: detachable PROCEDURE [SYM_AGENT_EVENT])
		do
			event_handler := a_handler
		ensure
			handler_set: event_handler = a_handler
		end

feature {SYM_AGENT_RUNNER} -- Worker control

	has_pending_cleanup: BOOLEAN
			-- The owner must release handles even after the last process exits.
		do
			Result := transport.has_pending_cleanup
		end

	request_cancel
			-- Do not reset the worker's session state on the cancelling thread.
		do
			transport.request_cancel
		end

	set_stop_check (a_check: detachable FUNCTION [BOOLEAN])
		do
			transport.set_stop_check (a_check)
		end

	set_stall_timer (a_timer: SYM_CODEX_STALL_TIMER)
		do
			transport.set_stall_timer (a_timer)
		end

	start_event_delivery (a_logger: SYM_LOGGER)
			-- Start the observer before creating a child. A failed launch
			-- must never fall back to blocking inline protocol callbacks.
		local
			observer: SYM_AGENT_EVENT_DISPATCHER
		do
			create observer.make (a_logger)
			observer.launch
			if not observer.is_last_launch_successful then
				(create {DEVELOPER_EXCEPTION}).raise
			end
			dispatcher := observer
		ensure
			observer_available: dispatcher /= Void
		end

	finish_event_delivery
			-- The runner has confirmed exit and released its stop lock.
			-- Drain in order before workspace hooks can use the same observer.
		require
			transport_released: not has_pending_cleanup
		do
			if attached dispatcher as observer then
				observer.finish
				dispatcher := Void
				if attached overflow_event as rejected then
					overflow_event := Void
					observer.notify (rejected.handler, rejected.event)
				end
			end
			if attached pending_read_error as event and then not has_live_process then
				pending_read_error := Void
				deliver (event)
			end
		ensure
			observer_released: dispatcher = Void
			backlog_released: overflow_event = Void
		end

feature -- Lifecycle

	start_session (a_workspace: SYM_WORKSPACE; a_config: SYM_CONFIG; a_secret_names: ITERABLE [STRING_32])
		require
			idle: not has_live_process
			valid_config: a_config.is_valid
		local
			request, params, capabilities, client_info: JSON_OBJECT
		do
			last_error := Void
			final_answer := Void
			pending_read_error := Void
			transport.start (a_config.codex_command, a_workspace.path, a_config.workspace_root, a_secret_names)
			if attached transport.last_error as e then
				fail ("startup_failed", e)
			else
				create request.make_empty
				request.put_string ("initialize", "method")
				request.put_integer (1, "id")
				create params.make_empty
				create capabilities.make_empty
				capabilities.put_boolean (True, "experimentalApi")
				params.put (capabilities, "capabilities")
				create client_info.make_empty
				client_info.put_string ("symphony_eiffel", "name")
				client_info.put_string ("Symphony Eiffel", "title")
				client_info.put_string ("0.1.0", "version")
				params.put (client_info, "clientInfo")
				request.put (params, "params")
				send_request (request)
				if last_error = Void then wait_response (1, a_config.read_timeout_ms) end
				if last_error = Void then send_initialized end
				if last_error = Void then start_thread (a_workspace, a_config) end
			end
		ensure
			thread_started_or_error: last_error /= Void or else not thread_id.is_empty
			turn_count_unchanged: turn_count = old turn_count
		end

	stop_session
		do
			last_error := Void
			transport.stop
			if attached transport.last_error as termination_error then
				last_error := termination_error
			else
				thread_id.wipe_out
				turn_id.wipe_out
				session_id.wipe_out
			end
		ensure
			stopped_or_error: last_error /= Void or else
				(not has_pending_cleanup and thread_id.is_empty and turn_id.is_empty and session_id.is_empty)
			turn_count_preserved: turn_count = old turn_count
		rescue
			create last_error.make ("codex_termination_error",
				"Unexpected failure while stopping app-server session")
		end

feature -- Turns

	run_turn (a_prompt: READABLE_STRING_GENERAL; a_issue: SYM_ISSUE; a_workspace: SYM_WORKSPACE; a_config: SYM_CONFIG)
		require
			valid_issue: a_issue.is_core_valid
			valid_config: a_config.is_valid
			workspace_is_direct_child: a_workspace.path.parent.canonical_path.is_equal (
				a_config.workspace_root.canonical_path)
		local
			request, params, input_item: JSON_OBJECT
			input: JSON_ARRAY
		do
			last_error := Void
			final_answer := Void
			if not is_started then
				create last_error.make ("codex_session_error", "Cannot start a turn before the session handshake")
			else
				create request.make_empty
				request.put_string ("turn/start", "method")
				request.put_integer (3, "id")
				create params.make_empty
				params.put (json.encoded_string (thread_id), "threadId")
				create input.make_empty
				create input_item.make_empty
				input_item.put_string ("text", "type")
				input_item.put (json.encoded_string (a_prompt), "text")
				input.extend (input_item)
				params.put (input, "input")
				params.put (json.encoded_string (a_workspace.path.canonical_path.name), "cwd")
				params.put (json.encoded_string (a_issue.identifier + ": " + a_issue.title), "title")
				params.put (json.cloned (a_config.approval_policy), "approvalPolicy")
				if attached a_config.turn_sandbox_policy as policy then
					params.put (sandbox_policy_for (policy, a_workspace.path), "sandboxPolicy")
				end
				request.put (params, "params")
				send_request (request)
				if last_error = Void then wait_turn_start (a_config.read_timeout_ms) end
				if last_error = Void then
					turn_count := turn_count + 1
					emit ("session_started", session_id)
					if last_error = Void then stream_turn (a_config) end
				end
			end
		ensure
			turn_count_monotonic: turn_count >= old turn_count
			at_most_one_turn_started: turn_count <= old turn_count + 1
			started_turn_has_identity: turn_count > old turn_count implies
				(not turn_id.is_empty and then session_id.same_string (thread_id + "-" + turn_id))
			success_acknowledged: last_error = Void implies turn_count = old turn_count + 1
			no_stale_answer: turn_count = old turn_count implies final_answer = Void
		end

feature {NONE} -- Handshake

	send_request (a_request: JSON_OBJECT)
			-- Start the response window at each outgoing request. Handling a
			-- buffered response to an earlier request may have taken arbitrarily long.
		do
			transport.begin_activity_window
			send_session_message (a_request)
		end

	send_session_message (a_message: JSON_OBJECT)
			-- A subsequent read or send resets the transport's error. Even a
			-- buffered reply must not authorize progress after a failed write.
		require
			no_prior_error: last_error = Void
		do
			transport.send (a_message)
			last_error := transport.last_error
		ensure
			write_result_preserved: last_error = transport.last_error
		end

	send_initialized
		local
			n, p: JSON_OBJECT
		do
			create n.make_empty
			n.put_string ("initialized", "method")
			create p.make_empty
			n.put (p, "params")
			send_session_message (n)
		end

	start_thread (a_workspace: SYM_WORKSPACE; a_config: SYM_CONFIG)
		local
			request, params: JSON_OBJECT
		do
			create request.make_empty
			request.put_string ("thread/start", "method")
			request.put_integer (2, "id")
			create params.make_empty
			params.put (json.encoded_string (a_workspace.path.canonical_path.name), "cwd")
			params.put (json.cloned (a_config.approval_policy), "approvalPolicy")
			params.put (json.cloned (a_config.thread_sandbox), "sandbox")
			params.put_string ("symphony_eiffel", "serviceName")
			request.put (params, "params")
			send_request (request)
			if last_error = Void then wait_response (2, a_config.read_timeout_ms) end
			if attached last_error as failure then
				report_read_error ("startup_failed", failure)
			elseif attached response as r and then attached json.object (r, "result") as result_object and then
				attached json.object (result_object, "thread") as thread and then attached json.protocol_id (thread, "id") as id and then not id.is_empty
			then
				thread_id := id
			else
				fail ("startup_failed", create {SYM_ERROR}.make ("codex_protocol_error", "thread/start response has no thread.id"))
			end
		end

	wait_turn_start (a_timeout_ms: INTEGER_64)
		require
			thread_started: not thread_id.is_empty
			positive_timeout: a_timeout_ms > 0
		do
			wait_response (3, a_timeout_ms)
			if last_error = Void then
				if attached response as r and then attached json.object (r, "result") as result_object and then
					attached json.object (result_object, "turn") as turn and then attached json.protocol_id (turn, "id") as id and then not id.is_empty
				then
					turn_id := id
					session_id := thread_id + "-" + turn_id
				else
					create last_error.make ("codex_protocol_error", "turn/start response has no turn.id")
				end
			end
		ensure
			acknowledged_or_error: last_error /= Void or else
				(not turn_id.is_empty and then session_id.same_string (thread_id + "-" + turn_id))
		end

	wait_response (a_id: INTEGER_64; a_timeout_ms: INTEGER_64)
		require
			request_sent: last_error = Void
			request_id_valid: a_id > 0
			positive_timeout: a_timeout_ms > 0
		local
			done: BOOLEAN
			started_at_ms, elapsed_ms, remaining_ms: INTEGER_64
		do
			response := Void
			started_at_ms := clock.monotonic_milliseconds
			from until done loop
				elapsed_ms := clock.monotonic_milliseconds - started_at_ms
				if elapsed_ms >= a_timeout_ms then
					create last_error.make ("codex_timeout", "App-server response was not received before the configured timeout")
					done := True
				else
					remaining_ms := a_timeout_ms - elapsed_ms
					transport.next_message_with_absolute_timeout (remaining_ms)
					if attached transport.last_error as e then
						last_error := e
						done := True
					elseif attached transport.last_message as m then
							-- Server requests can reuse the ID of an outstanding client request.
						if not m.has_key ("method") and then message_id (m) = a_id then
							if attached m.item ("error") as response_error then
								-- App-server error objects can contain echoed request data or
								-- provider diagnostics. Keep that untrusted payload out of the
								-- propagated error because worker errors are written to logs.
								create last_error.make ("codex_protocol_error", "App-server returned an error response")
							else
									-- A turn continues streaming after its acknowledgement.
								transport.record_activity
								response := m
							end
							done := True
						else
							handle_async_message (m, Void)
							done := last_error /= Void
						end
					end
				end
			end
		ensure
			reply_or_error: (response /= Void) /= (last_error /= Void)
			reply_matches_request: attached response as reply implies
				not reply.has_key ("method") and then message_id (reply) = a_id
		end

feature {NONE} -- Streaming

	stream_turn (a_config: SYM_CONFIG)
		require
			thread_acknowledged: not thread_id.is_empty
			turn_acknowledged: not turn_id.is_empty
			fresh_answer: final_answer = Void
		local
			done, is_notification: BOOLEAN
			method: detachable STRING_32
			answer: SYM_TURN_ANSWER
		do
			create answer.make (thread_id, turn_id)
			from until done loop
				transport.next_message (a_config.turn_timeout_ms)
				if attached transport.last_error as e then
					last_error := e
					report_read_error ("turn_ended_with_error", e)
					done := True
				elseif attached transport.last_message as m then
					method := json.string (m, "method")
						-- Only notifications may supply an answer or finish a turn.
					is_notification := not m.has_key ("id")
					if is_notification and then attached method as name and then name.same_string ("turn/completed") then
						if is_active_turn_notification (m, name) then
							if turn_completed_successfully (m) then
								final_answer := answer.text
								emit ("turn_completed", Void)
							else
								create last_error.make ("codex_turn_failed", "turn/completed reported a non-completed status")
								emit ("turn_failed", Void)
							end
							done := True
						end
					elseif is_notification and then attached method as name and then
						(name.same_string ("turn/failed") or name.same_string ("turn/cancelled"))
					then
						if is_active_turn_notification (m, name) then
							create last_error.make ("codex_turn_failed", name)
							emit (if name.ends_with ("cancelled") then "turn_cancelled" else "turn_failed" end, Void)
							done := True
						end
					else
						if is_notification and then attached method as name and then name.same_string ("item/completed") then
							answer.record_item (m)
						end
						handle_async_message (m, a_config)
						if last_error /= Void then done := True end
					end
				end
			end
		end

	handle_async_message (a_message: JSON_OBJECT; a_config: detachable SYM_CONFIG)
		local
			method: detachable STRING_32
			is_request: BOOLEAN
		do
			method := json.string (a_message, "method")
			is_request := has_request_id (a_message)
			if attached method as name and then not name.is_empty and then not name.is_whitespace and then
				(not a_message.has_key ("id") or else is_request)
			then
				if is_request then
					transport.record_activity
					handle_request (a_message, name, a_config)
				elseif name.same_string ("thread/tokenUsage/updated") then
					emit_usage (a_message)
				elseif name.has_substring ("rateLimit") or name.has_substring ("rate_limits") then
					emit_rate_limits (a_message)
				else
					transport.record_activity
					emit ("notification", name)
				end
			else
				-- Neither an unmatched reply nor an unclassified object is
				-- protocol progress. Keep the payload out of diagnostics.
				emit ("other_message", "Unclassified app-server message")
			end
		end

	handle_request (a_message: JSON_OBJECT; a_method: STRING_32; a_config: detachable SYM_CONFIG)
			-- A request always needs a reply, even if its method resembles telemetry.
		require
			request_has_id: has_request_id (a_message)
			method_present: not a_method.is_empty
		do
			if is_approval_method (a_method) then
				handle_approval (a_message, a_method, a_config)
			elseif a_method.same_string ("item/tool/requestUserInput") or a_method.same_string ("mcpServer/elicitation/request") then
				reply_request_error (a_message, -32_002, "Symphony Eiffel does not provide interactive user input")
				create last_error.make ("codex_input_required", "App-server requested interactive input")
				emit ("turn_input_required", a_method)
			elseif a_method.same_string ("item/permissions/requestApproval") then
				reply_request_error (a_message, -32_002, "Symphony Eiffel does not grant additional runtime permissions")
				create last_error.make ("codex_approval_required", "App-server requested additional permissions")
				emit ("approval_required", a_method)
			elseif a_method.same_string ("item/tool/call") then
				reply_unsupported_tool (a_message)
				if attached transport.last_error as failure then
					fail ("tool_response_failed", failure)
				else
					emit ("unsupported_tool_call", Void)
				end
			else
				reply_request_error (a_message, -32_601, "Unsupported app-server request method")
				create last_error.make ("codex_unsupported_request", "Unsupported app-server request method")
				emit ("unsupported_request", Void)
			end
		end

	handle_approval (a_message: JSON_OBJECT; a_method: STRING_32; a_config: detachable SYM_CONFIG)
		local
			decision, event: STRING_8
			legacy: BOOLEAN
		do
			legacy := a_method.same_string ("execCommandApproval") or else a_method.same_string ("applyPatchApproval")
			if attached a_config as cfg and then attached {JSON_STRING} cfg.approval_policy as p and then p.same_string ("never") then
				decision := if legacy then "approved_for_session" else "acceptForSession" end
				event := "approval_auto_approved"
			elseif attached a_config as cfg and then attached {JSON_OBJECT} cfg.approval_policy as policy and then
				attached json.object (policy, "granular") as granular and then
				not json.boolean (granular, "sandbox_approval", True) and then not json.boolean (granular, "rules", True)
			then
				-- Both command-rule and sandbox prompts are disabled. Deny only this action.
				decision := if legacy then "denied" else "decline" end
				event := "approval_declined"
			else
				decision := if legacy then "abort" else "cancel" end
				event := "approval_required"
				create last_error.make ("codex_approval_required", "Approval requested under non-auto-approve policy")
			end
			reply_decision (a_message, decision)
			if attached transport.last_error as write_error then
				fail ("approval_response_failed", write_error)
			else
				emit (event, a_method)
			end
		end

feature {NONE} -- Responses and telemetry

	reply_decision (a_request: JSON_OBJECT; a_decision: STRING_8)
		local
			r, response_result: JSON_OBJECT
		do
			create r.make_empty
			put_request_id (r, a_request)
			create response_result.make_empty
			response_result.put_string (a_decision, "decision")
			r.put (response_result, "result")
			transport.send (r)
		end

	reply_request_error (a_request: JSON_OBJECT; a_code: INTEGER_64; a_message: READABLE_STRING_GENERAL)
		local
			r, e: JSON_OBJECT
		do
			create r.make_empty
			put_request_id (r, a_request)
			create e.make_empty
			e.put_integer (a_code, "code")
			e.put (json.encoded_string (a_message), "message")
			r.put (e, "error")
			transport.send (r)
		end

	reply_unsupported_tool (a_request: JSON_OBJECT)
		local
			r, response_result, content_item: JSON_OBJECT
			content_items: JSON_ARRAY
		do
			create r.make_empty
			put_request_id (r, a_request)
			create response_result.make_empty
			response_result.put_boolean (False, "success")
			create content_items.make_empty
			create content_item.make_empty
			content_item.put_string ("inputText", "type")
			content_item.put_string ("Unsupported dynamic tool", "text")
			content_items.extend (content_item)
			response_result.put (content_items, "contentItems")
			r.put (response_result, "result")
			transport.send (r)
		end

	emit_usage (a_message: JSON_OBJECT)
		local
			e: SYM_AGENT_EVENT
			input, output, total: INTEGER_64
			absolute: JSON_OBJECT
		do
			if attached json.object (a_message, "params") as params and then attached json.object (params, "tokenUsage") as usage then
				-- Current app-server schemas expose cumulative counts in
				-- tokenUsage.total and per-turn deltas in tokenUsage.last.
				-- Accept the earlier flat shape too, but never aggregate `last'.
				if attached json.object (usage, "total") as total_usage then
					absolute := total_usage
				else
					absolute := usage
				end
				input := usage_count (absolute, "inputTokens", "input_tokens")
				output := usage_count (absolute, "outputTokens", "output_tokens")
				total := usage_count (absolute, "totalTokens", "total_tokens")
					-- The app-server owns this payload. A negative field makes the
					-- whole cumulative snapshot unsafe to apply to the observer.
				if input >= 0 and output >= 0 and total >= 0 then
					create e.make ("notification", transport.process_id, "thread/tokenUsage/updated")
					e.set_usage (input, output, total)
					transport.record_activity
					deliver (e)
				end
			end
		end

	emit_rate_limits (a_message: JSON_OBJECT)
		local
			e: SYM_AGENT_EVENT
		do
			create e.make ("notification", transport.process_id, json.string (a_message, "method"))
			if attached json.object (a_message, "params") as params then
				e.set_rate_limits (params, transport.last_received_ms)
			end
			transport.record_activity
			deliver (e)
		end

	usage_count (a_usage: JSON_OBJECT; a_primary_key, a_legacy_key: READABLE_STRING_8): INTEGER_64
		do
			if attached json.integer_64 (a_usage, a_primary_key) as n then
				Result := n.item
			elseif attached json.integer_64 (a_usage, a_legacy_key) as n then
				Result := n.item
			end
		end

	dispatcher: detachable SYM_AGENT_EVENT_DISPATCHER

	overflow_event: detachable TUPLE [handler: PROCEDURE [SYM_AGENT_EVENT]; event: SYM_AGENT_EVENT]

	pending_read_error: detachable SYM_AGENT_EVENT

	report_read_error (a_event: READABLE_STRING_GENERAL; a_error: SYM_ERROR)
			-- Preserve the time and PID, but do not enter a blocking callback
			-- while a stalled child could resume writing to the workspace.
		do
			if dispatcher /= Void or else a_error.code.same_string ("codex_stall_timeout") then
				create pending_read_error.make (a_event, transport.process_id, a_error.message)
			else
				emit (a_event, a_error.message)
			end
		end

	emit (a_event: READABLE_STRING_GENERAL; a_message: detachable READABLE_STRING_GENERAL)
		local
			e: SYM_AGENT_EVENT
		do
			create e.make (a_event, transport.process_id, a_message)
			deliver (e)
		end

	deliver (a_event: SYM_AGENT_EVENT)
			-- Reporting an event is independent of app-server activity.
		do
			last_event := a_event
			if attached event_handler as h then
				if attached dispatcher as observer then
					if not observer.try_enqueue (h, a_event) then
						overflow_event := [h, a_event]
						if last_error = Void then
							create last_error.make ("codex_event_backlog", "App-server event delivery fell behind")
						end
					end
				else
					h.call ([a_event])
				end
			end
		end

feature {NONE} -- Message helpers

	response: detachable JSON_OBJECT

	message_id (a_message: JSON_OBJECT): INTEGER_64
		do
			Result := -1
			if attached json.integer_64 (a_message, "id") as n then Result := n.item end
		end

	has_request_id (a_message: JSON_OBJECT): BOOLEAN
		do
				-- A fractional token may round to integer text. Unpaired escapes
				-- are also unsafe to echo as request identities.
			Result := json.integer_64 (a_message, "id") /= Void or else json.protocol_id (a_message, "id") /= Void
		end

	put_request_id (a_response, a_request: JSON_OBJECT)
		do
			if attached a_request.item ("id") as request_id then
				a_response.put (json.cloned (request_id), "id")
			else
				a_response.put (Void, "id")
			end
		end

	is_approval_method (a_method: READABLE_STRING_GENERAL): BOOLEAN
		do
			Result := a_method.same_string ("item/commandExecution/requestApproval") or else
				a_method.same_string ("item/fileChange/requestApproval") or else
				a_method.same_string ("execCommandApproval") or else a_method.same_string ("applyPatchApproval")
		end

	is_active_turn_notification (a_message: JSON_OBJECT; a_method: READABLE_STRING_GENERAL): BOOLEAN
			-- Does this terminal notification belong to the turn acknowledged by turn/start?
		local
			notified_turn_id: detachable STRING_32
		do
			if attached json.object (a_message, "params") as params and then
				attached json.protocol_id (params, "threadId") as id and then thread_id.same_string (id)
			then
				if attached json.object (params, "turn") as turn then
					notified_turn_id := json.protocol_id (turn, "id")
				elseif not a_method.same_string ("turn/completed") then
					-- Failure and cancellation notifications may carry turnId directly.
					notified_turn_id := json.protocol_id (params, "turnId")
				end
				Result := attached notified_turn_id as reported_id and then turn_id.same_string (reported_id)
			end
		end

	turn_completed_successfully (a_message: JSON_OBJECT): BOOLEAN
		do
			Result := attached json.object (a_message, "params") as params and then
				attached json.object (params, "turn") as turn and then
				attached json.string (turn, "status") as status and then status.same_string ("completed")
		end

	sandbox_policy_for (a_policy: JSON_VALUE; a_workspace: PATH): JSON_VALUE
		local
			o: JSON_OBJECT
			a: JSON_ARRAY
		do
			Result := json.cloned (a_policy)
			if attached {JSON_OBJECT} Result as policy_object and then attached json.string (policy_object, "type") as kind and then kind.same_string ("workspaceWrite") then
				o := policy_object
				if not o.has_key ("writableRoots") then
					create a.make_empty
					a.extend (json.encoded_string (a_workspace.canonical_path.name))
					o.put (a, "writableRoots")
				end
			end
		ensure
			independent_policy: Result /= a_policy
		end

	fail (a_event: READABLE_STRING_GENERAL; a_error: SYM_ERROR)
		do
			last_error := a_error
			emit (a_event, a_error.message)
		end

feature {NONE} -- Collaborators

	transport: SYM_CODEX_TRANSPORT

	json: SYM_JSON once create Result end

	clock: SYM_CLOCK once create Result end

invariant
		-- Session IDs are worker-owned and may change during request_cancel.
	interruptible_during_session: transport.cancellation_ready

end
