note
	testing: "execution/serial/symphony"

class
	TEST_SYM_WINDOWS_LAUNCH

inherit
	EQA_TEST_SET

feature -- Tests

	test_launch_serialization_and_recovery
			-- While one launcher is inside platform setup, a second thread can
			-- reach its start callback but must wait to perform its own setup.
		local
			first, second: SYM_TEST_LAUNCH_PROBE
			starting: SEMAPHORE
			other: WORKER_THREAD
		do
			if {PLATFORM}.is_windows then
				create starting.make (0)
				create second.make_probe (Void)
				second.set_on_start_handler (agent starting.post)
				create other.make (agent second.attempt)
				create first.make_probe (agent overlap_launch (other, starting))
				first.attempt
				assert ("first launch failed during setup", first.setup_failed)
				assert ("second launch reached start but could not finish setup", waited_for_setup)
				assert ("failed launch released the other thread", other.join_with_timeout (5_000) and then second.setup_failed)
			end
		end

feature {NONE} -- Synchronization

	waited_for_setup: BOOLEAN

	overlap_launch (a_other: WORKER_THREAD; a_starting: SEMAPHORE)
		local
			env: EXECUTION_ENVIRONMENT
			remaining: INTEGER
		do
			waited_for_setup := False
			a_other.launch
			if a_other.is_last_launch_successful then
				create env
				from remaining := 500 until remaining = 0 or else a_starting.try_wait loop
					env.sleep (10_000_000)
					remaining := remaining - 1
				end
				waited_for_setup := remaining > 0 and then not a_other.join_with_timeout (250)
			end
		end

end
