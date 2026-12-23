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
		ensure
			initially_open: not closing
			idle: jobs.is_empty and pending.is_empty
			first_revision: revision = 0
		end

feature -- Scheduler

	can_dispatch (a_id: STRING_32; a_running, a_limit: INTEGER): BOOLEAN
			-- Reserve space for every running attempt. Allow one further batch of
			-- answers behind the active workers. A reduced limit never drops work.
		require
			issue_id_present: not a_id.is_empty
			running_non_negative: a_running >= 0
			positive_limit: a_limit > 0
		local
			locked: BOOLEAN
		do
			mutex.lock
			locked := True
			Result := not closing and then not pending.has (a_id) and then
				pending.count.to_integer_64 + a_running < 2 * a_limit.to_integer_64
			check decision: Result implies not closing and not pending.has (a_id) end
			mutex.unlock
			locked := False
		ensure
			space_for_attempt: Result implies a_running < 2 * a_limit.to_integer_64
		rescue
			if locked then mutex.unlock end
		end

	enqueue (a_dispatch, a_active: SYM_CONFIG; a_issue: SYM_ISSUE; a_answer: STRING_32)
			-- The scheduler is the only producer. Configs are replaced on reload,
			-- and the joined worker no longer mutates its final issue or answer.
		require
			issue_id_present: not a_issue.id.is_empty
			answer_present: not a_answer.is_empty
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
			check
				reserved_if_open: not closing implies pending.has (a_issue.id)
				consistent_queue: reservations_match_queue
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
			check only_in_flight: pending.count <= 1 end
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
		ensure
			consumer_joined: terminated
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
			check
				job_released: pending.count = jobs.count
				stop_only_when_drained: not Result implies closing and jobs.is_empty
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

feature {NONE} -- Locked assertions

	reservations_match_queue: BOOLEAN
			-- Only under mutex. The single consumer can own one unqueued job.
		do
			Result := jobs.count <= pending.count and then pending.count - jobs.count <= 1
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

invariant
		-- Queue and reservation counts are checked together under mutex.
	queue_lock_available: mutex.is_set
	wakeup_available: ready.is_set

end
