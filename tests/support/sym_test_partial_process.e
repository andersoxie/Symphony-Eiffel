note
	description: "Fail during I/O thread startup or while starting the exit monitor after both listeners launched."

class
	SYM_TEST_PARTIAL_PROCESS

inherit
	SYM_PLATFORM_PROCESS
		redefine
			start_listening_threads, terminate_tree
		end

create
	make

feature -- Observations

	termination_attempts: INTEGER

	terminate_tree
			-- The app-server group was already signalled during cancellation.
			-- Exercise failure of the redundant process-library kill.
		do
			termination_attempts := termination_attempts + 1
			if before_listeners /= Void and then termination_attempts = 1 then
				(create {DEVELOPER_EXCEPTION}).raise
			else
				Precursor
			end
		end

	set_before_listeners (a_action: PROCEDURE)
		do
			before_listeners := a_action
		end

	cleanup_complete: BOOLEAN
		do
			Result := has_process_exited and then has_exited and then
				attached out_thread as output and then output.terminated and then
				attached err_thread as errors and then
				(if attached {SYM_TEST_BROKEN_TIMER} timer then errors.terminated else errors.is_launchable end)
		end

feature {NONE} -- Startup

	before_listeners: detachable PROCEDURE

	start_listening_threads
		local
			output: PROCESS_OUTPUT_LISTENER_THREAD
		do
			if attached before_listeners as action then action.call (Void) end
			if attached {SYM_TEST_BROKEN_TIMER} timer then
				Precursor
			else
					-- The Windows launcher stores the listener before calling launch.
				create output.make (Current)
				out_thread := output
				output.launch
				create err_thread.make (Current)
				(create {DEVELOPER_EXCEPTION}).raise
			end
		end

end
