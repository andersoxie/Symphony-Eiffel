note
	description: "Simulate a successful worker snapshot before stop or after cancellation."

class
	SYM_TEST_EXIT_WORKER

inherit
	SYM_AGENT_WORKER
		redefine
			run_attempt, cancel
		end

create
	make

feature -- Control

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
			cancellation_sent := True
		end

feature {NONE} -- Worker

	gate: detachable SEMAPHORE

	await_shutdown, report_terminal: BOOLEAN

	run_attempt
		do
			if attached gate as waiting then waiting.wait end
			if report_terminal then
				create outcome.make_terminal ("Workspace removed", "session", 1, issue)
			else
				create outcome.make_success ("Finished", "session", 1, issue, issue.identifier)
			end
		end

end
