note
	description: "Concrete AutoTest root; avoids the unsupported all-classes/ANY test root."

class
	SYM_TEST_ROOT

create
	make

feature {NONE} -- Initialization

	make
		local
			core: TEST_SYM_CORE
			prompt: TEST_SYM_PROMPT_RENDERER
			yaml: TEST_SYM_YAML_PARSER
			github: TEST_SYM_GITHUB_TRACKER
			process_output: TEST_SYM_PROCESS_OUTPUT
			windows_launch: TEST_SYM_WINDOWS_LAUNCH
			gateway: TEST_SYM_TRACKER_GATEWAY
			service: TEST_SYM_ORCHESTRATOR
		do
			create core
			core.test_sha_256
			core.test_workspace_key_collision_resistance
			core.test_reset_incomplete_workspace_with_read_only_git_object
			core.test_jsonl_complete_line_limit
			core.test_drain_messages_on_exit
			core.test_app_server_request_ids
			core.test_reply_during_live_poll
			core.test_stall_timeout_reload
			core.test_handshake_deadline_after_slow_event
			core.test_stop_before_stall_diagnostic
			core.test_failed_app_server_writes
			core.test_cancel_before_hook_launch
			core.test_cancel_before_pending_recovery
			core.test_stall_during_event_delivery
			core.test_event_dispatch_backpressure
			core.test_turn_answer_selection
			core.test_rescued_exception_logging
			core.test_log_json_escaped_unicode
			core.test_runner_logs_hook_callback_exception
			core.test_runner_logs_workspace_marker_failure
			core.test_config_defaults
			core.test_concurrency_limits_by_state
			core.test_blank_workspace_root_is_rejected
			core.test_issue_codec_and_memory_tracker
			core.test_secret_native_ref_normalizes_to_null
			core.test_json_tracker_rejects_duplicate_identity
			core.test_rfc3339_offsets
			core.test_label_routing_uses_value_comparison
			core.test_retry_backoff_and_dispatch_order
			core.test_clock_rfc3339_shape

			create prompt
			prompt.test_fields_nested_values_indices_and_filters
			prompt.test_unicode_member_names
			prompt.test_json_control_characters
			prompt.test_if_else_and_blocker_loop
			prompt.test_null_attempt_and_empty_loop
			prompt.test_unknown_variable_fails
			prompt.test_unknown_filter_fails
			prompt.test_malformed_in_unselected_branch_fails

			create yaml
			yaml.test_generated_workflow_and_reload
			yaml.test_strict_workflow_utf_8
			yaml.test_block_hook_line_breaks
			yaml.test_quoted_hook_line_breaks
			yaml.test_workflow_shaped_document
			yaml.test_scalars_and_flow_collections
			yaml.test_block_scalar_styles_and_chomping
			yaml.test_rejects_malformed_documents

			create github
			github.test_configuration_invalidates_previous_source
			github.test_configuration_boundaries
			github.test_publisher_reservations
			github.test_comment_requires_opt_in_across_reloads
			github.test_strict_utf_8_responses
			github.test_comment_refresh_and_recovery
			github.test_comment_failure_cleanup_and_recovery
			github.test_paginated_snapshot_and_process_arguments
			github.test_refresh_failure_empty_recovery_and_missing_issue
			github.test_transport_and_payload_failures_are_atomic
			github.test_empty_reads_and_secret_environment_names
			github.test_codec_mapping_native_reference_and_pull_request_reset
			github.test_codec_rejects_malformed_required_fields_and_recovers
			github.test_replaced_tracker_logs_to_configured_sink

			create process_output
			process_output.test_default_capture_limit
			process_output.test_capture_boundaries_and_independent_streams
			process_output.test_overflow_is_sticky
			process_output.test_snapshot_independence
			process_output.test_named_executable_with_arguments_and_working_directory
			process_output.test_shell_runner_large_output_and_overflow
			process_output.test_shell_runner_timeout_and_reuse
			process_output.test_completion_waits_for_confirmed_exit
			process_output.test_completion_reaps_partial_launch
			process_output.test_hook_waits_for_confirmed_exit
			process_output.test_shell_runner_stops_child_before_logging_launch_failure

			create windows_launch
			windows_launch.test_launch_serialization_and_recovery
			windows_launch.test_revoked_comment_waiting_for_launch
			windows_launch.test_revoked_comment_after_preflight
			windows_launch.test_slow_comment_check_allows_other_launches
			windows_launch.test_cancel_during_app_server_launch

			create gateway
			gateway.test_secret_names_survive_adapter_replacements
			gateway.test_adapter_exception_then_recovery

			create service
			service.test_failed_reload_revokes_before_logging
			service.test_stop_drains_finished_worker_only
			service.test_stop_after_snapshot_before_join
			service.test_finalization_order
			service.test_delayed_rate_limit_callbacks
			service.test_stop_during_tracker_read
			service.test_scheduler_limits
			service.test_repository_override_across_reloads
			service.test_retry_cleanup_after_workspace_reload
			service.test_workspace_reassignment_across_snapshots
			service.test_terminal_cleanup_during_stop
			service.test_worker_finishes_while_stopped_poll_is_blocked

			io.put_string ("90 Eiffel tests passed.%N")
		end

end
