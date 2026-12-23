"""Check that slow GitHub reads and comments neither cause false stalls nor mask real ones."""

import argparse
import json
import os
from pathlib import Path
import subprocess
import tempfile


ROOT = Path(__file__).resolve().parents[1]
DEFAULT_EXE = ROOT / ".build/ubuntu/eiffel/EIFGENs/symphony/W_code/symphony"
WORKFLOW = """---
tracker:
  kind: github
  provider:
    repository: offline/project
    comment_on_completion: true
  active_states: [open]
  terminal_states: [closed]
workspace:
  root: ./workspaces
agent:
  max_turns: 2
  max_concurrent_agents: 2
codex:
  command: /bin/bash ../../mock.sh
  turn_timeout_ms: 25000
  stall_timeout_ms: 1500
---
Handle {{ issue.identifier }}
"""
GH = r'''#!/usr/bin/python3
import json
from pathlib import Path
import sys
import time

def verify_stopped():
    # Inspect the actual app-server before returning to Symphony. The scheduler
    # logs worker_stopped_by_reconciliation only after joining the worker.
    pid = int(Path("active-pid").read_text())
    try:
        state = Path(f"/proc/{pid}/stat").read_text().rsplit(")", 1)[1].split()[0]
    except FileNotFoundError:
        return
    if state != "Z":
        sys.exit(5)

issues = [dict(id=n, number=n, title="Offline test", state="open", labels=[]) for n in (37, 38)]
if sys.argv[1] == "api":
    for issue in issues:
        if "/repos/offline/project/issues/" + str(issue["number"]) in sys.argv:
            print(json.dumps(issue))
            break
    else:
        if Path("slow-get").exists() and Path("ready").exists() and not Path("reading").exists():
            # #37 is done and #38 is in a turn, so only reconciliation can make this call.
            Path("reading").touch()
            time.sleep(int(Path("slow-get").read_text()))
            if Path("silence").exists():
                verify_stopped()
            Path("read-complete").touch()
        print(json.dumps([issues]))
elif sys.argv[1:3] == ["issue", "comment"]:
    number = sys.argv[3]
    with open("attempts", "a") as out:
        print(number, file=out)
    if Path(sys.argv[-1]).read_text() != "Answer " + number:
        sys.exit(1)
    if number == "37":
        Path("posting").touch()
        # Start the delay when #38 either finishes turn one or begins its silence.
        for _ in range(500):
            if Path("ready").exists():
                break
            time.sleep(.01)
        else:
            sys.exit(2)
        delay = int(Path("delay").read_text())
        time.sleep(delay)
        if delay and Path("silence").exists():
            verify_stopped()
else:
    sys.exit(3)
'''
CODEX = r'''set -eu
turn=0
while IFS= read -r line; do
  case "$line" in
    *'"method":"initialize"'*)
      if [[ -f ../../slow-handshake ]]; then /bin/sleep 1; fi
      echo '{"id":1,"result":{}}' ;;
    *'"method":"thread/start"'*)
      if [[ -f ../../slow-handshake ]]; then /bin/sleep 1; fi
      echo '{"id":2,"result":{"thread":{"id":"offline"}}}' ;;
    *'"method":"turn/start"'*)
      turn=$((turn+1))
      number=37
      if [[ $line == *"#38"* ]]; then number=38; fi
      printf '{"id":3,"result":{"turn":{"id":"%d"}}}\n' "$turn"
      if [[ $number == 38 && $turn == 1 ]]; then
        for _ in {1..100}; do
          if [[ -f ../../posting ]]; then break; fi
          echo '{"method":"heartbeat","params":{}}'
          /bin/sleep .1
        done
        [[ -f ../../posting ]]
        if [[ -f ../../slow-get ]]; then
          : > ../../ready
          for _ in {1..100}; do
            if [[ -f ../../reading ]]; then break; fi
            echo '{"method":"heartbeat","params":{}}'
            /bin/sleep .1
          done
          [[ -f ../../reading ]]
          if [[ ! -f ../../silence ]]; then
            # Stay active beyond the stall timeout, then wait for the busy tracker
            # between turns. Neither the heartbeats nor the wait should cause a stall.
            for _ in {1..12}; do
              echo '{"method":"heartbeat","params":{}}'
              /bin/sleep .25
            done
          fi
        fi
        if [[ -f ../../noise ]]; then
          # A diagnostic, a stray reply and a malformed method are not heartbeats.
          : > ../../ready
          for _ in {1..16}; do
            echo '{}'
            echo '{"id":99,"result":{"text":"PRIVATE_NOISE"}}'
            echo '{"method":"   ","params":{}}'
            /bin/sleep .25
          done
          : > ../../resumed
        fi
        if [[ -f ../../silence ]]; then
          # Stay inside this active turn. Bash's timed read avoids a sleeping child.
          echo $$ > ../../active-pid
          : > ../../ready
          IFS= read -r -t "$(<../../silence)" unexpected || :
          : > ../../resumed
        fi
      elif [[ $number == 38 && -f ../../silent ]]; then
        # A silent continuation must still be cancelled by the stall timer.
        continue
      fi
      printf '{"method":"item/completed","params":{"threadId":"offline","turnId":"%d","item":{"type":"agentMessage","phase":"final_answer","text":"Answer %d"}}}\n' "$turn" "$number"
      printf '{"method":"turn/completed","params":{"threadId":"offline","turn":{"id":"%d","status":"completed"}}}\n' "$turn"
      if [[ $number == 38 && $turn == 1 ]]; then : > ../../ready; fi ;;
  esac
done
'''


def exercise(executable, mode, delay, silence):
    with tempfile.TemporaryDirectory(prefix="symphony-stalls-") as temp:
        root = Path(temp)
        slow_get = mode in ("stall-read", "active-read")
        if slow_get:
            (root / "slow-get").write_text(str(delay))
        (root / "delay").write_text(str(0 if slow_get else delay))
        if silence:
            (root / "silence").write_text(str(silence))
        if mode in ("silent", "noise"):
            (root / mode).touch()
        if mode == "active-read":
            # The two handshake replies each arrive on time. Together they take over 1.5 s.
            (root / "slow-handshake").touch()
        workflow = WORKFLOW.replace("stall_timeout_ms: 1500", "stall_timeout_ms: 0") if mode == "disabled" else WORKFLOW
        (root / "WORKFLOW.md").write_text(workflow)
        (root / "mock.sh").write_text(CODEX)
        (root / "gh").write_text(GH)
        (root / "gh").chmod(0o700)
        env = dict(PATH=temp, HOME=temp, TMPDIR=temp, LANG="C.UTF-8", SYMPHONY_BASH="/bin/bash")
        result = subprocess.run([executable, "--once"], cwd=root, env=env, text=True, timeout=40,
                                stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
        events = [json.loads(line) for line in result.stdout.splitlines() if line.startswith("{")]
        completed = [e for e in events if e["event"] == "worker_completed"]
        stops = [e for e in events if e["event"] == "worker_stopped_by_reconciliation"]
        posted = [e for e in events if e["event"] == "github_comment_posted"]
        attempts = (root / "attempts").read_text().splitlines() if (root / "attempts").exists() else []
        stalled = mode in ("silent", "noise") or (silence > 0 and mode != "disabled")
        expected = ["37"] if stalled else ["37", "38"]
        if (result.returncode or attempts != expected or len(completed) != len(expected)
                or "PRIVATE_NOISE" in result.stdout
                or (mode == "noise" and not any(e["event"] == "other_message" for e in events))
                or len(posted) != len(expected) or len(stops) != int(stalled)
                or any(root.glob("symphony-comment-*")) or (root / "resumed").exists() != (mode == "disabled")
                or (root / "read-complete").exists() != slow_get
                or any(e["message"] != "codex stall timeout" or not e["issue_identifier"].endswith("#38")
                       for e in stops)):
            raise ValueError(f"{mode}: unexpected comments {attempts} or worker outcomes\n{result.stdout}")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("executable", type=Path, nargs="?", default=DEFAULT_EXE)
    args = parser.parse_args()
    if os.name != "posix":
        parser.error("This test uses Ubuntu shell fixtures.")
    for case, delay, silence in (("fast", 0, 0), ("slow", 3, 0), ("silent", 0, 0),
                                 ("stall-fast", 0, 5), ("stall-slow", 7, 5), ("stall-long", 7, 17),
                                 ("stall-read", 7, 5), ("active-read", 7, 0), ("disabled", 0, 3),
                                 ("noise", 0, 0)):
        exercise(args.executable.resolve(strict=True), case, delay, silence)
        print(f"Concurrent completion check passed ({case}).")
