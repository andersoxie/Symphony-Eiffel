note
	description: "Recheck an optional per-request permission at the native launch boundary."

deferred class
	SYM_GUARDED_PROCESS

inherit
	SYM_MONITORED_PROCESS
		redefine
			platform_launch
		end

feature {SYM_SHELL_RUNNER, SYM_CODEX_TRANSPORT} -- Configuration

	set_launch_preflight (a_check: FUNCTION [BOOLEAN])
			-- A potentially blocking check, e.g. reading the current workflow.
		do
			preflight := a_check
		end

	set_launch_guard (a_guard: FUNCTION [BOOLEAN])
			-- A short in-memory decision at native launch.
		do
			launch_guard := a_guard
		end

	launch_skipped: BOOLEAN

feature {NONE} -- Process creation

	launch_guard: detachable FUNCTION [BOOLEAN]

	preflight: detachable FUNCTION [BOOLEAN]

	platform_launch
			-- Never wait for a launch slot with an old permission decision.
			-- BASE_PROCESS clears `launched' before this call.
		local
			acquired: BOOLEAN
		do
			from launch_skipped := False until launch_skipped or acquired loop
				if attached preflight as check_permission and then not check_permission.item ([]) then
					launch_skipped := True
				else
					acquired := acquire_launch_slot (preflight /= Void)
				end
			end
			if acquired then
				launch_skipped := attached launch_guard as guard and then not guard.item ([])
				if not launch_skipped then Precursor end
				release_launch_slot
				acquired := False
			end
		rescue
			if acquired then release_launch_slot end
		end

	acquire_launch_slot (a_recheck_after_wait: BOOLEAN): BOOLEAN
			-- No process-wide serialization needed on Unix.
		do
			Result := True
		end

	release_launch_slot
		do
		end

end
