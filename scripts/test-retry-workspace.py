"""Verify that a retry cleans only the workspace owned by its last worker."""

import argparse
import json
from pathlib import Path
import subprocess
import tempfile
import time


WORKFLOW = """---
tracker:
  kind: json_file
  provider:
    path: ./issues.json
  active_states: [Todo]
  terminal_states: [Done]
workspace:
  root: ./{root}
hooks:
  before_run: exit 1
  before_remove: echo cleaned > ../../{root}-hook
agent:
  max_retry_backoff_ms: 500
polling:
  interval_ms: 60000
codex:
  command: exit 1
---
Handle {{{{ issue.identifier }}}}.
"""


def exercise(executable, directory):
    workflow = directory / "WORKFLOW.md"
    tracker = directory / "issues.json"
    log = directory / "events.log"
    original = directory / "original" / "TEST-1"
    sentinel = directory / "replacement" / "TEST-1" / "keep"
    sentinel.parent.mkdir(parents=True)
    sentinel.write_text("untouched", encoding="ascii")
    issue = dict(id="1", identifier="TEST-1", title="Retry", state="Todo", dispatchable=True)
    tracker.write_text(json.dumps([issue]), encoding="ascii")
    workflow.write_text(WORKFLOW.format(root="original"), encoding="ascii")

    def wait_for(description, ready):
        deadline = time.monotonic() + 20
        while True:
            output = log.read_text(encoding="utf-8", errors="replace")
            if process.poll() is not None or not sentinel.is_file() or time.monotonic() >= deadline:
                raise RuntimeError(f"Failed while waiting for {description}.\n{output}")
            if ready(output):
                return
            time.sleep(0.05)

    # Continuous polling is necessary for retries. The failed hook prevents an app-server launch.
    with log.open("wb") as stream, subprocess.Popen(
        [executable, workflow], cwd=directory, stdout=stream, stderr=subprocess.STDOUT
    ) as process:
        try:
            wait_for("the first failed worker", lambda out: '"worker_failed_retrying"' in out)
            if not original.is_dir():
                raise RuntimeError("The first worker did not create its workspace.")

            # Force a failed refresh after the reload so the queue must retain ownership twice.
            tracker.unlink()
            next_workflow = directory / "next.md"
            next_workflow.write_text(WORKFLOW.format(root="replacement"), encoding="ascii")
            next_workflow.replace(workflow)
            wait_for("a rescheduled retry under the replacement workflow", lambda out:
                     out.count('"workflow_applied"') >= 2 and
                     out.rfind('"retry_scheduled"') > out.rfind('"workflow_applied"'))

            issue["state"] = "Done"
            tracker.write_text(json.dumps([issue]), encoding="ascii")
            wait_for("terminal cleanup of the original workspace", lambda _: not original.exists())
            if not (directory / "original-hook").exists() or (directory / "replacement-hook").exists():
                raise RuntimeError("Terminal cleanup used the wrong workflow hook.")
            if sentinel.read_text(encoding="ascii") != "untouched":
                raise RuntimeError("Cleanup changed a file in the replacement workspace.")
        finally:
            process.terminate()


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("executable", type=Path)
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="symphony retry ") as temp:
        exercise(args.executable.resolve(strict=True), Path(temp))
    print("Retry cleanup preserved the replacement workspace across a reload and failed refresh.")
