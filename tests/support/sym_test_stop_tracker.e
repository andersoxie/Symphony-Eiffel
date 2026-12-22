note
	description: "Complete a stop request before returning an eligible candidate or retry."

class
	SYM_TEST_STOP_TRACKER

inherit
	SYM_MEMORY_TRACKER
		redefine
			fetch_issues_by_states, fetch_issues_by_ids
		end

create
	make_with_stop

feature {NONE} -- Setup

	make_with_stop (a_stop: PROCEDURE)
		do
			stop := a_stop
			make
			put (create {SYM_ISSUE}.make ("37", "37", "First", "open"))
			put (create {SYM_ISSUE}.make ("38", "38", "Second", "open"))
		end

	stop: PROCEDURE

feature -- Reads

	candidate_reads, retry_reads: INTEGER

	fetch_issues_by_states (a_states: LIST [STRING_32])
		do
			candidate_reads := candidate_reads + 1
			Precursor (a_states)
			stop.call (Void)
		end

	fetch_issues_by_ids (a_ids: LIST [STRING_32])
		do
			retry_reads := retry_reads + 1
			Precursor (a_ids)
			stop.call (Void)
		end

end
