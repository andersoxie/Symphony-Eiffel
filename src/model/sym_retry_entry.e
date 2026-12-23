note
	description: "Scheduled retry state for one issue."

class
	SYM_RETRY_ENTRY

create
	make

feature {NONE} -- Initialization

	make (a_issue_id, a_identifier, a_workspace_identifier: READABLE_STRING_GENERAL;
		a_workspace_config: detachable SYM_CONFIG; a_attempt: INTEGER; a_due_at_ms: INTEGER_64; a_error: detachable READABLE_STRING_GENERAL)
		require
			issue_id_present: not a_issue_id.is_empty
			identifier_present: not a_identifier.is_empty
			workspace_identifier_present: not a_workspace_identifier.is_empty
			attempt_positive: a_attempt >= 1
			non_negative_deadline: a_due_at_ms >= 0
		do
			issue_id := a_issue_id.to_string_32.twin
			identifier := a_identifier.to_string_32.twin
			workspace_identifier := a_workspace_identifier.to_string_32.twin
			workspace_config := a_workspace_config
			attempt := a_attempt
			due_at_ms := a_due_at_ms
			if attached a_error as v then error := v.to_string_32.twin end
		ensure
			issue_id_set: issue_id.same_string_general (a_issue_id)
			identifier_set: identifier.same_string_general (a_identifier)
			workspace_identifier_set: workspace_identifier.same_string_general (a_workspace_identifier)
			workspace_config_set: workspace_config = a_workspace_config
			attempt_set: attempt = a_attempt
			due_at_set: due_at_ms = a_due_at_ms
			error_set:
				(attached a_error as source and then attached error as stored and then stored.same_string_general (source)) or else
				(a_error = Void and then error = Void)
		end

feature -- Access

	issue_id: STRING_32

	identifier: STRING_32
			-- Best-effort current human identifier for status.

	workspace_identifier: STRING_32
			-- Immutable identifier of the workspace owned by the previous attempt.

	workspace_config: detachable SYM_CONFIG
			-- The dispatch root and cleanup hook, while this retry owns cleanup.
			-- Void before a successful launch or after another issue took over.

	attempt: INTEGER

	due_at_ms: INTEGER_64

	error: detachable STRING_32

feature {SYM_ORCHESTRATOR} -- Workspace handoff

	release_workspace
		require
			owns_cleanup: workspace_config /= Void
		do
			workspace_config := Void
		ensure
			released: workspace_config = Void
			schedule_preserved: attempt = old attempt and due_at_ms = old due_at_ms
			identity_preserved: issue_id = old issue_id and workspace_identifier = old workspace_identifier
		end

invariant
	issue_id_present: not issue_id.is_empty
	identifiers_present: not identifier.is_empty and not workspace_identifier.is_empty
	positive_attempt: attempt >= 1
	non_negative_deadline: due_at_ms >= 0

end
