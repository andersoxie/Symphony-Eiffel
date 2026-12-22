note
	description: "Restore the workflow inside the reload diagnostic and simulate a late GET."

class
	SYM_TEST_RELOAD_LOGGER

inherit
	SYM_LOGGER
		redefine
			log
		end

create
	make_stdout

feature -- Fixture

	observe (a_file: RAW_FILE; a_source: STRING_8; a_guard: FUNCTION [BOOLEAN])
		do
			restore := agent restore_and_check (a_file, a_source, a_guard)
			diagnostic := Void
			revoked := False
		end

	diagnostic: detachable STRING_32

	revoked: BOOLEAN

	log (a_level, a_event, a_message: READABLE_STRING_GENERAL;
		a_context: detachable SYM_LOG_CONTEXT; a_fields: detachable JSON_OBJECT)
		do
			if (a_event.same_string ("workflow_reload_failed") or else a_event.same_string ("workflow_rejected"))
				and then attached restore as action
			then
				diagnostic := a_event.to_string_32
				action.call (Void)
				restore := Void
			end
		end

feature {NONE} -- Implementation

	restore: detachable PROCEDURE

	restore_and_check (a_file: RAW_FILE; a_source: STRING_8; a_guard: FUNCTION [BOOLEAN])
		do
			a_file.open_write
			a_file.put_string (a_source)
			a_file.close
			revoked := not a_guard.item ([])
		end

end
