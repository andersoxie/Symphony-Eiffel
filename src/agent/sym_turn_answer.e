note
	description: "Selects the final assistant message from one Codex turn."

class
	SYM_TURN_ANSWER

create
	make

feature {NONE} -- Initialization

	make (a_thread_id, a_turn_id: STRING_32)
		do
			thread_id := a_thread_id.twin
			turn_id := a_turn_id.twin
		end

feature -- Completed items

	text: detachable STRING_32
			-- Candidate answer. Only publish after successful turn completion.

	record_item (a_notification: JSON_OBJECT)
			-- Accept only synchronous agent messages from this turn. Older models
			-- omit the phase, so use their last message until an explicit final answer.
		do
			if attached json.object (a_notification, "params") as params and then
				attached json.string (params, "threadId") as thread and then thread_id.same_string (thread) and then
				attached json.string (params, "turnId") as turn and then turn_id.same_string (turn) and then
				attached json.object (params, "item") as item and then
				attached json.string (item, "type") as kind and then kind.same_string ("agentMessage") and then
				(not item.has_key ("delivery") or else attached {JSON_NULL} item.item ("delivery"))
			then
				if attached json.string (item, "phase") as phase and then phase.same_string ("final_answer") then
					has_final_answer := True
					text := visible_text (item)
				elseif not has_final_answer and then (not item.has_key ("phase") or else attached {JSON_NULL} item.item ("phase")) then
					text := visible_text (item)
				end
			end
		end

feature {NONE} -- Implementation

	visible_text (a_item: JSON_OBJECT): detachable STRING_32
		do
				-- An explicit moderation decision must authorize display.
			if not a_item.has_key ("moderation") or else attached {JSON_NULL} a_item.item ("moderation") or else
				(attached json.object (a_item, "moderation") as moderation and then
				attached json.object (moderation, "display") as display and then
				attached json.string (display, "mode") as mode and then mode.same_string ("show"))
			then
				if attached json.string (a_item, "text") as value then
					Result := {SYM_STRINGS}.unicode_scalars (value)
				end
			end
		end

	thread_id, turn_id: STRING_32

	has_final_answer: BOOLEAN

	json: SYM_JSON once create Result end

end
