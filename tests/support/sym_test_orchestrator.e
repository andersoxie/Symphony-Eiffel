note
	description: "Drive service transitions with offline workers and no external tracker requests."

class
	SYM_TEST_ORCHESTRATOR

inherit
	SYM_ORCHESTRATOR
		export
			{TEST_SYM_ORCHESTRATOR} reload_workflow
		redefine
			startup_terminal_cleanup, poll_and_dispatch, handle_worker_exit
		end

create
	make

feature -- Fixture

	install_publisher (a_publisher: SYM_TEST_COMPLETION_PUBLISHER)
		do
			publisher := a_publisher
		end

	claims_released: BOOLEAN
		do
			Result := claimed.is_empty
		end

	cancelled_before_handoff: BOOLEAN

feature {NONE} -- One controlled service tick

	handle_worker_exit (a_id: STRING_32; a_entry: SYM_RUNNING_ENTRY; a_schedule_retries: BOOLEAN)
		do
			cancelled_before_handoff := attached {SYM_TEST_EXIT_WORKER} running.definite_item ("late").worker as late and then
				late.cancellation_sent
			Precursor (a_id, a_entry, a_schedule_retries)
		end

	startup_terminal_cleanup
		do
				-- Keep the configured GitHub tracker offline.
		end

	poll_and_dispatch (a_schedule_retries: BOOLEAN)
		local
			worker: SYM_TEST_EXIT_WORKER
			issue: SYM_ISSUE
		do
			if attached effective_workflow as workflow and then attached effective_config as config and then
				attached tracker as gateway
			then
				across <<"finished", "late">> as id loop
					create issue.make (id.item, id.item, "Test", "open")
					create worker.make (issue, Void, workflow, config, gateway, logger)
					if id.item.same_string ("late") then worker.hold_until_cancelled end
					worker.launch
					check launched: worker.is_last_launch_successful then
						running.force (create {SYM_RUNNING_ENTRY}.make (issue, worker, 0, config), issue.id)
						claimed.force (True, issue.id)
					end
					if id.item.same_string ("finished") then worker.join end
				end
			end
			request_stop
		end

end
