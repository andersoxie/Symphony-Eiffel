note
	description: "App-server transport with a controlled native launch."

class
	SYM_TEST_LAUNCH_TRANSPORT

inherit
	SYM_CODEX_TRANSPORT
		export
			{TEST_SYM_CORE} has_pending_cleanup
		redefine
			new_process_group, send
		end

create
	make_for_launch, make_with_deferred_close, make_with_failed_write

feature -- Observation

	guard: detachable SYM_TEST_DEFERRED_GUARD

	write_count: INTEGER

feature -- Messaging

	send (a_message: JSON_OBJECT)
			-- A queued reply cannot prove the local write succeeded.
		do
			Precursor (a_message)
			write_count := write_count + 1
			if write_count = failed_write then
				create last_error.make ("codex_write_error", "Test write failure")
			end
		end

feature {NONE} -- Initialization

	make_with_failed_write (a_index: INTEGER)
		require
			positive_index: a_index > 0
		do
			make
			failed_write := a_index
		end

	failed_write: INTEGER

	make_for_launch (a_shell: SYM_SHELL_RUNNER)
		do
			make
			shell := a_shell
		end

	make_with_deferred_close
		do
			make
			defer_close := True
		end

	defer_close: BOOLEAN

	new_process_group (a_process_id: INTEGER): SYM_PROCESS_GROUP_GUARD
		local
			group: SYM_TEST_DEFERRED_GUARD
		do
			if defer_close then
				create group.make (a_process_id)
				guard := group
				Result := group
			else
				Result := Precursor (a_process_id)
			end
		end

end
