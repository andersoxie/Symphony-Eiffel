note
	description: "Provider-neutral tracker contract. Core orchestration never inspects provider payloads."

deferred class
	SYM_TRACKER_ADAPTER

feature -- Result

	last_issues: ARRAYED_LIST [SYM_ISSUE]
		deferred
		end

	last_error: detachable SYM_ERROR
		deferred
		end

	last_call_succeeded: BOOLEAN
		do
			Result := last_error = Void
		ensure
			definition: Result = (last_error = Void)
		end

feature -- Contract

	kind: STRING_32
		deferred
		ensure
			present: not Result.is_empty
		end

	validate_config (a_config: SYM_CONFIG)
		deferred
		ensure
			kind_mismatch_rejected:
				not a_config.tracker_kind.is_case_insensitive_equal (kind) implies last_error /= Void
		end

	fetch_issues_by_states (a_states: LIST [STRING_32])
		deferred
		ensure
			empty_short_circuit: a_states.is_empty implies last_issues.is_empty
			failure_has_no_issues: last_error /= Void implies last_issues.is_empty
		end

	fetch_issues_by_ids (a_ids: LIST [STRING_32])
		deferred
		ensure
			empty_short_circuit: a_ids.is_empty implies last_issues.is_empty
			failure_has_no_issues: last_error /= Void implies last_issues.is_empty
		end

	can_report_completion (a_config: SYM_CONFIG): BOOLEAN
			-- Do both the dispatch configuration and this adapter allow reporting?
		do
			Result := False
		ensure
			configured_kind_only: Result implies a_config.tracker_kind.is_case_insensitive_equal (kind)
		end

	report_completion (a_config: SYM_CONFIG; a_issue: SYM_ISSUE; a_text: STRING_32;
		a_workflow_is_current, a_revision_is_current: FUNCTION [BOOLEAN])
			-- Best-effort reporting for a completed attempt. Trackers are read-only by default.
			-- Check the file outside the launch slot, then recheck the in-memory revision inside it.
		do
		end

	secret_environment_names: ARRAYED_LIST [STRING_32]
		do
			create Result.make (0)
		ensure
			all_names_present: across Result as name_cursor all
				not name_cursor.item.is_empty
			end
		end

end
