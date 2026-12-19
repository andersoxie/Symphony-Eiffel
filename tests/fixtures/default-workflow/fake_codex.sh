#!/usr/bin/env bash
set -eu

# Exercise the real workflow's Bash expansion, including installations under Program Files.
[[ ${!#} == "shell_environment_policy.set.SYMPHONY_BASH=$(cygpath -m "${SYMPHONY_BASH:-$BASH}")" ]]
while IFS= read -r line; do
  case "$line" in
    *'"method":"initialize"'*)
      echo '{"id":1,"result":{"serverInfo":{"name":"offline","version":"mock"}}}' ;;
    *'"method":"thread/start"'*)
      echo '{"id":2,"result":{"thread":{"id":"offline"}}}' ;;
    *'"method":"turn/start"'*)
      [[ "$line" == *'symphony-eiffel#37'* && "$line" == *'.symphony-publish.json'* ]]
      if [[ $MOCK_RUN == overlapping_id ]]; then
        # The server can use the same ID while our turn/start is outstanding.
        echo '{"id":3,"method":"item/tool/call","params":{"tool":"not-implemented","arguments":{}}}'
        IFS= read -r reply
        [[ "$reply" == *'"id":3'* && "$reply" == *'"success":false'* ]]
      elif [[ $MOCK_RUN == telemetry_request ]]; then
        # A queued acknowledgement must not hide an unsupported request.
        echo '{"id":3,"method":"thread/tokenUsage/updated","params":{}}'
      fi
      echo '{"id":3,"result":{"turn":{"id":"one"}}}'
      status=completed
      if [[ $MOCK_RUN == failed || $MOCK_RUN == completion_request || $MOCK_RUN == unlabelled || $MOCK_RUN == push || $MOCK_RUN == turn_* ]]; then
        echo "$MOCK_RUN" > repository/selected.txt
        echo 'leave this local' > repository/unrelated.txt
        printf '{"attempt":"%s","files":["selected.txt"],"title":"Fix issue","summary":"Updated file","tests":"Passed"}' \
          "$(<repository/.git/symphony-attempt)" > .symphony-publish.json
        if [[ $MOCK_RUN == failed ]]; then status=failed; fi
        if [[ $MOCK_RUN == unlabelled ]]; then
          : > ../../unlabelled
        fi
        if [[ $MOCK_RUN == turn_* ]]; then
          : > ../../turn-ready
          while [[ -f ../../pause-turn ]]; do sleep 0.05; done
        fi
      fi
      icon='📁'
      if [[ $MOCK_RUN == retry ]]; then icon='\ud83d\udcc1'; fi
      printf '{"method":"item/completed","params":{"threadId":"offline","turnId":"one","item":{"type":"agentMessage","phase":"final_answer","text":"OFFLINE_ANSWER %s"}}}\n' "$icon"
      if [[ $MOCK_RUN == completion_request ]]; then
        # A request bearing a notification's name cannot authorize publication.
        echo '{"id":"server-3","method":"turn/completed","params":{"threadId":"offline","turn":{"id":"one","status":"completed"}}}'
        status=failed
      fi
      printf '{"method":"turn/completed","params":{"threadId":"offline","turn":{"id":"one","status":"%s"}}}\n' "$status" ;;
  esac
done
