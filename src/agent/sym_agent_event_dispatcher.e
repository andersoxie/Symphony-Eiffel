note
	description: "Deliver one worker's app-server events in order without blocking protocol reads."

class
	SYM_AGENT_EVENT_DISPATCHER

inherit
	THREAD
		rename
			make as thread_make
		end

create
	make

feature {NONE} -- Setup

	make (a_logger: SYM_LOGGER)
		do
			thread_make
			logger := a_logger
			create pending.make
			create mutex.make
			create ready.make
		ensure
			logger_set: logger = a_logger
			accepting: not closing
			empty_queue: pending.is_empty
		end

feature -- Worker

	capacity: INTEGER = 1_024
			-- A slow observer must neither block the reader nor grow a queue indefinitely.

	try_enqueue (a_handler: PROCEDURE [SYM_AGENT_EVENT]; a_event: SYM_AGENT_EVENT): BOOLEAN
			-- Capture the handler at emission. On saturation the worker stops
			-- the child before draining and delivering the rejected event.
		require
			observer_launched: thread_id /= default_pointer
		local
			locked: BOOLEAN
		do
			mutex.lock
			locked := True
			if not closing and then pending.count < capacity then
				pending.extend ([a_handler, a_event])
				ready.signal
				Result := True
			end
				-- The consumer can remove this event as soon as the lock is released.
			check
				bounded: pending.count <= capacity
				rejected_only_when_full_or_closing: not Result implies closing or pending.count = capacity
			end
			mutex.unlock
			locked := False
		rescue
			if locked then mutex.unlock end
		end

	finish
			-- Called only by the owner after child exit, never under a stop lock.
		require
			observer_launched: thread_id /= default_pointer
			not_self: current_thread_id /= thread_id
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
			observer_joined: terminated
			drained: closing and pending.is_empty
		rescue
			if locked then mutex.unlock end
		end

feature {NONE} -- Observer

	execute
		do
			from until not deliver_next loop end
		end

	deliver_next: BOOLEAN
			-- No lock held across the callback. Release the event before waiting again.
		local
			job: like pending.item
			locked: BOOLEAN
		do
			mutex.lock
			locked := True
			from until closing or else not pending.is_empty loop
				ready.wait (mutex)
			end
			if pending.is_empty then
				mutex.unlock
				locked := False
			else
				job := pending.item
				pending.remove
				mutex.unlock
				locked := False
				notify (job.handler, job.event)
				Result := True
			end
		rescue
			if locked then mutex.unlock end
		end

feature {SYM_APP_SERVER_CLIENT} -- Delivery

	notify (a_handler: PROCEDURE [SYM_AGENT_EVENT]; a_event: SYM_AGENT_EVENT)
			-- A broken observer must not abandon the remaining queue.
		local
			failed: BOOLEAN
		do
			if not failed then a_handler.call ([a_event]) end
		rescue
			logger.error_last_exception_type ("agent_event_handler_failed")
			failed := True
			retry
		end

feature {NONE} -- State

	pending: LINKED_QUEUE [TUPLE [handler: PROCEDURE [SYM_AGENT_EVENT]; event: SYM_AGENT_EVENT]]
	mutex: MUTEX
	ready: CONDITION_VARIABLE
	closing: BOOLEAN
	logger: SYM_LOGGER

invariant
	queue_lock_available: mutex.is_set
	wakeup_available: ready.is_set

end
