note
	description: "Fail during I/O thread startup or while starting the exit monitor after both listeners launched."

class
	SYM_TEST_PARTIAL_PROCESS

inherit
	SYM_PLATFORM_PROCESS
		redefine
			start_listening_threads
		end

create
	make

feature -- Observations

	cleanup_complete: BOOLEAN
		do
			Result := has_process_exited and then has_exited and then
				attached out_thread as output and then output.terminated and then
				attached err_thread as errors and then
				(if attached {SYM_TEST_BROKEN_TIMER} timer then errors.terminated else errors.is_launchable end)
		end

feature {NONE} -- Startup

	start_listening_threads
		local
			output: PROCESS_OUTPUT_LISTENER_THREAD
		do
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
