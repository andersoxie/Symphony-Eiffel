note
	description: "Spawn Symphony's Linux children without executing Eiffel runtime code after fork."

class
	SYM_LINUX_PROCESS_MANAGER

inherit
	PROCESS_UNIX_PROCESS_MANAGER
		redefine
			spawn_nowait
		end

create {SYM_PLATFORM_PROCESS}
	make

feature {SYM_PLATFORM_PROCESS} -- Configuration

	set_logger (a_logger: SYM_LOGGER)
		do
			logger := a_logger
		end

feature {NONE} -- Logging

	logger: SYM_LOGGER
		attribute
			Result := {SYM_LOGGER}.default_logger
		end

feature {BASE_PROCESS_IMP} -- Process management

	spawn_nowait (a_control_terminal: BOOLEAN; a_environment: detachable HASH_TABLE [READABLE_STRING_GENERAL, READABLE_STRING_GENERAL]; a_new_group: BOOLEAN)
			-- Symphony changes the cwd via its child-side launcher. Keep the
			-- parent ends of the stock pipes for PROCESS_IMP's listener threads.
		local
			argv: MANAGED_POINTER
			caught: detachable EXCEPTION
			envp: detachable MANAGED_POINTER
			environment_entries: ARRAYED_LIST [STRING_32]
			input_fd, output_fd, error_fd: INTEGER
			failed: BOOLEAN
		do
			if not failed then
				process_id := -1
				argv := native_vector (built_argument_list)
				if attached a_environment as entries and then not entries.is_empty then
					create environment_entries.make (entries.count)
					across entries as entry loop
						environment_entries.extend (entry.key.to_string_32 + "=" + entry.item.to_string_32)
					end
					envp := native_vector (environment_entries)
				end
				open_files_and_pipes
				input_fd := -1
				output_fd := -1
				error_fd := -1
				if attached shared_input_unnamed_pipe as stdin_pipe then
					input_fd := stdin_pipe.read_descriptor
				elseif attached in_file as input_file then
					input_fd := input_file.descriptor
				end
				if attached shared_output_unnamed_pipe as stdout_pipe then
					output_fd := stdout_pipe.write_descriptor
				elseif attached out_file as output_file then
					output_fd := output_file.descriptor
				end
				if error_same_as_output then
					error_fd := if output_fd >= 0 then output_fd else stdout_descriptor end
				elseif attached shared_error_unnamed_pipe as stderr_pipe then
					error_fd := stderr_pipe.write_descriptor
				elseif attached err_file as error_file then
					error_fd := error_file.descriptor
				end
				if (input_piped implies input_fd >= 0) and (output_piped implies output_fd >= 0) and
					(error_piped implies error_fd >= 0)
				then
					process_id := c_spawn (argv.item, if attached envp as env then env.item else default_pointer end,
						input_fd, output_fd, error_fd, a_new_group)
				end
				if process_id > 0 then
					setup_parent_process_files
				else
					close_failed_redirections
				end
				set_is_executing (process_id > 0)
			end
		rescue
			caught := {EXCEPTION_MANAGER}.last_exception
			if process_id > 0 then
				terminate_hard (a_new_group)
				wait_for_process (process_id, True)
			end
			close_failed_redirections
			process_id := -1
			set_is_executing (False)
			logger.error_captured_exception_type ("linux_process_spawn_failed", caught)
			failed := True
			retry
		end

feature {NONE} -- Failed launch

	close_failed_redirections
			-- No listeners take ownership after a failed spawn.
		do
			if attached shared_input_unnamed_pipe as stdin_pipe then stdin_pipe.close end
			if attached shared_output_unnamed_pipe as stdout_pipe then stdout_pipe.close end
			if attached shared_error_unnamed_pipe as stderr_pipe then stderr_pipe.close end
			if attached in_file as input_file and then not input_file.is_closed then input_file.close end
			if attached out_file as output_file and then not output_file.is_closed then output_file.close end
			if attached err_file as error_file and then not error_file.is_closed then error_file.close end
		end

feature {NONE} -- Native arguments

	native_vector (a_values: ITERABLE [READABLE_STRING_GENERAL]): MANAGED_POINTER
			-- A NULL-terminated char ** and its NUL-terminated strings, all
			-- owned by a single buffer until posix_spawn has copied them.
		local
			values: ARRAYED_LIST [NATIVE_STRING]
			value: NATIVE_STRING
			storage_bytes, pointer_bytes: INTEGER_64
			data_offset, pointer_offset, value_bytes: INTEGER
			address: POINTER
		do
			create values.make (8)
			across a_values as text_value loop
				create value.make (text_value.item)
				values.extend (value)
				storage_bytes := storage_bytes + value.bytes_count + 1
			end
			pointer_bytes := (values.count.to_integer_64 + 1) * {PLATFORM}.pointer_bytes
			storage_bytes := storage_bytes + pointer_bytes
			if storage_bytes > {INTEGER}.max_value then
				(create {EXCEPTIONS}).raise ("Process argument vector is too large")
			end
			data_offset := pointer_bytes.to_integer_32
			create Result.make (storage_bytes.to_integer_32)
			across values as native_value loop
				address := Result.item + data_offset
				Result.put_pointer (address, pointer_offset)
				value_bytes := native_value.item.bytes_count + 1
				address.memory_copy (native_value.item.item, value_bytes)
				data_offset := data_offset + value_bytes
				pointer_offset := pointer_offset + {PLATFORM}.pointer_bytes
			end
			Result.put_pointer (default_pointer, pointer_offset)
		end

	c_spawn (argv, envp: POINTER; stdin_fd, stdout_fd, stderr_fd: INTEGER; new_group: BOOLEAN): INTEGER
		external "C inline use <sym_linux_spawn.h>"
		alias "[
			#ifdef __linux__
				return sym_linux_spawn((char *const *)$argv, (char *const *)$envp,
					$stdin_fd, $stdout_fd, $stderr_fd, $new_group);
			#else
				return -1;
			#endif
		]"
		end

end
