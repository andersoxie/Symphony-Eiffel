note
	description: "Inactivity deadline for one worker's app-server handshake and active turns."

class
	SYM_CODEX_STALL_TIMER

create
	make

feature {NONE} -- Initialization

	make (a_timeout_ms: INTEGER_64)
		do
			create timeout_lock.make
			timeout_ms := a_timeout_ms
		end

feature -- Workflow reload

	set_timeout (a_timeout_ms: INTEGER_64)
			-- The scheduler may replace the limit while a worker is reading.
		local
			locked: BOOLEAN
		do
			timeout_lock.lock
			locked := True
			timeout_ms := a_timeout_ms
			timeout_lock.unlock
			locked := False
		rescue
			if locked then timeout_lock.unlock end
		end

feature -- Worker

	record_activity (a_now_ms: INTEGER_64)
			-- Only the worker updates its clock. A later error event cannot undo a stall.
		do
				-- A notification buffered between turns cannot shorten a new window.
			last_activity_ms := last_activity_ms.max (a_now_ms)
		end

	check_expired (a_now_ms: INTEGER_64): BOOLEAN
			-- Called from the app-server read loop, never while waiting for the tracker.
		local
			locked: BOOLEAN
		do
			timeout_lock.lock
			locked := True
			if timeout_ms > 0 and then a_now_ms - last_activity_ms > timeout_ms then
				detected := True
			end
			timeout_lock.unlock
			locked := False
			Result := detected
		rescue
			if locked then timeout_lock.unlock end
		end

	detected: BOOLEAN
			-- Sticky for the lifetime of the attempt. The scheduler reads it after join.

feature {NONE} -- State

	timeout_lock: MUTEX

	timeout_ms, last_activity_ms: INTEGER_64

end
