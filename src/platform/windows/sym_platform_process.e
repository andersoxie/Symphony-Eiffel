note
	description: "Windows process launcher provided by the Eiffel process library."

class
	SYM_PLATFORM_PROCESS

inherit
	SYM_GUARDED_PROCESS
		redefine
			acquire_launch_slot, release_launch_slot
		end

create {SYM_SHELL_RUNNER}
	make

feature {SYM_SHELL_RUNNER} -- Configuration

	set_logger (a_logger: SYM_LOGGER)
			-- Windows uses the stock process manager, which has no Symphony rescue handlers.
		require
			before_launch: not is_running
		do
		ensure
			launch_state_preserved: launched = old launched
		end

feature {NONE} -- Process creation

	acquire_launch_slot (a_recheck_after_wait: BOOLEAN): BOOLEAN
			-- WEL temporarily creates inheritable pipe ends and calls CreateProcess
			-- with handle inheritance enabled. Serialize that window across all
			-- workers, hooks and GitHub clients, including closure of the child ends.
			-- Listener startup, callbacks and exit waits are outside this routine.
		do
			if not a_recheck_after_wait then
				creation_mutex.lock
				Result := True
			elseif creation_mutex.try_lock then
				Result := True
			else
					-- Wait without spinning, then repeat file I/O outside the mutex.
				creation_mutex.lock
				creation_mutex.unlock
			end
		end

	release_launch_slot
		do
			creation_mutex.unlock
		end

	creation_mutex: MUTEX
		once ("PROCESS")
			create Result.make
		end

end
