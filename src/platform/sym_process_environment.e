note
	description: "Preserve empty values when constructing a child process environment."

class
	SYM_PROCESS_ENVIRONMENT

inherit
	EXECUTION_ENVIRONMENT
		redefine
			separated_variables
		end

feature {NONE} -- Environment parsing

	separated_variables (a_var: STRING_32): detachable TUPLE [value: STRING_32; key: STRING_32]
			-- EiffelBase 25.02 skips NAME=. Dropping an empty GIT_CONFIG_VALUE_n
			-- while retaining its key and GIT_CONFIG_COUNT makes Git refuse to run.
		do
			Result := Precursor (a_var)
			if Result = Void and then a_var.count > 1 and then a_var.index_of ('=', 1) = a_var.count then
				Result := [{STRING_32} "", a_var.substring (1, a_var.count - 1)]
			end
		ensure then
			empty_value_kept: a_var.count > 1 and then a_var.index_of ('=', 1) = a_var.count implies
				attached Result as pair and then pair.value.is_empty
			valid_pair: attached Result as pair implies not pair.key.is_empty and then
				(pair.key + "=" + pair.value).same_string (a_var)
		end

end
