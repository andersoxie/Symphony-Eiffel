"""Exercise the Ubuntu completion queue with an in-flight POST during --once shutdown."""

import argparse
import json
import os
from pathlib import Path
import subprocess
import tempfile
import time


ROOT = Path(__file__).resolve().parents[1]
DEFAULT_EXE = ROOT / ".build/ubuntu/eiffel/EIFGENs/symphony/W_code/symphony"
WORKFLOW = """---
tracker:
  kind: github
  provider:
    repository: offline/project
    comment_on_completion: true
    request_timeout_ms: 10000
  required_labels: ["🚀 feature"]
  active_states: [open]
  terminal_states: [closed]
workspace:
  root: ./workspaces-🚀
agent:
  max_turns: 1
  max_concurrent_agents: 3
codex:
  command: /bin/bash ../../mock.sh
  turn_timeout_ms: 25000
---
Handle {{ issue.identifier }} | {{ issue.title | upcase }} | {{ issue.description | strip | downcase }} | {{ issue.labels | json }} | {{ '🚀' }}
"""

GH = r'''#!/usr/bin/python3
import json
import os
from pathlib import Path
import sys
import time

if sys.argv[1] == "api":
    issues = [dict(id=n, number=n, title="Title 🚀", body="  Body 🚀 ", state="open", labels=["🚀 feature"])
              for n in (37, 38, 39)]
    for issue in issues:
        if "/repos/offline/project/issues/" + str(issue["number"]) in sys.argv:
            with open("refreshes", "a") as out:
                print(issue["number"], file=out)
            if issue["number"] == 38 and Path("closed").exists():
                issue["state"] = "closed"
            print(json.dumps(issue))
            break
    else:
        print(json.dumps([issues], ensure_ascii=False))
elif sys.argv[1:3] == ["issue", "comment"]:
    number = sys.argv[3]
    body = Path(sys.argv[-1])
    with open("calls", "a") as out:
        print(json.dumps([number, os.getpid(), str(body)]), file=out)
    if number == "37":
        Path("posting").touch()
        for _ in range(1000):
            if Path("release").exists():
                break
            time.sleep(.02)
        else:
            sys.exit(4)
        if Path("timeout").exists():
            time.sleep(30)
        if Path("failure").exists():
            sys.exit(1)
    if body.read_text() != "PRIVATE_ANSWER_" + number:
        sys.exit(2)
else:
    sys.exit(3)
'''

CODEX = r'''set -eu
while IFS= read -r line; do
  case "$line" in
    *'"method":"initialize"'*) echo '{"id":1,"result":{}}' ;;
    *'"method":"thread/start"'*)
      printf '%s\n' "$line" > thread.json
      echo '{"id":2,"result":{"thread":{"id":"offline\ud83d\ude80"}}}' ;;
    *'"method":"turn/start"'*)
      printf '%s\n' "$line" > turn.json
      [[ $line =~ \#(3[789]) ]]
      number=${BASH_REMATCH[1]}
      echo '{"id":3,"result":{"turn":{"id":"one"}}}'
      if [[ $number != 37 ]]; then
        for _ in {1..1000}; do
          if [[ -f ../../posting ]]; then break; fi
          /bin/sleep .02
        done
        [[ -f ../../posting ]]
      fi
      printf '{"method":"item/completed","params":{"threadId":"offline🚀","turnId":"one","item":{"type":"agentMessage","phase":"final_answer","text":"PRIVATE_ANSWER_%s"}}}\n' "$number"
      echo '{"method":"turn/completed","params":{"threadId":"offline🚀","turn":{"id":"one","status":"completed"}}}' ;;
  esac
done
'''


def issue_numbers(log, event):
    # The logger flushes each record. Ignore a partial last line during a concurrent write.
    records = (json.loads(line) for line in log.split("\n")[:-1] if line.startswith("{"))
    return [record["issue_identifier"].split("#")[-1] for record in records if record["event"] == event]


def exercise(executable, mode, root):
    workflow = root / "WORKFLOW.md"
    workflow.write_text(WORKFLOW)
    (root / "mock.sh").write_text(CODEX)
    (root / "gh").write_text(GH)
    (root / "gh").chmod(0o700)
    env = dict(PATH=str(root), HOME=str(root), TMPDIR=str(root), LANG="C.UTF-8", SYMPHONY_BASH="/bin/bash")
    output = root / "events"
    calls = root / "calls"
    with output.open("w") as sink, subprocess.Popen(
            [executable, "--once"], cwd=root, env=env, stdout=sink, stderr=subprocess.STDOUT) as proc:
        try:
            # #38 and #39 finish together after #37 starts posting. Require both post-turn
            # tracker reads and both exits to complete before releasing that first POST.
            deadline = time.monotonic() + 20
            while len(issue_numbers(output.read_text(), "worker_completed")) < 3:
                if proc.poll() is not None or time.monotonic() >= deadline:
                    raise ValueError(f"{mode}: workers failed to finish during the first POST\n{output.read_text()}")
                time.sleep(.02)
            active = calls.read_text().splitlines() if calls.exists() else []
            if proc.poll() is not None or len(active) != 1 or not Path(json.loads(active[0])[2]).exists():
                raise ValueError(f"{mode}: expected one POST still in flight\n{output.read_text()}")
            if mode == "opt-out":
                workflow.write_text(WORKFLOW.replace("comment_on_completion: true", "comment_on_completion: false"))
            elif mode != "drain":
                (root / mode).touch()
        finally:
            (root / "release").touch()
            try:
                proc.wait(timeout=30)
            except subprocess.TimeoutExpired:
                proc.kill()
                raise

    log = output.read_text()
    completed = issue_numbers(log, "worker_completed")
    refreshes = (root / "refreshes").read_text().splitlines()
    posts = [json.loads(line) for line in calls.read_text().splitlines()]
    # The two waiting workers can exit in either order. The queue must preserve it.
    expected = [n for n in completed if (mode != "opt-out" or n == "37") and (mode != "closed" or n != "38")]
    failed = ["37"] if mode in ("failure", "timeout") else []
    if (proc.returncode or sorted(completed) != ["37", "38", "39"] or completed[0] != "37"
            or refreshes != (["37"] if mode == "opt-out" else completed)
            or issue_numbers(log, "completion_skipped") != (completed[1:] if mode == "opt-out" else [])
            or issue_numbers(log, "github_comment_skipped") != (["38"] if mode == "closed" else [])
            or [n for n, _, _ in posts] != expected or issue_numbers(log, "github_comment_failed") != failed
            or issue_numbers(log, "github_comment_posted") != [n for n in expected if n not in failed]
            or "PRIVATE_ANSWER_" in log or "github_comment_cleanup_failed" in log or any(root.glob("symphony-comment-*"))):
        raise ValueError(f"{mode}: unexpected publication or shutdown\n{posts}\n{log}")
    # Check what an independent JSON reader received, including every copy of the workspace path.
    workspaces = list((root / "workspaces-🚀").iterdir())
    if len(workspaces) != 3:
        raise ValueError(f"{mode}: expected three issue workspaces")
    for folder in workspaces:
        thread = json.loads((folder / "thread.json").read_text())["params"]
        turn = json.loads((folder / "turn.json").read_text())["params"]
        if (thread["cwd"] != str(folder) or turn["cwd"] != str(folder)
                or turn["sandboxPolicy"]["writableRoots"] != [str(folder)]
                or turn["threadId"] != "offline🚀"
                or not turn["title"].endswith(": Title 🚀")
                or not turn["input"][0]["text"].strip().endswith(' | TITLE 🚀 | body 🚀 | ["🚀 feature"] | 🚀')):
            raise ValueError(f"{mode}: Unicode lost in app-server request\n{thread}\n{turn}")
    for _, pid, body in posts:
        if Path(body).exists() or Path(f"/proc/{pid}").exists():
            raise ValueError(f"{mode}: comment body or GitHub process survived shutdown")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("executable", type=Path, nargs="?", default=DEFAULT_EXE)
    args = parser.parse_args()
    if os.name != "posix":
        parser.error("This test uses Ubuntu shell fixtures.")
    for case in ("drain", "opt-out", "closed", "failure", "timeout"):
        with tempfile.TemporaryDirectory(prefix="symphony-publisher-") as directory:
            exercise(args.executable.resolve(strict=True), case, Path(directory))
        print(f"Completion publisher passed ({case}).")
