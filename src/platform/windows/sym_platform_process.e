note
	description: "Windows process launcher provided by the Eiffel process library."

class
	SYM_PLATFORM_PROCESS

inherit
	SYM_GUARDED_PROCESS
		redefine
			platform_launch
		end

create {SYM_SHELL_RUNNER}
	make

feature {SYM_SHELL_RUNNER} -- Configuration

	set_logger (a_logger: SYM_LOGGER)
			-- Windows uses the stock process manager, which has no Symphony rescue handlers.
		do
		end

feature {NONE} -- Process creation

	platform_launch
			-- WEL temporarily creates inheritable pipe ends and calls CreateProcess
			-- with handle inheritance enabled. Serialize that window across all
			-- workers, hooks and GitHub clients, including closure of the child ends.
			-- Listener startup, callbacks and exit waits are outside this routine.
		local
			locked: BOOLEAN
		do
			creation_mutex.lock
			locked := True
			Precursor
			creation_mutex.unlock
			locked := False
		rescue
			if locked then creation_mutex.unlock end
		end

	creation_mutex: MUTEX
		once ("PROCESS")
			create Result.make
		end

end
