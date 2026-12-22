note
	description: "Exercise the platform launch path up to child setup without starting a real process."

class
	SYM_TEST_LAUNCH_PROBE

inherit
	SYM_PLATFORM_PROCESS
		redefine
			initialize_child_process
		end

create
	make_probe

feature {NONE} -- Initialization

	make_probe (a_on_setup: detachable PROCEDURE)
		do
			on_setup := a_on_setup
			make ("unused.exe", Void, Void)
		end

feature -- Test

	setup_failed: BOOLEAN

	attempt
			-- Catch the injected exception after the platform launcher unwinds.
		local
			failed: BOOLEAN
		do
			if not failed then launch end
		rescue
			setup_failed := attached {EXCEPTION_MANAGER}.last_exception as e and then
				attached {DEVELOPER_EXCEPTION} e.original
			failed := True
			retry
		end

feature {NONE} -- Fault injection

	on_setup: detachable PROCEDURE

	initialize_child_process
		do
			if attached on_setup as action then action.call (Void) end
			(create {DEVELOPER_EXCEPTION}).raise
		end

end
