"""Exercise the Windows default workflow offline with local Git and mock Codex and gh."""

import argparse
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile


ROOT = Path(__file__).resolve().parents[1]
DEFAULT_EXE = ROOT / ".build/eiffel/EIFGENs/symphony/W_code/symphony.exe"
ORIGIN = "https://github.com/andersoxie/Symphony-Eiffel.git"
PUBLISHER = Path("scripts/Publish-SymphonyIssue.ps1")
FIXTURES = ROOT / "tests/fixtures/default-workflow"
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
if ($Stage -eq 'Publish' -and $env:SYMPHONY_RUN_SUCCEEDED -eq '1') {
    if ($env:MOCK_RUN -eq 'after_run') {
        [IO.File]::WriteAllText("$env:SYMPHONY_WORKFLOW_DIR/after_run", '')
    } elseif ($env:MOCK_RUN -eq 'opt_out') {
        $path = "$env:SYMPHONY_WORKFLOW_DIR/WORKFLOW.md"
        $updated = [IO.File]::ReadAllText($path).Replace('comment_on_completion: true', 'comment_on_completion: false')
        [IO.File]::WriteAllText($path, $updated)
    } elseif ($env:MOCK_RUN -in 'missing', 'read_only') {
        [IO.File]::Delete("$env:SYMPHONY_WORKFLOW_DIR/WORKFLOW.md")
    }
}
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
    env["PATH"] = os.pathsep.join(map(str, (root, Path(shutil.which("git")).parent, system,
                                            system / "WindowsPowerShell/v1.0")))
    for name in ("GH_TOKEN", "GITHUB_TOKEN", "GH_ENTERPRISE_TOKEN", "GITHUB_ENTERPRISE_TOKEN"):
        env.pop(name, None)
    env["GH_CONFIG_DIR"] = str(root / "gh-config")

    def run(*args, cwd=root):
        return subprocess.run(args, cwd=cwd, env=env, check=True, timeout=60,
                              stdout=subprocess.PIPE, encoding="utf-8").stdout

    def git(*args):
        return run("git", *args, cwd=origin).strip()

    # Windows searches the application directory before the current directory and PATH.
    if exe.with_name("gh.exe").exists():
        raise ValueError("Cannot isolate gh when installed beside Symphony.")
    shutil.copyfile(FIXTURES / "fake_gh.cs", root / "fake_gh.cs")
    run("powershell.exe", "-NoProfile", "-NonInteractive", "-Command",
        "$ErrorActionPreference = 'Stop'; "
        "Add-Type -Path ./fake_gh.cs -OutputAssembly ./gh.exe -OutputType ConsoleApplication")
    if not (root / "gh.exe").is_file():
        raise ValueError("Could not build the offline tracker.")

    origin.mkdir()
    git("init", "-b", "main")
    git("commit", "--allow-empty", "-m", "Initial")

    # Retain the real GitHub tracker, opt-in, hooks, policy and prompt.
    workflow = (ROOT / "WORKFLOW.md").read_text(encoding="utf-8")
    workflow = workflow.replace("\ntracker:", "\nworkspace:\n  root: ./workspaces\ntracker:", 1)
    workflow = workflow.replace(ORIGIN, "'" + origin.as_posix().replace("'", "''") + "'")
    workflow = workflow.replace("codex.exe --disable", "bash ../../fake_codex.sh --disable")
    if "root: ./workspaces" not in workflow or "codex.exe" in workflow or ORIGIN in workflow:
        raise ValueError("Could not isolate the workflow.")
    shutil.copyfile(FIXTURES / "fake_codex.sh", root / "fake_codex.sh")
    (root / "scripts").mkdir()
    (root / PUBLISHER).write_text(MOCK_GH, encoding="utf-8")
    publisher = (ROOT / PUBLISHER).read_text(encoding="utf-8")
    (root / "scripts/publisher.ps1").write_text(
        publisher.replace(ORIGIN, origin.as_posix().replace("'", "''")), encoding="utf-8-sig")

    for mode in ("failed", "unlabelled", "after_run", "opt_out", "missing", "read_only", "push", "retry"):
        for name in ("unlabelled", "after_run", "refreshed.json", "body-path", "comment"):
            (root / name).unlink(missing_ok=True)
        selected = workflow
        if mode == "read_only":
            selected = workflow.replace("comment_on_completion: true", "comment_on_completion: false")
        (root / "WORKFLOW.md").write_text(selected, encoding="utf-8")
        env["MOCK_RUN"] = mode
        log = run(exe, "--once")
        if "OFFLINE_ANSWER" in log:
            raise ValueError("The final answer leaked into the host log.")
        events = [json.loads(line)["event"] for line in log.splitlines() if line.startswith("{")]
        if mode == "unlabelled":
            # Either the scheduler or the post-turn refresh can observe label removal first.
            finished = "worker_stopped_by_reconciliation" in events or "worker_completed" in events
            if not (root / "unlabelled").exists():
                raise ValueError("The mock did not remove the label.")
        elif mode == "failed":
            finished = "turn_failed" in events and "worker_failed" in events
        else:
            finished = "turn_completed" in events and "worker_completed" in events
        if not finished or events.count("workspace_hook_failed") != int(mode == "push"):
            raise ValueError(log)
        refresh = root / "refreshed.json"
        if mode == "after_run" and ("github_comment_skipped" not in events or json.loads(refresh.read_text())["labels"]):
            raise ValueError("The host did not observe label removal during after_run.")
        if mode in ("opt_out", "missing", "read_only"):
            if refresh.exists() or "workflow_reload_failed" in events:
                raise ValueError("A disabled or unverified workflow reached the tracker or changed scheduler state.")
            if ("completion_skipped" in events) != (mode != "read_only"):
                raise ValueError(f"Unexpected workflow check in {mode}.")
            if mode != "opt_out" and (root / "WORKFLOW.md").exists():
                raise ValueError("The mock did not remove the workflow.")
        # A failed PR creation does not change the successful worker outcome.
        expect_comment = mode in ("push", "retry")
        if (events.count("github_comment_posted") != int(expect_comment) or (root / "comment").exists() != expect_comment
                or "github_comment_failed" in events or "github_comment_cleanup_failed" in events):
            raise ValueError(f"Unexpected completion comment in {mode}: {events}")
        if expect_comment:
            if (root / "comment").read_bytes() != "OFFLINE_ANSWER 📁".encode("utf-8"):
                raise ValueError(f"Incorrect UTF-8 comment in {mode}.")
            if Path((root / "body-path").read_text(encoding="utf-8")).exists():
                raise ValueError("The host left the temporary comment body behind.")
        workspace, = (root / "workspaces").iterdir()
        metadata = workspace / "repository/.git"
        if ((metadata / "symphony-attempt").exists() or (workspace / ".symphony-publish.json").exists()
                or (metadata / "symphony-pr-body.md").exists()):
            raise ValueError("The completed attempt left a reusable handoff.")
        if (metadata / "symphony-pending.json").exists() != (mode == "push"):
            raise ValueError("Expected a pending commit only after the simulated PR failure.")
        if mode not in ("push", "retry") and ((root / "calls").exists() or git("branch", "--list", "codex/*")):
            raise ValueError("Unexpected publication attempt.")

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
    print("Default workflow passed failed-turn, late label removal, opt-out, UTF-8 comments, local push and PR retry checks.")
