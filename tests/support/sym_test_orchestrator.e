note
	description: "Drive service lifecycle transitions without starting a polling loop."

class
	SYM_TEST_ORCHESTRATOR

inherit
	SYM_ORCHESTRATOR
		export
			{TEST_SYM_ORCHESTRATOR} reload_workflow
		end

create
	make

feature -- Fixture

	install_publisher (a_publisher: SYM_TEST_COMPLETION_PUBLISHER)
		do
			publisher := a_publisher
		end

end
