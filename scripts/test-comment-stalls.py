"""Verify that slow GitHub comments never masquerade as a second Codex worker stalling."""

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
  turn_timeout_ms: 10000
  stall_timeout_ms: 1500
---
Handle {{ issue.identifier }}
"""
GH = r'''#!/usr/bin/python3
import json
from pathlib import Path
import sys
import time

issues = [dict(id=n, number=n, title="Offline test", state="open", labels=[]) for n in (37, 38)]
if sys.argv[1] == "api":
    for issue in issues:
        if "/repos/offline/project/issues/" + str(issue["number"]) in sys.argv:
            print(json.dumps(issue))
            break
    else:
        print(json.dumps([issues]))
elif sys.argv[1:3] == ["issue", "comment"]:
    number = sys.argv[3]
    if Path(sys.argv[-1]).read_text() != "Answer " + number:
        sys.exit(1)
    if number == "37":
        Path("posting").touch()
        # Hold the gateway while the other worker finishes its first turn.
        for _ in range(500):
            if Path("finished").exists():
                break
            time.sleep(.01)
        else:
            sys.exit(2)
        if Path("slow").exists():
            time.sleep(3)
    with open("comments", "a") as out:
        print(number, file=out)
else:
    sys.exit(3)
'''
CODEX = r'''set -eu
turn=0
while IFS= read -r line; do
  case "$line" in
    *'"method":"initialize"'*) echo '{"id":1,"result":{}}' ;;
    *'"method":"thread/start"'*) echo '{"id":2,"result":{"thread":{"id":"offline"}}}' ;;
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
      elif [[ $number == 38 && -f ../../silent ]]; then
        # A silent continuation must still be cancelled by the stall timer.
        continue
      fi
      printf '{"method":"item/completed","params":{"threadId":"offline","turnId":"%d","item":{"type":"agentMessage","phase":"final_answer","text":"Answer %d"}}}\n' "$turn" "$number"
      printf '{"method":"turn/completed","params":{"threadId":"offline","turn":{"id":"%d","status":"completed"}}}\n' "$turn"
      if [[ $number == 38 && $turn == 1 ]]; then : > ../../finished; fi ;;
  esac
done
'''


def exercise(executable, mode):
    with tempfile.TemporaryDirectory(prefix="symphony-stalls-") as temp:
        root = Path(temp)
        (root / mode).touch()
        (root / "WORKFLOW.md").write_text(WORKFLOW)
        (root / "mock.sh").write_text(CODEX)
        (root / "gh").write_text(GH)
        (root / "gh").chmod(0o700)
        env = dict(PATH=temp, HOME=temp, TMPDIR=temp, LANG="C.UTF-8", SYMPHONY_BASH="/bin/bash")
        result = subprocess.run([executable, "--once"], cwd=root, env=env, text=True, timeout=40,
                                stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
        events = [json.loads(line) for line in result.stdout.splitlines() if line.startswith("{")]
        completed = [e for e in events if e["event"] == "worker_completed"]
        stops = [e for e in events if e["event"] == "worker_stopped_by_reconciliation"]
        comments = (root / "comments").read_text().splitlines() if (root / "comments").exists() else []
        expected = ["37"] if mode == "silent" else ["37", "38"]
        if (result.returncode or comments != expected or len(completed) != len(expected)
                or len(stops) != (mode == "silent") or any(root.glob("symphony-comment-*"))
                or any(e["message"] != "codex stall timeout" or not e["issue_identifier"].endswith("#38")
                       for e in stops)):
            raise ValueError(f"{mode}: unexpected comments {comments} or worker outcomes\n{result.stdout}")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("executable", type=Path, nargs="?", default=DEFAULT_EXE)
    args = parser.parse_args()
    if os.name != "posix":
        parser.error("This test uses Ubuntu shell fixtures.")
    for case in ("fast", "slow", "silent"):
        exercise(args.executable.resolve(strict=True), case)
        print(f"Concurrent completion check passed ({case}).")
