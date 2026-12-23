note
	description: "Bidirectional Codex app-server subprocess transport over JSONL stdio."

class
	SYM_CODEX_TRANSPORT

create
	make,
	make_with_logger

feature {NONE} -- Initialization

	make
		do
			make_with_logger ({SYM_LOGGER}.default_logger)
		ensure
			not_running: not is_running
			no_live_processes: not has_live_processes
			no_process_id: process_id = Void
			no_error: last_error = Void
			no_message: last_message = Void
			no_diagnostics: diagnostics.is_empty
		end

	make_with_logger (a_logger: SYM_LOGGER)
		do
			create cancellation_lock.make
			create shell.make_with_logger (a_logger)
			create inbox.make
			create json
		ensure
			not_running: not is_running
			no_live_processes: not has_live_processes
			no_process_id: process_id = Void
			no_error: last_error = Void
			no_message: last_message = Void
			no_diagnostics: diagnostics.is_empty
		end

feature -- Status

	is_running: BOOLEAN
		do
			Result := attached process as p and then p.is_running
		ensure
			running_process_available: Result implies process /= Void
		end

	has_live_processes: BOOLEAN
			-- Does the launched process or its attached OS group still contain a process?
		do
			Result := (attached process_guard as guard and then guard.has_live_members) or else is_running
		ensure
			no_owner_is_not_live: (process = Void and process_guard = Void) implies not Result
		end

	process_id: detachable STRING_32
		do
			if attached process as p and then p.launched then Result := p.id.out end
		ensure
			id_present: attached Result as id implies not id.is_empty
			id_requires_launched_process: Result /= Void implies
				attached process as p and then p.launched
		end

	last_error: detachable SYM_ERROR

	last_message: detachable JSON_OBJECT

	diagnostics: STRING_8
		do
			Result := inbox.diagnostic_snapshot
		ensure
			bounded: Result.count <= 65_536
		end

feature -- Lifecycle

	start (a_command: READABLE_STRING_GENERAL; a_cwd, a_workspace_root: PATH; a_secret_names: ITERABLE [STRING_32])
		require
			command_present: not a_command.is_empty
			no_live_processes: not has_live_processes
		local
			p: PROCESS
			args: ARRAYED_LIST [READABLE_STRING_GENERAL]
			command: STRING_32
		do
			last_error := Void
			last_message := Void
			containment_failed := False
			if not safety.is_existing_workspace_directory (a_workspace_root, a_cwd) then
				create last_error.make ("workspace_path_escape", "Codex cwd must be a per-issue workspace inside workspace.root")
			else
				command := unset_prefix (a_secret_names) + "exec " + a_command.to_string_32
				create args.make (2)
				args.extend ("-lc")
				args.extend (command)
				p := shell.process_launcher (shell.bash_executable, args, a_cwd.canonical_path)
				p.set_buffer_size (65_536)
				p.redirect_input_to_stream
				p.redirect_output_to_agent (agent inbox.append_stdout)
				p.redirect_error_to_agent (agent inbox.append_stderr)
				p.set_environment_variable_table (filtered_environment (a_secret_names))
				if attached {SYM_GUARDED_PROCESS} p as launcher then
						-- Register the launcher before calling into the process library.
						-- Cancellation can revoke launch, but only the worker releases it.
					process := p
					launcher.set_launch_guard (agent launch_allowed)
					launcher.launch
					if launcher.launched then
						attach_group (launcher)
					elseif launcher.launch_skipped then
						create last_error.make ("agent_cancelled", "Agent run was cancelled")
					else
						create last_error.make ("codex_launch_error", "Failed to launch bash/Codex app-server")
					end
				else
					create last_error.make ("codex_launch_error", "App-server launcher cannot check cancellation")
				end
			end
		ensure
			contained_or_error: last_error /= Void or else
				(attached process_guard as attached_guard and then attached_guard.is_attached)
		rescue
			-- Listener startup can fail after native creation. Retain the root
			-- handle and try to contain the group before runner cleanup.
			if attached process as child and then child.launched and then process_guard = Void and then not containment_failed then
				attach_group (child)
			end
			create last_error.make ("codex_launch_error", "Unexpected app-server process launch failure")
		end

	stop
		local
			started_at_ms: INTEGER_64
		do
			last_error := Void
			set_interruptible_group (Void)
			if attached process_guard as initial_guard then
				initial_guard.terminate
			end
			if attached process as p then
				if p.launched then
					if not p.has_exited then
						request_process_exit (p)
						p.wait_for_exit_with_timeout (5_000)
					end
					if not p.has_exited then
						-- Retain ownership so the caller can keep the issue claimed and retry
						-- shutdown; dropping this handle could orphan a mutating child.
						create last_error.make ("codex_termination_error",
							"App-server did not exit after the termination timeout")
					end
				else
					process := Void
				end
			end
			if attached process_guard as remaining_guard then
				started_at_ms := clock.monotonic_milliseconds
				from until not remaining_guard.has_live_members or else
					clock.monotonic_milliseconds - started_at_ms >= 5_000
				loop
					environment.sleep (10_000_000)
				end
					-- The guard checks membership at close. An inconclusive
					-- query leaves it attached even after a prior empty poll.
				remaining_guard.close_when_empty
				if remaining_guard.is_attached then
					create last_error.make ("codex_termination_error",
						"App-server process group could not be released after termination")
				else
					process_guard := Void
				end
			end
			-- A containment-attachment failure already made startup fail before any
			-- protocol request was sent. Once the direct launcher is confirmed exited,
			-- do not keep the worker alive forever solely because no group handle exists.
			if last_error = Void then
				process := Void
				containment_failed := False
			end
		ensure
			released_or_error: last_error /= Void or else not has_pending_cleanup
		rescue
			create last_error.make ("codex_termination_error",
				"Unexpected failure while terminating app-server")
		end

feature {SYM_APP_SERVER_CLIENT} -- Cancellation

	cancellation_ready: BOOLEAN
			-- The scheduler can reach the transport during launch and shutdown.
		do
			Result := cancellation_lock.is_set
		end

	has_pending_cleanup: BOOLEAN
			-- A timeout can leave an empty native group awaiting close.
		do
			Result := process /= Void or else process_guard /= Void
		end

	set_stop_check (a_check: detachable FUNCTION [BOOLEAN])
			-- Bound before publishing this attempt's client to other threads.
		do
			stop_check := a_check
		ensure
			check_bound: stop_check = a_check
		end

	request_cancel
			-- The scheduler can interrupt a running group, but must never take
			-- ownership of a launcher or clear a worker's error or PID.
		local
			locked: BOOLEAN
		do
			cancellation_lock.lock
			locked := True
			cancelled := True
			if attached interruptible_group as group then group.terminate end
			cancellation_lock.unlock
			locked := False
		rescue
			if locked then cancellation_lock.unlock end
		end

feature {NONE} -- Launch ownership

	request_process_exit (a_process: PROCESS)
			-- A native kill may race the group's exit. Always let the caller
			-- poll for exit, particularly when there is no monitor thread.
		local
			failed: BOOLEAN
		do
			if not failed and then not a_process.force_terminated then
				if process_guard /= Void then
					a_process.terminate_tree
				else
						-- Without verified containment, a Unix group kill can
						-- target a nonexistent PGID. Terminate the owned root.
					a_process.terminate
				end
			end
		rescue
			failed := True
			retry
		end

	cancellation_lock: MUTEX

	stop_check: detachable FUNCTION [BOOLEAN]

	cancelled: BOOLEAN
			-- Sticky for this attempt. Each runner creates a new client per run.

	interruptible_group: detachable SYM_PROCESS_GROUP_GUARD
			-- Borrowed only between group attachment and the worker's first stop.

	launch_allowed: BOOLEAN
			-- The platform launcher checks this after acquiring any creation mutex.
		local
			locked: BOOLEAN
		do
				-- A blocked poll can delay the worker-specific cancel. Check
				-- the scheduler first, then sample any cancellation that arrived
				-- while waiting for it. Never hold both locks.
			if not (attached stop_check as stopped and then stopped.item ([])) then
				cancellation_lock.lock
				locked := True
				Result := not cancelled
				cancellation_lock.unlock
				locked := False
			end
		rescue
			if locked then cancellation_lock.unlock end
		end

	attach_group (a_process: PROCESS)
		require
			owns_launcher: a_process = process
			no_previous_guard: process_guard = Void
		local
			group: SYM_PROCESS_GROUP_GUARD
		do
			containment_failed := True
			group := new_process_group (a_process.id)
			if group.is_attached then
				process_guard := group
				containment_failed := False
				set_interruptible_group (group)
			else
				create last_error.make ("codex_launch_error", "Failed to establish OS process-group containment")
			end
		ensure
			contained_or_failed: (process_guard /= Void) /= containment_failed
			failure_reported: containment_failed implies last_error /= Void
		end

	new_process_group (a_process_id: INTEGER): SYM_PROCESS_GROUP_GUARD
		require
			positive_process_id: a_process_id > 0
		do
			create Result.make (a_process_id)
		end

	set_interruptible_group (a_group: detachable SYM_PROCESS_GROUP_GUARD)
			-- Close the gap between native admission and group attachment.
			-- Unpublish before any waits or handle closure on the owning thread.
		local
			locked: BOOLEAN
		do
			cancellation_lock.lock
			locked := True
			interruptible_group := a_group
			if cancelled and then attached a_group then a_group.terminate end
			cancellation_lock.unlock
			locked := False
		rescue
			if locked then cancellation_lock.unlock end
		end

feature -- Messaging

	send (a_message: JSON_OBJECT)
		do
			last_error := Void
			if not launch_allowed then
				create last_error.make ("agent_cancelled", "Agent run was cancelled")
			elseif attached process as p and then p.is_running then
				p.put_string (a_message.representation + "%N")
				if p.has_input_error then create last_error.make ("codex_write_error", "Failed writing JSONL message to app-server") end
			else
				create last_error.make ("codex_process_exit", "App-server is not running")
			end
		ensure
				-- Do not sample volatile process liveness again for the contract.
			write_requires_launcher: last_error = Void implies process /= Void
		rescue
			create last_error.make ("codex_write_error", "Unexpected app-server stdin failure")
		end

	next_message (a_silence_timeout_ms: INTEGER_64)
			-- Wait for one valid JSON object. Noise is ignored; activity resets the silence timeout.
		require
			positive_timeout: a_silence_timeout_ms > 0
		do
			read_next_message (a_silence_timeout_ms, True)
		ensure
			message_or_error: (last_message /= Void) /= (last_error /= Void)
		end

	next_message_with_absolute_timeout (a_timeout_ms: INTEGER_64)
			-- Wait for one valid JSON object for at most `a_timeout_ms` in total.
			-- Stream noise and diagnostics do not extend this request deadline.
		require
			positive_timeout: a_timeout_ms > 0
		do
			read_next_message (a_timeout_ms, False)
		ensure
			message_or_error: (last_message /= Void) /= (last_error /= Void)
		end

feature {SYM_APP_SERVER_CLIENT} -- Message receipt

	last_received_ms: INTEGER_64
			-- Monotonic time the last complete JSON record reached the inbox.

	set_stall_timer (a_timer: SYM_CODEX_STALL_TIMER)
		do
			stall_timer := a_timer
		ensure
			timer_bound: stall_timer = a_timer
		end

	begin_activity_window
		do
			if attached stall_timer as timer then timer.record_activity (clock.monotonic_milliseconds) end
		end

	record_activity
			-- Only recognized protocol events count. Use receipt time so that
			-- processing a backlog cannot extend the peer's inactivity deadline.
		do
			if attached stall_timer as timer then timer.record_activity (last_received_ms) end
		end

feature {NONE} -- Message wait implementation

	starts_json_object (a_line: READABLE_STRING_8): BOOLEAN
			-- Classify the original bytes before parsing. A malformed record can
			-- be rejected before the SDK has trimmed its leading JSON whitespace.
		local
			i: INTEGER
		do
			from i := 1 until i > a_line.count or else
				(a_line [i] /= ' ' and a_line [i] /= '%T' and a_line [i] /= '%R' and a_line [i] /= '%N')
			loop
				i := i + 1
			end
			Result := i <= a_line.count and then a_line [i] = '{'
		ensure
			empty_is_noise: a_line.is_empty implies not Result
		end

	read_next_message (a_timeout_ms: INTEGER_64; a_activity_extends_timeout: BOOLEAN)
		require
			positive_timeout: a_timeout_ms > 0
		local
			line: detachable TUPLE [text: STRING_8; received_ms: INTEGER_64]
			started_at, deadline_base, now: INTEGER_64
			done, exited: BOOLEAN
		do
			last_error := Void
			last_message := Void
			started_at := clock.monotonic_milliseconds
			deadline_base := inbox.activity_milliseconds
			from until done loop
					-- An empty read only proves inactivity up to this sample.
					-- A listener can queue an on-time record while we check exit.
				now := clock.monotonic_milliseconds
				line := inbox.next_record
				exited := line = Void and then not is_running
				if exited then
						-- Exit is published after the listeners drain. A callback may
						-- have queued a final record since our first empty read.
					line := inbox.next_record
				end
					-- A blocked log sink can delay consumption of an on-time reply.
				if not launch_allowed then
					create last_error.make ("agent_cancelled", "Agent run was cancelled")
					done := True
				elseif attached stall_timer as timer and then
					timer.check_expired (if attached line as received then received.received_ms else now end)
				then
					create last_error.make ("codex_stall_timeout", "codex stall timeout")
					done := True
				elseif not a_activity_extends_timeout and then clock.monotonic_milliseconds - started_at >= a_timeout_ms then
					create last_error.make ("codex_timeout", "App-server response was not received before the configured timeout")
					done := True
				else
					if attached line as l then
						if a_activity_extends_timeout then deadline_base := inbox.activity_milliseconds end
						if starts_json_object (l.text) then
							if attached json.parsed_object (l.text) as m then
								last_received_ms := l.received_ms
								last_message := m
							else
								create last_error.make ("codex_malformed_message", "Malformed JSON object from app-server")
							end
							done := True
						end
					elseif inbox.has_overflowed then
						create last_error.make ("codex_line_too_large", "App-server output exceeded the 10 MiB line limit")
						done := True
					elseif exited then
						create last_error.make ("codex_process_exit", "App-server exited while awaiting a message")
						done := True
					else
						if a_activity_extends_timeout and then inbox.activity_milliseconds > deadline_base then
							deadline_base := inbox.activity_milliseconds
						end
						if a_activity_extends_timeout and then now - deadline_base >= a_timeout_ms then
							create last_error.make ("codex_timeout", "App-server stream was silent past the configured timeout")
							done := True
						else
							environment.sleep (10_000_000)
						end
					end
				end
			end
		ensure
			one_result: (last_message /= Void) /= (last_error /= Void)
			receipt_nonnegative: last_message /= Void implies last_received_ms >= 0
			error_preserves_receipt: last_error /= Void implies last_received_ms = old last_received_ms
		end

feature {NONE} -- Child environment

	filtered_environment (a_secret_names: ITERABLE [STRING_32]): HASH_TABLE [READABLE_STRING_GENERAL, READABLE_STRING_GENERAL]
		do
			create Result.make (environment.starting_environment.count + 1)
			across environment.starting_environment as c loop
				if not contains_caseless (a_secret_names, c.key) then Result.force (c.item, c.key) end
			end
			Result.force ("1", "SYMPHONY_CHILD")
		end

	unset_prefix (a_secret_names: ITERABLE [STRING_32]): STRING_32
		do
			create Result.make_empty
			across a_secret_names as c loop
				if is_shell_variable_name (c.item) then
					Result.append_string_general ("unset ")
					Result.append (c.item)
					Result.append_string_general ("; ")
				end
			end
		end

	contains_caseless (a_names: ITERABLE [STRING_32]; a_name: READABLE_STRING_GENERAL): BOOLEAN
		do
			across a_names as c until Result loop Result := c.item.is_case_insensitive_equal_general (a_name) end
		end

	is_shell_variable_name (a_name: READABLE_STRING_GENERAL): BOOLEAN
		local
			i: INTEGER
			c: CHARACTER_32
		do
			Result := not a_name.is_empty
			from i := 1 until i > a_name.count or not Result loop
				c := a_name [i]
				if i = 1 then
					Result := (c >= 'A' and c <= 'Z') or else (c >= 'a' and c <= 'z') or else c = '_'
				else
					Result := (c >= 'A' and c <= 'Z') or else (c >= 'a' and c <= 'z') or else (c >= '0' and c <= '9') or else c = '_'
				end
				i := i + 1
			end
		end

feature {NONE} -- Collaborators

	process: detachable PROCESS

	process_guard: detachable SYM_PROCESS_GROUP_GUARD

	containment_failed: BOOLEAN

	inbox: SYM_JSONL_INBOX

	stall_timer: detachable SYM_CODEX_STALL_TIMER

	json: SYM_JSON

	safety: SYM_PATH_SAFETY once create Result end

	shell: SYM_SHELL_RUNNER

	clock: SYM_CLOCK once create Result end

	environment: SYM_PROCESS_ENVIRONMENT once create Result end

invariant
		-- Cancellation can enter concurrently, while process ownership is changing.
	cancellation_gate_available: cancellation_ready

end
