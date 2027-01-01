"""Exercise the Windows default workflow offline with local Git and mock Codex and gh."""

import argparse
from concurrent.futures import ThreadPoolExecutor
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import time


ROOT = Path(__file__).resolve().parents[1]
DEFAULT_EXE = ROOT / ".build/eiffel/EIFGENs/symphony/W_code/symphony.exe"
REPOSITORY = "Acme/Lib.V2"
ORIGIN = f"https://github.com/{REPOSITORY}.git"
PUBLISHER = Path("scripts/Publish-SymphonyIssue.ps1")
FIXTURES = ROOT / "tests/fixtures/default-workflow"
HOOK = r"""
param([string] $Stage)
. "$PSScriptRoot/offline_git.ps1"
if ($env:MOCK_RUN -in 'push', 'retry') {
    [IO.File]::WriteAllText("$env:SYMPHONY_WORKFLOW_DIR/$Stage-$env:MOCK_RUN.json", $env:SYMPHONY_REQUIRED_LABELS)
    # The native mock writes UTF-8 bytes even on a legacy Windows console.
    [Console]::OutputEncoding = [Text.Encoding]::GetEncoding(850)
}
if ($Stage -eq 'Publish' -and $env:MOCK_RUN -like 'turn_*' -and $env:SYMPHONY_RUN_SUCCEEDED -cne '0') {
    throw 'Workflow changed during the turn but the host authorized publication.'
}
& "$PSScriptRoot/publisher.ps1" -Stage $Stage
if ($env:MOCK_RUN -in 'push', 'retry' -and [Console]::OutputEncoding.CodePage -ne 850) {
    throw 'The hook changed the shared console encoding.'
}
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
               MOCK_GIT_REDIRECT=f"url.{origin.as_posix()}.insteadOf={ORIGIN}",
               SYMPHONY_REPOSITORY="wrong/repo", SYMPHONY_WORKFLOW_DIR="wrong", SYMPHONY_RUN_SUCCEEDED="1", SYMPHONY_WORKFLOW_PATH="wrong",
               SYMPHONY_WORKFLOW_SHA256="wrong", SYMPHONY_REQUIRED_LABELS='["unexpected"]')
    env["PATH"] = os.pathsep.join(map(str, (root, Path(shutil.which("git")).parent, system,
                                            system / "WindowsPowerShell/v1.0")))
    for name in ("GH_TOKEN", "GITHUB_TOKEN", "GH_ENTERPRISE_TOKEN", "GITHUB_ENTERPRISE_TOKEN"):
        env.pop(name, None)
    env["GH_CONFIG_DIR"] = str(root / "gh-config")
    temp = root / "temp"
    temp.mkdir()
    env.update(TEMP=str(temp), TMP=str(temp))

    def run(*args, cwd=root):
        # Isolate test console changes from the calling terminal and other runners.
        return subprocess.run(args, cwd=cwd, env=env, check=True, timeout=60, creationflags=subprocess.CREATE_NO_WINDOW,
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
    git("init", "-b", "release/stable")
    git("commit", "--allow-empty", "-m", "Initial")

    # Retain the real GitHub tracker, opt-in, hooks, policy and prompt.
    # Verify the host and hook hash the same raw bytes even for non-ASCII prompts.
    workflow = (ROOT / "WORKFLOW.md").read_text(encoding="utf-8") + "\nOffline test – å\n"
    workflow = workflow.replace("\ntracker:", "\nworkspace:\n  root: ./workspaces\ntracker:", 1)
    # Exercise the real clone argument and leave it intact in remote.origin.url.
    # Git permits only file transport, so a wrong selection cannot reach GitHub.
    workflow = workflow.replace("git clone ", "git -c $env:MOCK_GIT_REDIRECT clone ")
    workflow = workflow.replace("codex.exe --disable", "bash ../../fake_codex.sh --disable")
    if "root: ./workspaces" not in workflow or "codex.exe" in workflow or "MOCK_GIT_REDIRECT" not in workflow:
        raise ValueError("Could not isolate the workflow.")
    shutil.copyfile(FIXTURES / "fake_codex.sh", root / "fake_codex.sh")
    (root / "scripts").mkdir()
    is_symphony = ORIGIN.lower() == "https://github.com/andersoxie/symphony-eiffel.git"
    verifier = Path("scripts/Test-SymphonyPublication.ps1")
    if is_symphony:
        (root / verifier).write_text(
            'param($Checkout, $Tree, $Parent, [switch]$CleanupOnly)\nif ($CleanupOnly) { return }\n'
            'Add-Content -LiteralPath verified -Value $Tree -Encoding Ascii\n', encoding="ascii")
    else:
        # A --repo target with only selected.txt must publish and recover without a Symphony build.
        shutil.copyfile(ROOT / verifier, root / verifier)
    (root / PUBLISHER).write_text(HOOK, encoding="utf-8")
    shutil.copyfile(FIXTURES / "offline_git.ps1", root / "scripts/offline_git.ps1")
    shutil.copyfile(ROOT / PUBLISHER, root / "scripts/publisher.ps1")

    workflow_path = root / "WORKFLOW.md"
    refresh = root / "refreshed.json"
    disabled = workflow.replace("comment_on_completion: true", "comment_on_completion: false")
    stricter = workflow.replace("required_labels: [symphony]", "required_labels: [symphony, approved]")
    if disabled == workflow or stricter == workflow:
        raise ValueError("Could not prepare the workflow changes.")
    during_get = {"get_opt_out": disabled, "get_missing": None, "get_label": stricter, "get_unchanged": workflow}
    during_turn = {"turn_label": stricter, "turn_missing": None}
    # Exercise the hook environment at both Publish and Prepare. A malformed
    # supplementary escape can strand the local commit before either push.
    labels = ["symphony", "🚀 feature", "★ feature", 'quote " and slash \\']
    routed = workflow.replace("[symphony]", json.dumps(labels, ensure_ascii=False))
    issue = dict(number=37, state="OPEN", labels=[dict(name=name) for name in labels])
    (root / "issue.json").write_text(json.dumps(issue, ensure_ascii=False), encoding="utf-8")

    def run_with_pause(phase, ready, updated):
        # Edit the workflow from outside the worker at a deterministic point.
        gate = root / ("pause-" + phase)
        gate.touch()
        with ThreadPoolExecutor(max_workers=1) as pool:
            result = pool.submit(run, exe, "--once", *selection)
            try:
                deadline = time.monotonic() + 45
                while not ready.exists():
                    if result.done():
                        raise ValueError(f"Missing {phase} signal in {mode}: {result.result()}")
                    if time.monotonic() >= deadline:
                        raise TimeoutError(f"Timed out waiting for {phase} in {mode}.")
                    time.sleep(0.02)
                if updated is None:
                    workflow_path.unlink()
                elif updated != workflow:
                    workflow_path.write_text(updated, encoding="utf-8")
            finally:
                gate.unlink()
            return result.result()

    for mode in ("telemetry_request", "overlapping_id", "completion_request", "failed", "unlabelled",
                 "after_run", "opt_out", "missing", "read_only", *during_turn, *during_get, "push", "retry"):
        for name in ("unlabelled", "after_run", "turn-ready", "refreshed.json", "body-path", "comment"):
            (root / name).unlink(missing_ok=True)
        selected = disabled if mode == "read_only" else workflow
        if mode in ("push", "retry"):
            (root / "labels.json").write_text(json.dumps(labels, ensure_ascii=False), encoding="utf-8")
            selected = routed
        workflow_path.write_text(selected, encoding="utf-8")
        env["MOCK_RUN"] = mode
        # Resume the same pending commit using a different spelling of the repository.
        selection = ("--repo", REPOSITORY.lower() if mode == "retry" else REPOSITORY)
        if mode in during_turn:
            log = run_with_pause("turn", root / "turn-ready", during_turn[mode])
        elif mode in during_get:
            log = run_with_pause("get", refresh, during_get[mode])
        else:
            log = run(exe, "--once", *selection)
        if "OFFLINE_ANSWER" in log:
            raise ValueError("The final answer leaked into the host log.")
        events = [json.loads(line)["event"] for line in log.splitlines() if line.startswith("{")]
        if mode == "unlabelled":
            # Either the scheduler or the post-turn refresh can observe label removal first.
            finished = "worker_stopped_by_reconciliation" in events or "worker_completed" in events
            if not (root / "unlabelled").exists():
                raise ValueError("The mock did not remove the label.")
        elif mode in ("telemetry_request", "completion_request"):
            finished = ("unsupported_request" in events and "worker_failed" in events
                        and "turn_completed" not in events and not refresh.exists())
            if mode == "telemetry_request" and "session_started" in events:
                raise ValueError("A queued reply hid a rejected server request.")
        elif mode == "failed":
            finished = "turn_failed" in events and "worker_failed" in events
        else:
            finished = "turn_completed" in events and "worker_completed" in events
        if not finished or events.count("workspace_hook_failed") != int(mode == "push"):
            raise ValueError(f"Unexpected worker or hook outcome in {mode}\n{log}")
        if mode == "after_run" and ("github_comment_skipped" not in events or json.loads(refresh.read_text())["labels"]):
            raise ValueError("The host did not observe label removal during after_run.")
        if mode in ("opt_out", "missing", "read_only", *during_turn):
            if refresh.exists() or "workflow_reload_failed" in events:
                raise ValueError("A disabled or unverified workflow reached the tracker or changed scheduler state.")
            if ("completion_skipped" in events) != (mode != "read_only"):
                raise ValueError(f"Unexpected workflow check in {mode}.")
            if mode in ("missing", "read_only", "turn_missing") and workflow_path.exists():
                raise ValueError("The mock did not remove the workflow.")
        # A failed PR creation does not change the successful worker outcome.
        expect_comment = mode in ("overlapping_id", "get_unchanged", "push", "retry")
        calls = root / "body-path"
        bodies = calls.read_text(encoding="utf-8").splitlines() if calls.exists() else []
        if (len(bodies) != int(expect_comment) or events.count("github_comment_posted") != int(expect_comment)
                or (root / "comment").exists() != expect_comment or "github_comment_failed" in events
                or "github_comment_cleanup_failed" in events or any(temp.glob("symphony-comment-*"))):
            raise ValueError(f"Unexpected completion comment in {mode} ({len(bodies)} calls): {events}")
        if mode in during_get and (events.count("completion_skipped") != int(not expect_comment)
                                   or "github_comment_refresh_failed" in events or "workflow_reload_failed" in events):
            raise ValueError(f"Unexpected workflow check after GET in {mode}: {events}")
        if expect_comment:
            if (root / "comment").read_bytes() != "OFFLINE_ANSWER 📁".encode("utf-8"):
                raise ValueError(f"Incorrect UTF-8 comment in {mode}.")
            if Path(bodies[0]).exists():
                raise ValueError("The host left the temporary comment body behind.")
        workspace, = (root / "workspaces").iterdir()
        metadata = workspace / "repository/.git"
        if run("git", "remote", "get-url", "origin", cwd=metadata.parent).strip() != ORIGIN:
            raise ValueError(f"Incorrect clone origin in {mode}.")
        if ((metadata / "symphony-attempt").exists() or (workspace / ".symphony-publish.json").exists()
                or (metadata / "symphony-pr-body.md").exists()):
            raise ValueError("The completed attempt left a reusable handoff.")
        if (metadata / "symphony-pending.json").exists() != (mode == "push"):
            raise ValueError("Expected a pending commit only after the simulated PR failure.")
        if mode in ("push", "retry"):
            for stage in ("Prepare", "Publish"):
                received = (root / f"{stage}-{mode}.json").read_text(encoding="utf-8-sig")
                if json.loads(received) != labels:
                    raise ValueError(f"{stage} received incorrect required labels during {mode}.")
        if mode == "push":
            if "pr create" not in (root / "calls").read_text():
                raise ValueError("Expected to reach PR creation with Unicode labels.")
            pending = json.loads((metadata / "symphony-pending.json").read_text(encoding="utf-8-sig"))
            if ("Host build and Windows" in pending["body"]) != is_symphony:
                raise ValueError("Host verification claim does not match the selected repository.")
            pushed = git("rev-parse", "codex/issue-37")
        elif mode == "retry" and git("rev-parse", "codex/issue-37") != pushed:
            raise ValueError("Prepare did not recover the same commit.")
        if mode not in ("push", "retry") and ((root / "calls").exists() or git("branch", "--list", "codex/*")):
            raise ValueError("Unexpected publication attempt.")

    branch = "codex/issue-37"
    if "issue edit" in (root / "calls").read_text().splitlines():
        raise ValueError("Publication and recovery must leave label changes to the reviewer.")
    verified = workspace / "verified"
    expected = [git("rev-parse", branch + "^{tree}")] * 2 if is_symphony else []
    if (verified.read_text().splitlines() if verified.exists() else []) != expected:
        raise ValueError("Unexpected host verification on Publish or Prepare for the selected repository.")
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
    for options in (["--repo"], ["--repo", "invalid"], ["--repo", "a/b", "--repo", "c/d"],
                    ["--repo", "a/b", "examples/WORKFLOW.md"]):
        result = subprocess.run([exe, "--validate", *options], cwd=ROOT, capture_output=True)
        if result.returncode != 2:
            raise ValueError(f"Expected invalid repository arguments to fail: {options}")
    with tempfile.TemporaryDirectory(prefix="workflow test ", dir=ROOT / ".build") as directory:
        exercise(exe, Path(directory))
    print("Default workflow passed overlapping requests, failed turns, late label removal, workflow changes during turn and GET, "
          "UTF-8 comments, local push and PR retry checks.")
