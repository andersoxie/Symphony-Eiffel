note
	description: "App-server transport with a controlled native launch."

class
	SYM_TEST_LAUNCH_TRANSPORT

inherit
	SYM_CODEX_TRANSPORT
		redefine
			new_process_group
		end

create
	make_for_launch, make_with_deferred_close

feature -- Observation

	guard: detachable SYM_TEST_DEFERRED_GUARD

feature {NONE} -- Initialization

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
