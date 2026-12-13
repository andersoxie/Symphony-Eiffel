"""Exercise the Windows default workflow offline with local Git and mock Codex and gh."""

import argparse
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile


ROOT = Path(__file__).resolve().parents[1]
DEFAULT_EXE = ROOT / ".build/eiffel/EIFGENs/symphony/W_code/symphony.exe"
ORIGIN = "https://github.com/andersoxie/Symphony-Eiffel.git"
PUBLISHER = Path("scripts/Publish-SymphonyIssue.ps1")
MOCK_GH = r"""
param([string] $Stage)
function gh {
    $global:LASTEXITCODE = 0
    $operation = "$($args[0]) $($args[1])"
    Add-Content -LiteralPath "$env:SYMPHONY_WORKFLOW_DIR/calls" -Value $operation -Encoding Ascii
    switch ($operation) {
        'issue view' { '{"state":"OPEN","labels":[{"name":"symphony"}]}' }
        'pr list' { '[]' }
        'pr create' {
            if ($args -notcontains '--draft' -or $args -notcontains 'codex/issue-37') { throw 'Unexpected PR.' }
            if ($env:MOCK_RUN -eq 'push') { $global:LASTEXITCODE = 1; return }
            'https://github.com/andersoxie/Symphony-Eiffel/pull/999'
        }
        default { throw "Unexpected gh operation $operation" }
    }
}
& "$PSScriptRoot/publisher.ps1" -Stage $Stage
"""


def exercise(exe, root):
    origin = root / "origin"
    # Limit Git to local transport and keep any installed gh and Codex off the host PATH.
    system = Path(os.environ["SystemRoot"]) / "System32"
    # Git must still see the empty config value after Symphony adds the hook variables.
    env = dict(os.environ, GIT_ALLOW_PROTOCOL="file", GIT_CONFIG_NOSYSTEM="1",
               GIT_CONFIG_GLOBAL=str(root / "gitconfig"), GIT_CONFIG_COUNT="1",
               GIT_CONFIG_KEY_0="test.empty", GIT_CONFIG_VALUE_0="",
               GIT_AUTHOR_NAME="Offline test", GIT_COMMITTER_NAME="Offline test",
               GIT_AUTHOR_EMAIL="test@example.invalid", GIT_COMMITTER_EMAIL="test@example.invalid",
               SYMPHONY_WORKFLOW_DIR="wrong", SYMPHONY_RUN_SUCCEEDED="1")
    env["PATH"] = os.pathsep.join(map(str, (Path(shutil.which("git")).parent, system,
                                            system / "WindowsPowerShell/v1.0")))

    def run(*args, cwd=root):
        return subprocess.run(args, cwd=cwd, env=env, check=True, timeout=60,
                              stdout=subprocess.PIPE, encoding="utf-8").stdout

    def git(*args):
        return run("git", *args, cwd=origin).strip()

    origin.mkdir()
    git("init", "-b", "main")
    git("commit", "--allow-empty", "-m", "Initial")

    # Retain the real hooks, policy, prompt and CLI path selection in the isolated copy.
    workflow = (ROOT / "WORKFLOW.md").read_text(encoding="utf-8")
    workflow = re.sub(r"(?ms)^tracker:.*?^  required_labels:", """workspace:
  root: ./workspaces
tracker:
  kind: json_file
  provider:
    path: ./issues.json
  required_labels:""", workflow)
    workflow = workflow.replace(ORIGIN, "'" + origin.as_posix().replace("'", "''") + "'")
    workflow = workflow.replace("codex.exe --disable", "bash ../../fake_codex.sh --disable")
    if "kind: github" in workflow or "codex.exe" in workflow or "kind: json_file" not in workflow:
        raise ValueError("Could not isolate the workflow.")
    (root / "WORKFLOW.md").write_text(workflow, encoding="utf-8")
    issue = {
        "id": "offline", "identifier": "github.com/andersoxie/symphony-eiffel#37",
        "state": "open", "labels": ["symphony"], "title": "Offline test", "dispatchable": True
    }
    shutil.copyfile(ROOT / "tests/fixtures/default-workflow/fake_codex.sh", root / "fake_codex.sh")
    (root / "scripts").mkdir()
    (root / PUBLISHER).write_text(MOCK_GH, encoding="utf-8")
    publisher = (ROOT / PUBLISHER).read_text(encoding="utf-8")
    (root / "scripts/publisher.ps1").write_text(
        publisher.replace(ORIGIN, origin.as_posix().replace("'", "''")), encoding="utf-8-sig")

    for mode in ("failed", "unlabelled", "push", "retry"):
        (root / "issues.json").write_text(json.dumps([issue]), encoding="utf-8")
        env["MOCK_RUN"] = mode
        log = run(exe, "--once")
        events = [json.loads(line)["event"] for line in log.splitlines() if line.startswith("{")]
        if mode == "unlabelled":
            # Either the scheduler or the post-turn refresh can observe label removal first.
            finished = "worker_stopped_by_reconciliation" in events or "worker_completed" in events
            if json.loads((root / "issues.json").read_text())[0]["labels"]:
                raise ValueError("The mock did not remove the label.")
        elif mode == "failed":
            finished = "turn_failed" in events and "worker_failed" in events
        else:
            finished = "turn_completed" in events and "worker_completed" in events
        if not finished or events.count("workspace_hook_failed") != int(mode == "push"):
            raise ValueError(log)
        workspace, = (root / "workspaces").iterdir()
        metadata = workspace / "repository/.git"
        if ((metadata / "symphony-attempt").exists() or (workspace / ".symphony-publish.json").exists()
                or (metadata / "symphony-pr-body.md").exists()):
            raise ValueError("The completed attempt left a reusable handoff.")
        if (metadata / "symphony-pending.json").exists() != (mode == "push"):
            raise ValueError("Expected a pending commit only after the simulated PR failure.")
        if mode in ("failed", "unlabelled") and ((root / "calls").exists() or git("branch", "--list", "codex/*")):
            raise ValueError("A failed or ineligible attempt reached the publisher.")

    branch = "codex/issue-37"
    if git("rev-list", "--count", "main.." + branch) != "1" or git("ls-tree", "--name-only", branch) != "selected.txt":
        raise ValueError("Expected one commit containing only the selected file.")
    if git("show", branch + ":selected.txt") != "push" or not (metadata / "symphony-pr-url").read_text().endswith("/999"):
        raise ValueError("The retry did not publish the verified change.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("executable", type=Path, nargs="?", default=DEFAULT_EXE)
    args = parser.parse_args()
    if os.name != "nt":
        parser.error("The repository's default workflow uses Windows PowerShell.")
    exe = args.executable.resolve(strict=True)
    subprocess.run([exe, "--validate"], cwd=ROOT, check=True)
    with tempfile.TemporaryDirectory(prefix="workflow test ", dir=ROOT / ".build") as directory:
        exercise(exe, Path(directory))
    print("Default workflow passed failed-turn, label removal, local push and draft PR retry checks.")
