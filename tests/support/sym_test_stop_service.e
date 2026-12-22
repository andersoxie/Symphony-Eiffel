note
	description: "Drive real poll and retry dispatch paths with an offline tracker."

class
	SYM_TEST_STOP_SERVICE

inherit
	SYM_ORCHESTRATOR
		export
			{TEST_SYM_ORCHESTRATOR} reload_workflow, process_worker_exits, process_due_retries
		redefine
			startup_terminal_cleanup, launched_worker, schedule_retry
		end

create
	make

feature -- Fixture

	finish_worker (a_issue: SYM_ISSUE)
			-- Complete before reload but let the scheduler reap this worker after it.
		local
			worker: SYM_TEST_EXIT_WORKER
		do
			check configured: attached effective_workflow as workflow and then
				attached effective_config as config and then attached tracker as gateway
			then
				create worker.make (a_issue, Void, workflow, config, gateway, logger)
				worker.set_scheduler_checks (agent is_stop_requested, agent record_exit (a_issue.id))
				worker.launch
				worker.join
				running.force (create {SYM_RUNNING_ENTRY}.make (a_issue, worker, 0, config), a_issue.id)
				claimed.force (True, a_issue.id)
			end
		end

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

	schedule_retry (a_issue_id, a_identifier, a_workspace_identifier: STRING_32;
		a_workspace_config: SYM_CONFIG; a_attempt: INTEGER; a_delay_ms: INTEGER_64; a_error: detachable READABLE_STRING_GENERAL)
			-- Advance the next retry immediately, without sleeping or polling.
		do
			Precursor (a_issue_id, a_identifier, a_workspace_identifier, a_workspace_config, a_attempt, 0, a_error)
		end

	with_retries: BOOLEAN

	startup_terminal_cleanup
		local
			source: SYM_TEST_STOP_TRACKER
		do
			create source.make_with_stop (agent request_stop)
			reader := source
			create tracker.make (source)
			if with_retries and then attached effective_config as config then
				across source.issues as issue loop
					schedule_retry (issue.item.id, issue.item.identifier, issue.item.identifier, config, 1, 0, Void)
				end
			end
		end

	launched_worker (a_issue: SYM_ISSUE; a_attempt: detachable INTEGER_64_REF;
		a_workflow: SYM_WORKFLOW; a_config: SYM_CONFIG; a_tracker: SYM_TRACKER_GATEWAY): detachable SYM_AGENT_WORKER
		do
			attempted_launch := True
		end

end
