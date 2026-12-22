note
	description: "Capture the same pre-POST guard used for an in-flight issue refresh."

class
	SYM_TEST_COMPLETION_PUBLISHER

inherit
	SYM_COMPLETION_PUBLISHER
		redefine
			publish
		end

create
	make

feature -- Fixture

	post_guard (a_config: SYM_CONFIG): FUNCTION [BOOLEAN]
			-- Capture before starting the consumer or triggering a reload.
		do
			Result := agent is_current (a_config, revision)
		end

	launch_guard: FUNCTION [BOOLEAN]
		do
			Result := agent revision_is_current (revision)
		end

	delivery_count: INTEGER

	last_answer: detachable STRING_32

feature {NONE} -- Offline delivery

	publish (a_job: like jobs.item)
		do
			delivery_count := delivery_count + 1
			last_answer := a_job.answer
		end

end
