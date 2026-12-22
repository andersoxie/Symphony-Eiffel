note
	description: "Reap a native child when launching its I/O listeners or exit monitor fails."

class
	SYM_MONITORED_PROCESS

inherit
	PROCESS_IMP
		redefine
			launch,
			wait_for_exit,
			wait_for_exit_with_timeout
		end

create {NONE}
	make

feature -- Process control

	launch
		do
			monitor_missing := False
			Precursor
		rescue
				-- A successful-launch callback can also raise. In that case the
				-- timer already owns the native wait and must remain the only reaper.
			monitor_missing := is_running and then not timer.has_started
		end

	wait_for_exit
		do
			if monitor_missing then
				wait_without_monitor (0)
			else
				Precursor
			end
		end

	wait_for_exit_with_timeout (a_timeout: INTEGER)
		do
			if monitor_missing then
				wait_without_monitor (a_timeout)
			else
				Precursor (a_timeout)
			end
		end

feature {NONE} -- Partial startup

	monitor_missing: BOOLEAN
			-- Did startup fail after native launch but before the timer started?

	wait_without_monitor (a_timeout: INTEGER)
			-- Poll as the missing monitor would. The failed timer cannot be
			-- joined or destroyed (its startup lock may still be held).
		local
			clock: SYM_CLOCK
			started_at: INTEGER_64
		do
			create clock
			started_at := clock.monotonic_milliseconds
			from until
				has_exited or else (a_timeout > 0 and then clock.monotonic_milliseconds - started_at >= a_timeout)
			loop
				if not has_process_exited then update_process_state end
				if has_process_exited and then
					(listener_finished (in_thread) and listener_finished (out_thread) and listener_finished (err_thread))
				then
					input_buffer.wipe_out
					close_process
					has_exited := True
					if force_terminated then on_terminate else on_exit end
				else
					execution_environment.sleep (10_000_000)
				end
			end
			is_last_wait_timeout := not has_exited
		end

	listener_finished (a_thread: detachable PROCESS_IO_LISTENER_THREAD): BOOLEAN
			-- Windows assigns the listener before launching it. An unstarted
			-- thread cannot be signalled and waited on like a running one.
		do
			if attached a_thread and then not a_thread.is_launchable then
				a_thread.set_exit_signal
				Result := a_thread.terminated
			else
				Result := True
			end
		end

end
