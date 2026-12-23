"""Check Unix workspace cleanup and marker handling with an offline tracker."""

import argparse
import json
import os
from pathlib import Path
import subprocess
import tempfile


WORKFLOW = """---
tracker:
  kind: json_file
  provider:
    path: ./issues.json
  active_states: [Todo]
  terminal_states: [Done]
workspace:
  root: ./workspaces
hooks:
  after_create: ln -sfn missing .symphony-incomplete && echo init >> ../../initializations
  before_run: exit 1
codex:
  command: exit 1
---
Handle {{ issue.identifier }}.
"""


def exercise(executable, directory):
    workflow = directory / "WORKFLOW.md"
    workflow.write_text(WORKFLOW, encoding="ascii")
    workspace = directory / "workspaces" / "TEST-1"
    outside = directory / "outside"
    outside.mkdir()
    sentinel = outside / "keep"
    sentinel.write_text("untouched", encoding="ascii")
    sentinel.chmod(0o444)

    def run(state):
        issues = [dict(id="1", identifier="TEST-1", title="Cleanup", state=state, dispatchable=True)]
        (directory / "issues.json").write_text(json.dumps(issues), encoding="ascii")
        result = subprocess.run([executable, "--once", workflow], cwd=directory,
                                capture_output=True, text=True, timeout=30, check=True)
        if "workspace_cleanup_failed" in result.stdout or (
            state == "Todo" and "before_run hook failed" not in result.stdout
        ):
            raise RuntimeError(result.stdout + result.stderr)

    # A dangling marker must be unlinked on success. A second attempt must reuse the checkout.
    run("Todo")
    if os.path.lexists(workspace / ".symphony-incomplete"):
        raise RuntimeError("Successful creation left a dangling marker.")
    nested = workspace / "nested"
    nested.mkdir()
    (nested / "link").symlink_to(outside, target_is_directory=True)
    (nested / "missing").symlink_to("missing-target")
    os.link(sentinel, nested / "shared")
    run("Todo")
    if not nested.is_dir() or (directory / "initializations").read_text() != "init\n":
        raise RuntimeError("A later attempt reset a successful checkout.")
    run("Done")
    if workspace.exists() or sentinel.read_text() != "untouched" or sentinel.stat().st_mode & 0o222:
        raise RuntimeError("Cleanup left the checkout or modified a link target.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("executable", type=Path)
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="symphony cleanup ") as temp:
        exercise(args.executable.resolve(strict=True), Path(temp))
    print("Unix cleanup passed for dangling markers, checkout reuse, symlinks and read-only hard links.")
