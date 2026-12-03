note
	description: "Windows process launcher provided by the Eiffel process library."

class
	SYM_PLATFORM_PROCESS

inherit
	PROCESS_IMP

create {SYM_SHELL_RUNNER}
	make

feature {SYM_SHELL_RUNNER} -- Configuration

	set_logger (a_logger: SYM_LOGGER)
			-- Windows uses the stock process manager, which has no Symphony rescue handlers.
		do
		end

end
