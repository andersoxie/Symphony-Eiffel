note
	description: "Simulate a failed kill, then an accepted kill whose exit notification arrives late."

class
	SYM_TEST_DELAYED_EXIT_PROCESS

inherit
	PROCESS_IMP
		redefine
			launch, is_running, terminate_tree, wait_for_exit_with_timeout, exit_code
		end

create
	make_delayed

feature {NONE} -- Initialization

	make_delayed (a_raise: BOOLEAN)
		do
			make ("gh", Void, Void)
			raise_on_failure := a_raise
		end

	raise_on_failure, exit_pending: BOOLEAN

feature -- Process doubles

	termination_attempts, waits_after_kill, waits_after_rejection: INTEGER

	exit_after_poll
		do
			exit_pending := True
		end

	is_running: BOOLEAN
		do
			Result := Precursor
			if exit_pending then
				exit_pending := False
				has_exited := True
			end
		end

	launch
		do
			launched := True
			has_exited := False
		end

	terminate_tree
		do
			termination_attempts := termination_attempts + 1
			last_termination_successful := termination_attempts > 1
			force_terminated := last_termination_successful
			if not force_terminated and then raise_on_failure then
				(create {DEVELOPER_EXCEPTION}).raise
			end
		end

	wait_for_exit_with_timeout (a_timeout: INTEGER)
		do
			if force_terminated then
				waits_after_kill := waits_after_kill + 1
				has_exited := waits_after_kill >= 2
			elseif termination_attempts > 0 then
				waits_after_rejection := waits_after_rejection + 1
			elseif raise_on_failure then
				(create {DEVELOPER_EXCEPTION}).raise
			end
		end

	exit_code: INTEGER
		do
			Result := 0
		end

end
