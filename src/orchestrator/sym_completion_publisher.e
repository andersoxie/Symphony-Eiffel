note
	description: "Serial completion delivery on a dedicated thread, independent of polling and reconciliation."

class
	SYM_COMPLETION_PUBLISHER

inherit
	THREAD
		rename
			make as thread_make
		end

create
	make

feature {NONE} -- Initialization

	make (a_logger: SYM_LOGGER)
		do
			thread_make
			logger := a_logger
			create factory
			create jobs.make
			create pending.make (8)
			create mutex.make
			create ready.make
		end

feature -- Scheduler

	can_dispatch (a_id: STRING_32; a_running, a_limit: INTEGER): BOOLEAN
			-- Reserve space for every running attempt. Allow one further batch of
			-- answers behind the active workers. A reduced limit never drops work.
		local
			locked: BOOLEAN
		do
			mutex.lock
			locked := True
			Result := not closing and then not pending.has (a_id) and then
				pending.count.to_integer_64 + a_running < 2 * a_limit.to_integer_64
			mutex.unlock
			locked := False
		rescue
			if locked then mutex.unlock end
		end

	enqueue (a_dispatch, a_active: SYM_CONFIG; a_issue: SYM_ISSUE; a_answer: STRING_32)
			-- The scheduler is the only producer. Configs are replaced on reload,
			-- and the joined worker no longer mutates its final issue or answer.
		local
			locked: BOOLEAN
		do
			mutex.lock
			locked := True
			if not closing and then not pending.has (a_issue.id) then
				jobs.extend ([a_dispatch, a_active, a_issue, a_answer, revision])
				pending.force (True, a_issue.id)
				ready.signal
			end
			mutex.unlock
			locked := False
		rescue
			if locked then mutex.unlock end
		end

	invalidate
			-- Even if the old file is restored, never revive work revoked by a reload.
		local
			locked: BOOLEAN
			skipped: ARRAYED_LIST [SYM_LOG_CONTEXT]
		do
			mutex.lock
			locked := True
			revision := revision + 1
				-- Release queued answers immediately. Only the in-flight delivery
				-- owns its reservation until its request and cleanup have finished.
			create skipped.make (jobs.count)
			from until jobs.is_empty loop
				skipped.extend (create {SYM_LOG_CONTEXT}.make_with_values (
					jobs.item.issue.id, jobs.item.issue.identifier, Void))
				pending.remove (jobs.item.issue.id)
				jobs.remove
			end
			mutex.unlock
			locked := False
			across skipped as context loop
				logger.warning ("completion_skipped", "Workflow changed while the comment was queued", context.item)
			end
		rescue
			if locked then mutex.unlock end
		end

	finish
			-- Stop accepting work, drain the FIFO, and release the thread before returning.
		local
			locked: BOOLEAN
		do
			mutex.lock
			locked := True
			closing := True
			ready.signal
			mutex.unlock
			locked := False
			join
		rescue
			if locked then mutex.unlock end
		end

feature {NONE} -- Consumer

	execute
		do
			from until not process_next loop end
		end

	process_next: BOOLEAN
			-- Keep the issue reserved until delivery, skip or failure. Release
			-- the job and answer before waiting for another submission.
		local
			job: like jobs.item
			locked: BOOLEAN
		do
			mutex.lock
			locked := True
			from until closing or else not jobs.is_empty loop
				ready.wait (mutex)
			end
			if not jobs.is_empty then
				job := jobs.item
				jobs.remove
				mutex.unlock
				locked := False
				publish (job)
				mutex.lock
				locked := True
				pending.remove (job.issue.id)
				Result := True
			end
			mutex.unlock
			locked := False
		rescue
			if locked then mutex.unlock end
		end

	publish (a_job: like jobs.item)
			-- Each job owns a fresh adapter, shell runner and codec. No queue or
			-- polling lock is held for file access, GitHub I/O or logging.
		local
			failed: BOOLEAN
			context: SYM_LOG_CONTEXT
		do
			if not failed then
				create context.make_with_values (a_job.issue.id, a_job.issue.identifier, Void)
				if not is_current (a_job.active, a_job.revision) then
					logger.warning ("completion_skipped", "Workflow changed or could not be verified before refresh", context)
				elseif attached factory.new_adapter_with_logger (a_job.active, logger) as adapter then
					adapter.report_completion (a_job.dispatch, a_job.issue, a_job.answer,
						agent is_current (a_job.active, a_job.revision), agent revision_is_current (a_job.revision))
				else
					logger.warning ("completion_failed", "Could not initialize the completion tracker", context)
				end
			end
		rescue
			logger.error_last_exception_type ("completion_failed")
			failed := True
			retry
		end

	is_current (a_active: SYM_CONFIG; a_revision: NATURAL_64): BOOLEAN
			-- Check the file even when the scheduler has not yet polled.
		do
			Result := a_active.workflow_is_current and then revision_is_current (a_revision)
		end

	revision_is_current (a_revision: NATURAL_64): BOOLEAN
			-- Called with the native launch slot held. Never read files or log here.
		local
			locked: BOOLEAN
		do
			mutex.lock
			locked := True
			Result := revision = a_revision
			mutex.unlock
			locked := False
		rescue
			if locked then mutex.unlock end
		end

feature {NONE} -- State

	jobs: LINKED_QUEUE [TUPLE [dispatch, active: SYM_CONFIG; issue: SYM_ISSUE; answer: STRING_32; revision: NATURAL_64]]
	pending: HASH_TABLE [BOOLEAN, STRING_32]
	mutex: MUTEX
	ready: CONDITION_VARIABLE
	closing: BOOLEAN
	revision: NATURAL_64
	factory: SYM_TRACKER_FACTORY
	logger: SYM_LOGGER

end
