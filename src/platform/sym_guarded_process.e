note
	description: "Recheck an optional per-request permission at the native launch boundary."

deferred class
	SYM_GUARDED_PROCESS

inherit
	SYM_MONITORED_PROCESS
		redefine
			platform_launch
		end

feature {SYM_SHELL_RUNNER} -- Configuration

	set_launch_guard (a_guard: FUNCTION [BOOLEAN])
		do
			launch_guard := a_guard
		end

	launch_skipped: BOOLEAN

feature {NONE} -- Process creation

	launch_guard: detachable FUNCTION [BOOLEAN]

	platform_launch
			-- BASE_PROCESS clears `launched' before this call. On Windows the
			-- process-wide creation mutex has already been acquired.
		do
			launch_skipped := attached launch_guard as guard and then not guard.item ([])
			if not launch_skipped then Precursor end
		end

end
