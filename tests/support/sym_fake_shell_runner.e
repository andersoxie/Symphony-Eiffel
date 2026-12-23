note
	description: "Queued process outcomes and invocation capture; never starts a real process."

class
	SYM_FAKE_SHELL_RUNNER

inherit
	SYM_SHELL_RUNNER
		redefine
			make_with_logger,
			run,
			run_for_completion
		end

create
	make,
	make_with_logger

feature {NONE} -- Initialization

	make_with_logger (a_logger: SYM_LOGGER)
		do
			Precursor (a_logger)
			create results.make (4)
			create truncations.make (4)
			create arguments.make (10)
			create executable.make_empty
			create cwd.make_empty
			create timeouts.make (4)
		end

feature -- Observation

	call_count: INTEGER

	completion_call_count: INTEGER

	executable: STRING_32

	arguments: ARRAYED_LIST [STRING_32]

	body_file: detachable RAW_FILE
			-- Closed file with the bytes seen by the simulated --body-file command.

	cwd: PATH

	timeouts: ARRAYED_LIST [INTEGER_64]

	pending_count: INTEGER
		do
			Result := results.count
		end

feature -- Queued outcomes

	raise_after_queued_runs (a_exception: EXCEPTION)
			-- Let any queued reads complete before raising on the next call.
		do
			next_exception := a_exception
		end

	enqueue (a_result: SYM_PROCESS_RESULT)
		do
			results.extend (a_result)
			truncations.extend (False)
		end

	enqueue_success (a_output: READABLE_STRING_8)
		do
			enqueue (create {SYM_PROCESS_RESULT}.make (True, False, 0, a_output, ""))
		end

	enqueue_truncated_success (a_output: READABLE_STRING_8)
			-- Retained bytes can look complete even though the stream was truncated.
		do
			enqueue_success (a_output)
			truncations.put_i_th (True, truncations.count)
		end

feature -- Execution

	run_for_completion (a_executable: READABLE_STRING_GENERAL; a_arguments: ITERABLE [READABLE_STRING_GENERAL];
		a_cwd: PATH; a_timeout_ms: INTEGER_64; a_preflight, a_permission: detachable FUNCTION [BOOLEAN])
		do
			last_launch_skipped := (attached a_preflight as check_file and then not check_file.item ([])) or else
				(attached a_permission as allowed and then not allowed.item ([]))
			if last_launch_skipped then
				create last_result.make (False, False, -1, "", "")
			else
				completion_call_count := completion_call_count + 1
				run (a_executable, a_arguments, a_cwd, a_timeout_ms)
			end
		end

	run (a_executable: READABLE_STRING_GENERAL; a_arguments: ITERABLE [READABLE_STRING_GENERAL]; a_cwd: PATH; a_timeout_ms: INTEGER_64)
		local
			file: RAW_FILE
		do
			last_launch_skipped := False
			call_count := call_count + 1
			executable := a_executable.to_string_32.twin
			create arguments.make (10)
			across a_arguments as c loop arguments.extend (c.item.to_string_32.twin) end
			cwd := a_cwd
			timeouts.extend (a_timeout_ms)
			body_file := Void
			if arguments.count >= 2 and then arguments [arguments.count - 1].same_string ("--body-file") then
				create file.make_open_read (arguments.last)
				file.read_stream (file.count)
				file.close
				body_file := file
			end
			if results.is_empty and then attached next_exception as failure then
				next_exception := Void
				failure.raise
			end
			last_output_truncated := False
			if results.is_empty then
				create last_result.make (False, False, -1, "", "No queued fake process outcome")
			else
				last_result := results.first
				last_output_truncated := truncations.first
				results.start
				results.remove
				truncations.start
				truncations.remove
			end
		end

feature {NONE} -- Storage

	next_exception: detachable EXCEPTION

	results: ARRAYED_LIST [SYM_PROCESS_RESULT]

	truncations: ARRAYED_LIST [BOOLEAN]

end
