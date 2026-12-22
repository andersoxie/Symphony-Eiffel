note
	description: "Simulate a successful worker snapshot before stop or after cancellation."

class
	SYM_TEST_EXIT_WORKER

inherit
	SYM_AGENT_WORKER
		redefine
			execute, cancel
		end

create
	make

feature -- Control

	hold_until_cancelled
		do
			create gate.make (0)
		end

	cancellation_sent: BOOLEAN
			-- Read and written only by the scheduler.

	cancel
		do
			Precursor
			cancellation_sent := True
			if attached gate as waiting then waiting.post end
		end

feature {NONE} -- Worker

	gate: detachable SEMAPHORE

	execute
		do
			if attached gate as waiting then waiting.wait end
			create outcome.make_success ("Finished", "session", 1, issue, issue.identifier)
		end

end
