note
	description: "Selects an implementation-supported tracker adapter."

class
	SYM_TRACKER_FACTORY

feature -- Result

	last_error: detachable SYM_ERROR

feature -- Factory

	new_adapter (a_config: SYM_CONFIG): detachable SYM_TRACKER_ADAPTER
		require
			config_valid: a_config.is_valid
		do
			Result := new_adapter_with_logger (a_config, {SYM_LOGGER}.default_logger)
		ensure
			complete_result: (Result /= Void) /= (last_error /= Void)
			adapter_validated: attached Result as adapter_result implies adapter_result.last_call_succeeded
			supported_result: attached Result as adapter_result implies is_supported (adapter_result.kind)
		end

	new_adapter_with_logger (a_config: SYM_CONFIG; a_logger: SYM_LOGGER): detachable SYM_TRACKER_ADAPTER
		require
			config_valid: a_config.is_valid
		local
			memory: SYM_MEMORY_TRACKER
			file_tracker: SYM_JSON_FILE_TRACKER
			github: SYM_GITHUB_TRACKER
		do
			last_error := Void
			if a_config.tracker_kind.is_case_insensitive_equal ("memory") then
				create memory.make
				memory.validate_config (a_config)
				if memory.last_call_succeeded then Result := memory else last_error := memory.last_error end
			elseif a_config.tracker_kind.is_case_insensitive_equal ("json_file") then
				create file_tracker.make
				file_tracker.validate_config (a_config)
				if file_tracker.last_call_succeeded then Result := file_tracker else last_error := file_tracker.last_error end
			elseif a_config.tracker_kind.is_case_insensitive_equal ("github") then
				create github.make_with_logger (a_logger)
				github.validate_config (a_config)
				if github.last_call_succeeded then Result := github else last_error := github.last_error end
			else
				create last_error.make ("unsupported_tracker_kind", "Unsupported tracker.kind: " + a_config.tracker_kind)
			end
		ensure
			complete_result: (Result /= Void) /= (last_error /= Void)
			adapter_validated: attached Result as adapter_result implies adapter_result.last_call_succeeded
			supported_result: attached Result as adapter_result implies is_supported (adapter_result.kind)
		end

	is_supported (a_kind: READABLE_STRING_GENERAL): BOOLEAN
		do
			Result := a_kind.is_case_insensitive_equal ("memory") or else a_kind.is_case_insensitive_equal ("json_file") or else
				a_kind.is_case_insensitive_equal ("github")
		ensure
			definition: Result = (a_kind.is_case_insensitive_equal ("memory") or else
				a_kind.is_case_insensitive_equal ("json_file") or else a_kind.is_case_insensitive_equal ("github"))
		end

end
