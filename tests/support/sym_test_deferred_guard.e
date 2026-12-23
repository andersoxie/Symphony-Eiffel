note
	description: "Simulate an inconclusive membership query at the first close of a real process group."

class
	SYM_TEST_DEFERRED_GUARD

inherit
	SYM_PROCESS_GROUP_GUARD
		redefine
			close_when_empty
		end

create
	make

feature -- Control

	close_attempts: INTEGER

	close_when_empty
		do
			close_attempts := close_attempts + 1
			if close_attempts > 1 then Precursor end
		end

end
