note
	description: "Drive real poll and retry dispatch paths with an offline tracker."

class
	SYM_TEST_STOP_SERVICE

inherit
	SYM_ORCHESTRATOR
		redefine
			startup_terminal_cleanup, launched_worker
		end

create
	make

feature -- Fixture

	enable_retries
		do
			with_retries := True
		end

	reader: detachable SYM_TEST_STOP_TRACKER

	attempted_launch: BOOLEAN

	claims_released: BOOLEAN
		do
			Result := claimed.is_empty
		end

feature {NONE} -- Service callbacks

	with_retries: BOOLEAN

	startup_terminal_cleanup
		local
			source: SYM_TEST_STOP_TRACKER
		do
			create source.make_with_stop (agent request_stop)
			reader := source
			create tracker.make (source)
			if with_retries then
				across source.issues as issue loop
					schedule_retry (issue.item.id, issue.item.identifier, issue.item.identifier, 1, 0, Void)
				end
			end
		end

	launched_worker (a_issue: SYM_ISSUE; a_attempt: detachable INTEGER_64_REF;
		a_workflow: SYM_WORKFLOW; a_config: SYM_CONFIG; a_tracker: SYM_TRACKER_GATEWAY): detachable SYM_AGENT_WORKER
		do
			attempted_launch := True
		end

end
