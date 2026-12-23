note
	description: "Simulate a successful worker snapshot before stop or after cancellation."

class
	SYM_TEST_EXIT_WORKER

inherit
	SYM_AGENT_WORKER
		export
			{TEST_SYM_ORCHESTRATOR} receive_event
			{SYM_TEST_ORCHESTRATOR} issue
		redefine
			execute, run_attempt, cancel
		end

create
	make

feature -- Control

	hold_after_snapshot
			-- Finalize the answer before stop, but remain unjoinable until cancelled.
		do
			create snapshot_ready.make (0)
			create exit_gate.make (0)
		end

	wait_for_snapshot
		do
			if attached snapshot_ready as ready then ready.wait end
		end

	hold_until_cancelled
		do
			create gate.make (0)
		end

	hold_through_reconciliation (a_self_cleaned: BOOLEAN)
			-- Remain active after the first cancel until shutdown cancels again.
		do
			hold_until_cancelled
			await_shutdown := True
			report_terminal := a_self_cleaned
		end

	release_worker
		do
			if attached gate as waiting then waiting.post end
		end

	cancellation_sent: BOOLEAN
			-- Read and written only by the scheduler.

	cancel
		do
			Precursor
			if attached gate as waiting and then (not await_shutdown or cancellation_sent) then
				waiting.post
			end
			if attached exit_gate as blocked then blocked.post end
			cancellation_sent := True
		end

feature {NONE} -- Worker

	gate, snapshot_ready, exit_gate: detachable SEMAPHORE

	execute
		do
			Precursor
			if attached snapshot_ready as ready and then attached exit_gate as blocked then
				ready.post
				blocked.wait
			end
		end

	await_shutdown, report_terminal: BOOLEAN

	run_attempt
		do
			if attached gate as waiting then waiting.wait end
				-- Keep an explicit telemetry snapshot supplied before launch.
			if total_token_count = 0 then
				input_token_count := 3
				output_token_count := 2
				total_token_count := 5
			end
			if report_terminal then
				create outcome.make_terminal ("Workspace removed", "session", 1, issue)
			else
				create outcome.make_success ("Finished", "session", 1, issue, issue.identifier)
			end
		end

end
