note
	description: "Capture the same pre-POST guard used for an in-flight issue refresh."

class
	SYM_TEST_COMPLETION_PUBLISHER

inherit
	SYM_COMPLETION_PUBLISHER

create
	make

feature -- Fixture

	post_guard (a_config: SYM_CONFIG): FUNCTION [BOOLEAN]
			-- Capture before starting the consumer or triggering a reload.
		do
			Result := agent is_current (a_config, revision)
		end

end
