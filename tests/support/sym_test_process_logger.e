note
	description: "Observe the native child at launch and at the shell's error log call."

class
	SYM_TEST_PROCESS_LOGGER

inherit
	SYM_LOGGER
		redefine
			error
		end

create
	make_stdout

feature -- Observation

	running_at_failure, exited_at_error: BOOLEAN

	error_count: INTEGER

	error_message: detachable STRING_32

	error (a_event, a_message: READABLE_STRING_GENERAL; a_context: detachable SYM_LOG_CONTEXT)
		do
			if a_event.same_string ("shell_run_failed") then
				error_count := error_count + 1
				error_message := a_message.to_string_32.twin
				exited_at_error := attached child as p and then p.has_exited
			end
		end

feature {SYM_TEST_POST_LAUNCH_SHELL} -- Fault injection

	fail_after_launch (a_process: PROCESS)
			-- Called after native launch and listener initialization.
		local
			failure: DEVELOPER_EXCEPTION
		do
			child := a_process
			running_at_failure := a_process.is_running and then a_process.id > 0
			create failure
			failure.set_description ("private process launch detail")
			failure.raise
		end

feature {NONE} -- Implementation

	child: detachable PROCESS

end
