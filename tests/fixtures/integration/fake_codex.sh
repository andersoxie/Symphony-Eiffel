#!/usr/bin/env bash
set -u

if [[ ! -s .fake-before-run ]]; then
  echo 'Missing before_run hook output in the issue workspace' >&2
  exit 1
fi

turn_number=0
waiting_for_tool_response=0
descendant_started=0
while IFS= read -r line; do
  case "$line" in
    *'"method":"initialize"'*)
      if [[ $PWD == */MOCK-INITIALIZE-EXIT ]]; then
        echo 'SYMPHONY_PROTOCOL_SECRET_SENTINEL' >&2
        exit 42
      fi
      if [[ "$descendant_started" -eq 0 && $PWD != */MOCK-*-EXIT && $PWD != */MOCK-UNKNOWN-REQUEST ]]; then
        if [[ -n ${SYMPHONY_MOCK_LIFETIME:-} ]]; then
          # The Ubuntu verifier keeps the writer open through its process check.
          exec 3<"$SYMPHONY_MOCK_LIFETIME" || exit 1
          IFS= read -r _ <&3 &
        else
          sleep 300 &
        fi
        descendant_pid=$!
        if [[ $OSTYPE == msys* || $OSTYPE == cygwin* ]]; then
          # The PowerShell verifier looks up the native Windows PID.
          descendant_pid=$(<"/proc/$descendant_pid/winpid") || exit 1
        fi
        printf '%s\n' "$descendant_pid" > .fake-descendant.pid
        descendant_started=1
        if [[ -n ${SYMPHONY_MOCK_LIFETIME:-} ]]; then
          # Synchronize the workers that run turns before any of them can finish.
          printf '%s\n' "$$" > .fake-server.pid
          while :; do
            peers=(../*/.fake-server.pid)
            (( ${#peers[@]} >= ${SYMPHONY_MOCK_WORKERS:-1} )) && break
            IFS= read -r -t 0.05 _ <&3
            (( $? > 128 )) || exit 1  # Timeout retries. EOF means the verifier exited.
          done
        fi
      fi
      printf '%s\n' '{"id":1,"result":{"serverInfo":{"name":"fake-codex","version":"test"}}}'
      ;;
    *'"method":"thread/start"'*)
      if [[ $PWD == */MOCK-THREAD-EXIT ]]; then
        echo 'SYMPHONY_PROTOCOL_SECRET_SENTINEL' >&2
        exit 43
      fi
      if [[ $PWD == */MOCK-UNKNOWN-REQUEST ]]; then
        # A queued thread response must not erase the rejection or leak the server's method.
        printf '%s\n' '{"id":2,"method":"rateLimit/SYMPHONY_PROTOCOL_SECRET_SENTINEL","params":{}}'
      fi
      printf '%s\n' '{"id":2,"result":{"thread":{"id":"thread-mock"}}}'
      ;;
    *'"method":"turn/start"'*)
      if [[ $PWD == */MOCK-TURN-EXIT ]]; then
        echo 'SYMPHONY_PROTOCOL_SECRET_SENTINEL' >&2
        exit 44
      fi
      if [[ "$waiting_for_tool_response" -eq 1 ]]; then
        echo 'Received turn/start while the main turn is still waiting for its tool response' >&2
        exit 9
      fi
      turn_number=$((turn_number + 1))
      if [[ "$turn_number" -eq 1 ]]; then
        # Both endpoints may use id 3. Require a reply before acknowledging turn/start.
        printf '%s\n' '{"id":3,"method":"item/tool/call","params":{"tool":"SYMPHONY_PROTOCOL_SECRET_SENTINEL"}}'
        if ! IFS= read -r reply || [[ "$reply" != *'"id":3'* || "$reply" != *'"success":false'* ]]; then
          echo 'Expected a rejection of the numeric tool request' >&2
          exit 9
        fi
      fi
      printf '{"id":3,"result":{"turn":{"id":"turn-%s"}}}\n' "$turn_number"
      if [[ "$turn_number" -eq 1 ]]; then
        printf '%s\n' '{"payload":{"token":"SYMPHONY_PROTOCOL_SECRET_SENTINEL"}}'
        # The helper finishes first. The main turn still needs the tool response below.
        printf '%s\n' '{"method":"turn/completed","params":{"threadId":"thread-helper","turn":{"id":"helper-turn","status":"completed"}}}'
        printf '%s\n' '{"method":"turn/cancelled","params":{"threadId":"thread-helper","turnId":"turn-1"}}'
      else
        # A late notification for the first main turn must not end the second.
        printf '%s\n' '{"method":"turn/completed","params":{"threadId":"thread-mock","turn":{"id":"turn-1","status":"completed"}}}'
      fi
      printf '{"method":"thread/tokenUsage/updated","params":{"threadId":"thread-mock","turnId":"turn-%s","tokenUsage":{"last":{"cachedInputTokens":0,"inputTokens":1,"outputTokens":2,"reasoningOutputTokens":0,"totalTokens":3},"total":{"cachedInputTokens":0,"inputTokens":%s,"outputTokens":2,"reasoningOutputTokens":0,"totalTokens":%s}}}}\n' "$turn_number" "$turn_number" "$((turn_number + 2))"
      if [[ "$turn_number" -eq 1 ]]; then
        printf '%s\n' '{"method":"account/rateLimits/updated","params":{"rateLimits":{"planType":"plus","primary":{"usedPercent":7}}}}'
      fi
      if [[ "$turn_number" -eq 1 ]]; then
        # A denied action leaves the main turn free to do other work.
        for item in commandExecution fileChange; do
          printf '{"id":"approval-%s","method":"item/%s/requestApproval","params":{"threadId":"thread-mock","turnId":"turn-1","itemId":"item-%s"}}\n' "$item" "$item" "$item"
          if ! IFS= read -r reply || [[ "$reply" != *"\"id\":\"approval-$item\""* || "$reply" != *'"decision":"decline"'* ]]; then
            echo "Expected a decline for $item" >&2
            exit 9
          fi
        done
        waiting_for_tool_response=1
        printf '%s\n' '{"id":"tool-1","method":"item/tool/call","params":{"tool":"not-implemented","arguments":{}}}'
      else
        status_field=',"status":"completed"'
        if [[ $PWD == */MOCK-MISSING-STATUS ]]; then
          status_field=''
        fi
        printf '{"method":"turn/completed","params":{"threadId":"thread-mock","turn":{"id":"turn-%s"%s}}}\n' "$turn_number" "$status_field"
        exit 0
      fi
      ;;
    *)
      if [[ "$waiting_for_tool_response" -eq 1 ]]; then
        if [[ "$line" == *'"id":"tool-1"'* && "$line" == *'"success":false'* && "$line" == *'"contentItems"'* && "$line" == *'"type":"inputText"'* ]]; then
          waiting_for_tool_response=0
          printf '%s\n' '{"method":"turn/completed","params":{"threadId":"thread-mock","turn":{"id":"turn-1","status":"completed"}}}'
        else
          printf '%s\n' 'invalid unsupported-tool response' >&2
          exit 9
        fi
      fi
      ;;
  esac
done
