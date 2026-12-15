"""Run the credential-free app-server integration fixture on Ubuntu."""

import argparse
import json
import os
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]
FIXTURE = ROOT / "tests/fixtures/integration"
DEFAULT_EXE = ROOT / ".build/ubuntu/eiffel/EIFGENs/symphony/W_code/symphony"
PROCESS_EXITS = {
    "MOCK-INITIALIZE-EXIT": ("initialize", 42),
    "MOCK-THREAD-EXIT": ("thread/start", 43),
    "MOCK-TURN-EXIT": ("turn/start", 44),
}
EARLY_FAILURES = set(PROCESS_EXITS) | {"MOCK-UNKNOWN-REQUEST"}


def verify_issue(events, workspace):
    def matching(key, value, count):
        found = [event for event in events if event.get(key) == value]
        if len(found) != count:
            raise ValueError(f"{workspace.name}: expected {count} {value} events, received {len(found)}.")
        return found

    terminal_events = {"turn_completed", "turn_failed", "turn_cancelled", "worker_completed", "worker_failed"}
    outcomes = [event["event"] for event in events if event["event"] in terminal_events]
    if workspace.name == "MOCK-MISSING-STATUS":
        expected = ["turn_completed", "turn_failed", "worker_failed"]
    else:
        expected = ["turn_completed", "turn_completed", "worker_completed"]
    if outcomes != expected:
        raise ValueError(f"{workspace.name}: expected {expected}, received {outcomes}.")
    if Path((workspace / ".fake-before-run").read_text().strip()) != workspace:
        raise ValueError(f"The hook for {workspace.name} ran in the wrong directory.")
    sessions = matching("event", "session_started", 2)
    server_pid = int((workspace / ".fake-server.pid").read_text())
    if {int(event["fields"]["codex_app_server_pid"]) for event in sessions} != {server_pid}:
        raise ValueError(f"Expected both {workspace.name} turns to use its own app-server process.")
    calls = [e["event"] for e in events if e["event"] in {"session_started", "unsupported_tool_call"}]
    if calls != ["unsupported_tool_call", "session_started", "unsupported_tool_call", "session_started"]:
        raise ValueError(f"{workspace.name}: expected a tool request before and after the first turn started.")
    matching("event", "other_message", 1)
    matching("message", "account/rateLimits/updated", 1)
    usage = matching("message", "thread/tokenUsage/updated", 2)[-1]["fields"]
    if (usage["input_tokens"], usage["output_tokens"], usage["total_tokens"]) != (2, 2, 4):
        raise ValueError("Unexpected cumulative token counts.")
    child_pid = int((workspace / ".fake-descendant.pid").read_text())
    for pid in (server_pid, child_pid):
        if pid <= 0:
            raise ValueError(f"The mock for {workspace.name} recorded an invalid PID.")
        try:
            os.kill(pid, 0)
        except ProcessLookupError:
            continue
        raise ValueError(f"Process {pid} for {workspace.name} survived session shutdown.")
    return server_pid, child_pid


def verify_early_failure(identifier, events):
    observed = [e for e in events if e["event"] in {
        "startup_failed", "unsupported_request", "session_started", "worker_completed", "worker_failed",
    }]
    expected = ["startup_failed", "worker_failed"]
    if identifier == "MOCK-UNKNOWN-REQUEST":
        expected.insert(0, "unsupported_request")
        fields = ("Unsupported app-server request method",)
    else:
        phase, code = PROCESS_EXITS[identifier]
        fields = (f"(phase={phase})", f"(exit_code={code})")
        if phase == "turn/start":
            expected = ["worker_failed"]
    if [e["event"] for e in observed] != expected or any(
        field not in event["message"] for event in observed for field in fields
    ):
        raise ValueError(f"{identifier}: expected {expected} with {fields}, got {observed}.")


def verify(log, run_dir, identifiers):
    if "SYMPHONY_PROTOCOL_SECRET_SENTINEL" in log:
        raise ValueError("Raw mock app-server data appeared in the logs.")
    events = [json.loads(line) for line in log.splitlines() if line.lstrip().startswith("{")]
    pids = set()
    for identifier in identifiers:
        issue_events = [event for event in events if event.get("issue_identifier") == identifier]
        if identifier in EARLY_FAILURES:
            verify_early_failure(identifier, issue_events)
        else:
            pids.update(verify_issue(issue_events, run_dir / "workspaces" / identifier))
    if len(pids) != 2 * (len(identifiers) - len(EARLY_FAILURES)):
        raise ValueError("Expected each concurrent issue to have a separate app-server and descendant.")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("executable", type=Path, nargs="?", default=DEFAULT_EXE)
    args = parser.parse_args()
    if os.name != "posix":
        parser.error("Use scripts/integration-test.ps1 on Windows.")

    executable = args.executable.resolve(strict=True)
    with tempfile.TemporaryDirectory(prefix="symphony mock ") as temp:
        run_dir = Path(temp)
        for name in ("WORKFLOW.md", "fake_codex.sh"):
            shutil.copyfile(FIXTURE / name, run_dir / name)
        issues = json.loads((FIXTURE / "issues.json").read_text())["issues"]
        for name in ("MOCK-2", "MOCK-3"):
            issues.append({**issues[0], "id": name.lower(), "identifier": name})
        identifiers = [issue["identifier"] for issue in issues]
        (run_dir / "issues.json").write_text(json.dumps({"issues": issues}))
        lifetime = run_dir / "mock-lifetime"
        os.mkfifo(lifetime)
        # Open both ends so the verifier can start before the mock reader.
        with os.fdopen(os.open(lifetime, os.O_RDWR), "wb"):
            try:
                result = subprocess.run(
                    [executable, "--once", run_dir / "WORKFLOW.md"],
                    env={**os.environ, "SYMPHONY_MOCK_LIFETIME": str(lifetime),
                         "SYMPHONY_MOCK_WORKERS": str(len(identifiers) - len(EARLY_FAILURES))},
                    stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, timeout=90,
                )
                print(result.stdout, end="")
                result.check_returncode()
                verify(result.stdout, run_dir, identifiers)
            finally:
                # Prevent a late mock from opening a FIFO whose writer has exited.
                lifetime.unlink(missing_ok=True)
    print("Mock integration passed for eight turns, overlapping request IDs, rejected requests and process exits during initialize, thread/start and turn/start.")


if __name__ == "__main__":
    try:
        main()
    except subprocess.TimeoutExpired as error:
        if error.output:
            print(error.output.decode(errors="replace"), end="")
        sys.exit(f"Integration timed out after {error.timeout} seconds.")
    except (KeyError, TypeError) as error:
        sys.exit(f"Malformed event in integration output: {error}")
    except (OSError, ValueError, subprocess.SubprocessError) as error:
        sys.exit(f"Integration failed: {error}")
