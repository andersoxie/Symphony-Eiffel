"""Exercise the Windows publisher directly with local Git and a mock GitHub CLI."""

from concurrent.futures import ThreadPoolExecutor
import hashlib
import json
import os
from pathlib import Path
import shutil
import stat
import subprocess
import tempfile
import time
import unittest


PUBLISHER = Path(__file__).with_name("Publish-SymphonyIssue.ps1")
ORIGIN = "https://github.com/andersoxie/Symphony-Eiffel.git"
BRANCH = "codex/issue-37"
HOOK = r"""
param([string] $Stage)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/offline_git.ps1"
function gh {
    $global:LASTEXITCODE = 0
    $operation = "$($args[0]) $($args[1])"
    Add-Content -LiteralPath calls -Value $operation -Encoding Ascii
    switch ($operation) {
        'pr list' {
            if ($env:CHANGE -eq 'guard-before-push') {
                [IO.File]::WriteAllText((Join-Path $PWD 'repository/.git/symphony-pending.guard'), 'replacement')
            }
            if ($env:CHANGE -eq 'interrupt') {
                [Console]::Error.WriteLine('Simulated publisher exit')
                [Environment]::Exit(19)
            }
            if ($env:CHANGE -eq 'amend-during-read') {
                $null = git -C repository commit --amend -m "Concurrent update"
                $env:CHANGE = ''
            }
            if ($env:CHANGE -eq 'redirect-origin') {
                git -C repository config remote.origin.pushurl (Join-Path $PSScriptRoot 'other.git')
            }
            if ($env:CHANGE -eq 'close') { $env:CHANGE = 'closed' }
            if (Test-Path -LiteralPath 'opened') {
                '[{"state":"OPEN","url":"https://github.com/andersoxie/Symphony-Eiffel/pull/999","headRepositoryOwner":{"login":"andersoxie"}}]'
            } elseif ($env:CHANGE -eq 'close-pr') {
                $state = if (git -C "$PSScriptRoot/origin" branch --list codex/issue-37) { 'CLOSED' } else { 'OPEN' }
                '[{"state":"' + $state + '","url":"https://github.com/andersoxie/Symphony-Eiffel/pull/42","headRepositoryOwner":{"login":"andersoxie"}}]'
            } else {
                '[]'
            }
        }
        'issue view' {
            if ($env:CHANGE -eq 'move-head' -and (git -C "$PSScriptRoot/origin" branch --list codex/issue-37)) {
                git -C "$PSScriptRoot/origin" update-ref refs/heads/codex/issue-37 HEAD
            }
            if ($env:CHANGE -eq 'edit') { [IO.File]::AppendAllText($env:SYMPHONY_WORKFLOW_PATH, 'edited') }
            if ($env:CHANGE -eq 'closed') {
                '{"number":37,"state":"CLOSED","labels":[{"name":"symphony"}]}'
            } elseif ($env:CHANGE -eq 'redirect') {
                '{"number":38,"state":"OPEN","labels":[{"name":"symphony"}]}'
            } elseif ($env:CHANGE -eq 'unlabel' -and (git -C "$PSScriptRoot/origin" branch --list codex/issue-37)) {
                '{"number":37,"state":"OPEN","labels":[]}'
            } elseif ($env:ISSUE_RESPONSE) {
                $env:ISSUE_RESPONSE
            } elseif ($env:ISSUE_LABELS) {
                '{"number":37,"state":"OPEN","labels":' + $env:ISSUE_LABELS + '}'
            } else {
                '{"number":37,"state":"OPEN","labels":[{"name":"symphony"}]}'
            }
        }
        'pr create' {
            Copy-Item -LiteralPath $args[-1] -Destination created-body.md
            if ($env:CHANGE -eq 'interrupt-create') {
                Set-Content -LiteralPath opened -Value 999
                [Console]::Error.WriteLine('Simulated exit after PR creation')
                [Environment]::Exit(19)
            }
            if ($env:CHANGE -eq 'guard-after-create') {
                $guard = 'repository/.git/symphony-pending.guard'
                Copy-Item -LiteralPath $guard -Destination snapshot
                Set-Content -LiteralPath $guard -NoNewline -Encoding Ascii -Value 'replacement'
                Set-Content -LiteralPath opened -Value 999
            }
            if ($env:CHANGE -eq 'pause-create' -and -not (Test-Path -LiteralPath 'creating')) {
                Set-Content -LiteralPath creating -Value 1
                while (-not (Test-Path -LiteralPath 'release')) { Start-Sleep -Milliseconds 25 }
            }
            if ($env:CHANGE -eq 'replace-journal') {
                $journal = 'repository/.git/symphony-pending.json'
                Copy-Item -LiteralPath $journal -Destination snapshot
                Set-Content -LiteralPath $journal -NoNewline -Encoding Ascii -Value '{"replacement":true}'
                Set-Content -LiteralPath opened -Value 999
            }
            if ($env:CHANGE -eq 'move-creating') {
                git -C "$PSScriptRoot/origin" update-ref refs/heads/codex/issue-37 HEAD
                Set-Content -LiteralPath opened -Value 999
            }
            'https://github.com/andersoxie/Symphony-Eiffel/pull/999'
        }
        default { throw "Unexpected gh operation $operation" }
    }
}
& "$PSScriptRoot/publisher.ps1" -Stage $Stage
"""


@unittest.skipUnless(os.name == "nt", "The publisher uses Windows PowerShell.")
class PublisherTest(unittest.TestCase):
    def setUp(self):
        build = PUBLISHER.resolve().parents[1] / ".build"
        build.mkdir(exist_ok=True)
        temporary = tempfile.TemporaryDirectory(prefix="publisher ", dir=build)
        self.addCleanup(temporary.cleanup)
        root = Path(temporary.name)
        self.origin = root / "origin"
        self.workspace = root / "github.com_andersoxie_symphony-eiffel_37-0123456789abcdef"
        self.checkout = self.workspace / "repository"
        self.metadata = self.checkout / ".git"
        self.journal = self.metadata / "symphony-pending.json"
        self.guard = self.metadata / "symphony-pending.guard"
        self.calls = self.workspace / "calls"
        self.hook = root / "hook.ps1"
        self.workflow = root / "workflow with spaces.md"
        self.workflow.write_text("Test workflow – å\n", encoding="utf-8")
        (root / "Test-SymphonyPublication.ps1").write_text(
            'param($Checkout, $Tree, $Parent, [switch]$CleanupOnly)\nif ($CleanupOnly) { return }\n'
            'Add-Content -LiteralPath verified -Value $Tree -Encoding Ascii\n'
            'if ($env:CHANGE -eq "fail-tests") { throw "Host integration failed" }\n', encoding="ascii")

        # Keep installed gh, Git credentials and network transports out of these tests.
        system = Path(os.environ["SystemRoot"]) / "System32"
        self.env = dict(SystemRoot=os.environ["SystemRoot"], TEMP=str(root), TMP=str(root), PATHEXT=".EXE;.CMD",
                        PATH=os.pathsep.join(map(str, (Path(shutil.which("git")).parent, system,
                                                        system / "WindowsPowerShell/v1.0"))),
                        GIT_ALLOW_PROTOCOL="file", GIT_CONFIG_NOSYSTEM="1", GIT_CONFIG_GLOBAL=str(root / "config"),
                        GIT_AUTHOR_NAME="Offline", GIT_COMMITTER_NAME="Offline",
                        GIT_AUTHOR_EMAIL="test@example.invalid", GIT_COMMITTER_EMAIL="test@example.invalid",
                        SYMPHONY_REPOSITORY="andersoxie/Symphony-Eiffel", SYMPHONY_RUN_SUCCEEDED="1", SYMPHONY_WORKFLOW_PATH=str(self.workflow),
                        SYMPHONY_WORKFLOW_SHA256=hashlib.sha256(self.workflow.read_bytes()).hexdigest(),
                        SYMPHONY_REQUIRED_LABELS=json.dumps(["symphony"]))
        self.env["MOCK_GIT_REDIRECT"] = f"url.{self.origin.as_posix()}.insteadOf={ORIGIN}"
        self.hook.write_text(HOOK, encoding="utf-8")
        shutil.copyfile(PUBLISHER.parents[1] / "tests/fixtures/default-workflow/offline_git.ps1", root / "offline_git.ps1")
        shutil.copyfile(PUBLISHER, root / "publisher.ps1")
        self.workspace.mkdir()
        (self.origin / "examples").mkdir(parents=True)
        for path in ("examples/a", "examples/b", "note"):
            (self.origin / path).write_text(path + "\n", encoding="utf-8")
        self.git("init", "-b", "main", cwd=self.origin)
        self.git("add", ".", cwd=self.origin)
        self.git("commit", "-m", "Initial", cwd=self.origin)
        self.git("-c", self.env["MOCK_GIT_REDIRECT"], "clone", ORIGIN, "repository", cwd=self.workspace)
        self.handoff("Prepare")

    def git(self, *args, cwd=None):
        result = subprocess.run(["git", *args], env=self.env, cwd=cwd or self.checkout,
                                capture_output=True, timeout=30)
        self.assertEqual(result.returncode, 0, result.stderr)
        return result.stdout.decode("utf-8").strip()

    def handoff(self, stage, error=None):
        result = subprocess.run(["powershell.exe", "-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass",
                                 "-File", self.hook, "-Stage", stage], cwd=self.workspace, env=self.env,
                                capture_output=True, timeout=30)
        if error is None:
            self.assertEqual(result.returncode, 0, result.stderr)
        else:
            self.assertNotEqual(result.returncode, 0, result.stdout)
            self.assertIn(error.encode(), result.stderr)

    def request(self, *paths):
        request = dict(attempt=(self.metadata / "symphony-attempt").read_text(), files=paths,
                       title="Fix issue", summary="Summary", tests="Tested")
        (self.workspace / ".symphony-publish.json").write_text(json.dumps(request), encoding="utf-8")

    def test_repository_must_match_workspace(self):
        self.env["SYMPHONY_REPOSITORY"] = "other/project"
        self.handoff("Prepare", "Unexpected issue workspace")

    def test_default_branch_is_pinned_through_attempt_and_recovery(self):
        head = "refs/remotes/origin/HEAD"
        other = "refs/remotes/origin/other"
        self.git("update-ref", other, "HEAD")
        (self.checkout / "note").write_text("selected")
        self.request("note")
        self.git("symbolic-ref", head, other)
        self.handoff("Publish", "Stale publication request")
        self.assertFalse(self.calls.exists())
        self.assertFalse(self.journal.exists())
        self.handoff("Prepare")
        self.request("note")
        self.env["CHANGE"] = "interrupt"
        self.handoff("Publish", "Simulated publisher exit")
        del self.env["CHANGE"]
        journal = self.journal.read_bytes()
        self.git("symbolic-ref", head, "refs/remotes/origin/main")
        self.handoff("Prepare", "different repository or base branch")
        self.assertEqual(self.journal.read_bytes(), journal)
        # Changing the journal to agree with the new default must still
        # fail against the original guard, before another GitHub call.
        calls = self.calls.read_bytes()
        guard = self.guard.read_bytes()
        pending = json.loads(journal)
        self.journal.write_text(json.dumps({**pending, "base": "main"}))
        self.handoff("Prepare", "pending journal changed")
        self.git("symbolic-ref", head, other)
        self.journal.write_text(json.dumps({**pending, "repository": "other/project"}))
        self.handoff("Prepare", "different repository or base branch")
        self.assertEqual(self.calls.read_bytes(), calls)
        self.assertEqual(self.guard.read_bytes(), guard)
        self.assertEqual(self.git("branch", "--list", BRANCH, cwd=self.origin), "")
        self.journal.write_bytes(journal)
        self.handoff("Prepare")
        self.assertFalse(self.journal.exists())
        self.assertFalse(self.guard.exists())
        self.assertEqual(self.git("show", BRANCH + ":note", cwd=self.origin), "selected")

    def test_default_branch_cannot_be_issue_branch(self):
        self.git("symbolic-ref", "refs/remotes/origin/HEAD", "refs/remotes/origin/" + BRANCH)
        self.handoff("Prepare", "default branch cannot be the issue branch")
        self.assertFalse((self.metadata / "symphony-attempt").exists())

    def test_existing_checkout_accepts_case_changes_only(self):
        self.env["SYMPHONY_REPOSITORY"] = "Andersoxie/symphony-eiffel"
        self.handoff("Prepare")
        self.assertEqual(self.git("remote", "get-url", "origin"), ORIGIN)
        self.git("remote", "set-url", "--push", "origin", ORIGIN.lower())
        self.handoff("Prepare")
        for invalid in (ORIGIN.replace("andersoxie", "other"), ORIGIN.replace("Eiffel", "Other"),
                        ORIGIN.replace("https:", "http:"), ORIGIN.replace("github.com", "example.com"),
                        ORIGIN.removesuffix(".git"), ORIGIN + "/"):
            with self.subTest(fetch=invalid):
                self.git("remote", "set-url", "origin", invalid)
                self.handoff("Prepare", "Unexpected origin")
        self.git("remote", "set-url", "origin", ORIGIN)
        self.git("remote", "set-url", "--add", "--push", "origin", ORIGIN)
        self.handoff("Prepare", "Unexpected origin")

    def assert_rejected(self):
        before = set(self.metadata.iterdir())
        self.handoff("Publish", "unlisted path")
        self.assertEqual(self.git("rev-parse", "HEAD"), self.git("rev-parse", "origin/main"))
        self.assertEqual(self.git("diff", "--cached", "--name-only"), "")
        self.assertFalse(self.calls.exists())
        self.assertFalse(self.journal.exists())
        self.assertEqual(set(self.metadata.iterdir()), before - {self.metadata / "symphony-attempt"})
        self.assertEqual(self.git("branch", "--list", BRANCH, cwd=self.origin), "")

    def test_successful_publication_leaves_labels_for_manual_review(self):
        (self.checkout / "note").write_bytes(b"selected\n")
        self.request("note")
        self.handoff("Publish")
        tree = self.git("rev-parse", BRANCH + "^{tree}", cwd=self.origin)
        self.assertEqual((self.workspace / "verified").read_text().splitlines(), [tree])
        calls = self.calls.read_text().splitlines()
        self.assertEqual(calls.count("pr create"), 1)
        self.assertNotIn("issue edit", calls)

    def test_review_notes_survive_publication_retry(self):
        (self.checkout / "note").write_bytes(b"selected\n")
        self.request("note")
        path = self.workspace / ".symphony-publish.json"
        request = json.loads(path.read_bytes())
        request["review"] = "Check `note`.\nTry a second run."
        path.write_text(json.dumps(request))
        self.env["CHANGE"] = "closed"
        self.handoff("Publish", "no longer eligible")
        del self.env["CHANGE"]
        self.handoff("Prepare")
        self.assertEqual((self.workspace / "created-body.md").read_text(encoding="utf-8"),
                         "Closes #37.\n\nSummary\n\n## Review\n\nCheck `note`.\nTry a second run.\n\n"
                         "Remove the `symphony` label from #37 to pause further runs during review.\n\n"
                         "## Verification\n\nTested\n\nHost build and Windows unit and integration suites passed "
                         "using the host's test scripts and fixtures.\n")
        self.assertNotIn("issue edit", self.calls.read_text().splitlines())

    def test_file_replacing_directory(self):
        directory = self.checkout / "examples"
        directory.rename(self.checkout / "kept")
        directory.write_text("examples/a\n")
        self.request("examples")
        self.assert_rejected()
        self.assertEqual(directory.read_text(), "examples/a\n")
        self.assertTrue((self.checkout / "kept/b").exists())

    def test_directory_replacing_file(self):
        note = self.checkout / "note"
        note.rename(self.checkout / "kept")
        note.mkdir()
        (note / "file").write_text("note\n")
        self.request("note/file")
        self.assert_rejected()
        self.assertEqual((note / "file").read_text(), "note\n")

    def test_malformed_request_cannot_publish_a_different_path(self):
        # A permissive decoder would map the invalid byte to this unrelated file.
        name = "other-\ufffd"
        (self.checkout / name).write_bytes(b"unrelated\n")
        self.request(name)
        path = self.workspace / ".symphony-publish.json"
        path.write_bytes(path.read_bytes().replace(b"\\ufffd", b"\xff"))
        self.handoff("Publish", "Invalid UTF-8")
        self.assertFalse(self.calls.exists())
        self.assertFalse(self.journal.exists())
        self.assertFalse(path.exists())
        self.assertEqual(self.git("rev-parse", "HEAD"), self.git("rev-parse", "origin/main"))
        self.assertEqual(self.git("diff", "--cached", "--name-only"), "")

    def test_unpaired_json_escapes_do_not_alias_a_real_path(self):
        name = "other-\ufffd"
        (self.checkout / name).write_bytes(b"selected\n")
        path = self.workspace / ".symphony-publish.json"
        for escape in (b"\\ud801", b"\\udc01"):
            self.request(name)
            path.write_bytes(path.read_bytes().replace(b"\\ufffd", escape))
            self.handoff("Publish", "Unpaired surrogate")
            self.assertFalse(self.calls.exists())
            self.assertFalse(self.journal.exists())
            self.handoff("Prepare")
        self.request(name)
        request = json.loads(path.read_bytes())
        request["summary"] = "Valid \U0001f680 and literal \\ud801"
        path.write_text(json.dumps(request))
        self.handoff("Publish")
        self.assertEqual(self.git("show", BRANCH + ":" + name, cwd=self.origin), "selected")

    def test_malformed_journal_blocks_recovery_until_restored(self):
        (self.checkout / "note").write_bytes(b"selected\n")
        self.request("note")
        self.env["CHANGE"] = "closed"
        self.handoff("Publish", "no longer eligible")
        del self.env["CHANGE"]
        commit = self.git("rev-parse", "HEAD")
        journal, calls = self.journal.read_bytes(), self.calls.read_bytes()
        damaged = journal.replace(b"Summary", b"Summ\xed\xa0\x80ary")
        self.assertNotEqual(damaged, journal)
        self.journal.write_bytes(damaged)
        self.handoff("Prepare", "Invalid UTF-8")
        self.assertEqual(self.journal.read_bytes(), damaged)
        self.assertEqual(self.calls.read_bytes(), calls)
        self.assertFalse((self.metadata / "symphony-attempt").exists())
        self.assertEqual(self.git("branch", "--list", BRANCH, cwd=self.origin), "")
        self.journal.write_bytes(b"\xef\xbb\xbf" + journal)
        self.handoff("Prepare")
        self.assertEqual(self.git("rev-parse", BRANCH, cwd=self.origin), commit)
        self.assertFalse(self.journal.exists())

    def test_attempt_token_requires_exact_characters(self):
        (self.checkout / "note").write_bytes(b"selected\n")
        self.request("note")
        path = self.workspace / ".symphony-publish.json"
        request = json.loads(path.read_text())
        request["attempt"] += "\u200d"
        path.write_text(json.dumps(request))
        self.handoff("Publish", "Stale publication request")
        self.assertFalse(self.calls.exists())
        self.assertFalse(self.journal.exists())
        self.assertEqual(self.git("rev-parse", "HEAD"), self.git("rev-parse", "origin/main"))
        self.assertEqual(self.git("diff", "--name-only"), "note")

    def test_journal_replacement_while_a_reader_holds_the_file(self):
        parent = self.git("rev-parse", "HEAD")
        (self.checkout / "note").write_bytes(b"selected\n")
        self.git("commit", "-am", "Pending")
        commit = self.git("rev-parse", "HEAD")
        pending = dict(branch=BRANCH, parent=parent, tree=self.git("rev-parse", "HEAD^{tree}"),
                       files=["note"], title="Pending", body="Test")
        original = json.dumps(pending).encode()
        self.journal.write_bytes(original)

        # A persistent reader must block network writes without consuming the journal.
        with self.journal.open("rb"):
            self.handoff("Prepare", "Publication file is busy")
        self.assertEqual(self.journal.read_bytes(), original)
        self.assertFalse(self.calls.exists())
        self.assertFalse(any(self.metadata.glob("????????.???")))

        # On retry hold the journal until its replacement has been written.
        # Ignore the smaller temporary file containing the list of paths.
        def replacement_ready():
            for candidate in self.metadata.glob("????????.???"):
                try:
                    if candidate.stat().st_size >= len(original):
                        return True
                except FileNotFoundError:
                    pass
            return False

        with ThreadPoolExecutor(max_workers=1) as pool:
            with self.journal.open("rb"):
                future = pool.submit(self.handoff, "Prepare")
                while not future.done() and not replacement_ready():
                    time.sleep(0.01)
                time.sleep(0.08)
                self.assertEqual(self.journal.read_bytes(), original)
                self.assertFalse(self.calls.exists())
            future.result()
        self.assertEqual(self.git("rev-parse", BRANCH, cwd=self.origin), commit)
        self.assertEqual(self.calls.read_text().splitlines().count("pr create"), 1)
        self.assertFalse(self.journal.exists())
        self.assertFalse(any(self.metadata.glob("????????.???")))

    def test_recovery_checks_legacy_title_before_pushing(self):
        (self.checkout / "note").write_bytes(b"selected\n")
        self.request("note")
        self.env["CHANGE"] = "closed"
        self.handoff("Publish", "no longer eligible")
        del self.env["CHANGE"]
        commit = self.git("rev-parse", "HEAD")
        journal, calls = self.journal.read_bytes(), self.calls.read_bytes()
        legacy = json.loads(journal)
        del legacy["commit"]
        legacy["title"] = "Bad\u2028break"
        damaged = json.dumps(legacy).encode()
        self.journal.write_bytes(damaged)
        self.handoff("Prepare", "Invalid title")
        self.assertEqual(self.journal.read_bytes(), damaged)
        self.assertEqual(self.calls.read_bytes(), calls)
        self.assertEqual(self.git("branch", "--list", BRANCH, cwd=self.origin), "")
        self.journal.write_bytes(journal)
        self.handoff("Prepare")
        self.assertEqual(self.git("rev-parse", BRANCH, cwd=self.origin), commit)
        self.assertFalse(self.journal.exists())

    def test_title_uses_unicode_letters_and_single_line_scalars(self):
        (self.checkout / "note").write_bytes(b"selected\n")
        path = self.workspace / ".symphony-publish.json"

        def request(title):
            self.request("note")
            payload = json.loads(path.read_bytes())
            payload["title"] = title
            path.write_text(json.dumps(payload))

        for title in ("Bad\u0085break", "Bad\u2028break", "Bad\u2029break", "\U0001f680 rocket", "X" * 121):
            request(title)
            self.handoff("Publish", "Invalid title")
            self.assertFalse(self.calls.exists())
            self.handoff("Prepare")
        title = "\U00010400" + "x" * 119
        request(title)
        self.handoff("Publish")
        self.assertEqual(self.git("log", "-1", "--format=%s", BRANCH, cwd=self.origin), title + " (#37)")

    def test_explicit_rename_with_non_ascii_path(self):
        name = "å [1].txt"
        (self.checkout / "note").rename(self.checkout / name)
        (self.checkout / "examples/a").write_text("unrelated\n")
        self.request("note", name)
        self.handoff("Publish")
        self.assertEqual(self.git("show", BRANCH + ":" + name, cwd=self.origin), "note")
        self.assertEqual(self.git("show", BRANCH + ":examples/a", cwd=self.origin), "examples/a")
        self.assertEqual(self.git("diff", "--name-only"), "examples/a")

    def test_malformed_legacy_journals_are_not_promoted_or_pushed(self):
        parent = self.git("rev-parse", "HEAD")
        (self.checkout / "note").write_bytes(b"selected\n")
        self.git("commit", "-am", "Pending")
        commit = self.git("rev-parse", "HEAD")
        pending = dict(branch=BRANCH, parent=parent, tree=self.git("rev-parse", "HEAD^{tree}"),
                       files=["note"], title="Pending", body="Test")
        for change in (dict(body=["partial", "details"]), dict(body=""), dict(files="note"),
                       dict(files=["note", 9]), dict(branch=BRANCH + "\u200d"),
                       dict(parent=parent + "\u200d"), dict(tree=None)):
            damaged = json.dumps({**pending, **change}).encode()
            self.journal.write_bytes(damaged)
            self.handoff("Prepare", "Invalid pending")
            self.assertEqual(self.journal.read_bytes(), damaged)
            self.assertFalse(self.guard.exists())
            self.assertFalse(self.calls.exists())
            self.assertEqual(self.git("branch", "--list", BRANCH, cwd=self.origin), "")
        self.journal.write_bytes(json.dumps(pending).encode())
        self.handoff("Prepare")
        self.assertEqual(self.git("rev-parse", BRANCH, cwd=self.origin), commit)
        self.assertEqual(self.calls.read_text().splitlines().count("pr create"), 1)
        self.assertFalse(self.guard.exists())
        self.assertFalse(self.journal.exists())

    def test_old_journal_with_unlisted_deletion(self):
        parent = self.git("rev-parse", "HEAD")
        (self.checkout / "note").write_text("requested\n")
        (self.checkout / "examples/a").unlink()
        self.git("commit", "-am", "Old pending commit")
        pending = dict(branch=BRANCH, parent=parent, tree=self.git("rev-parse", "HEAD^{tree}"),
                       files=["note"], title="Old pending commit", body="Test")
        self.journal.write_text(json.dumps(pending))
        self.handoff("Prepare", "unlisted path")
        self.assertFalse(self.calls.exists())
        self.assertTrue(self.journal.exists())
        self.assertEqual(self.git("branch", "--list", BRANCH, cwd=self.origin), "")

    def test_interrupted_staging_only_rolls_back_on_selected_branch(self):
        note = self.checkout / "note"
        note.write_bytes(b"selected\n")
        self.git("add", "note")
        parent, tree = self.git("rev-parse", "HEAD"), self.git("write-tree")
        pending = dict(branch=BRANCH, parent=parent, tree=tree, files=["note"], title="Fix", body="Test")
        self.journal.write_bytes(json.dumps(pending).encode())
        # git status checks the dirty file after branch selection. Move to
        # another branch at the same commit before recovery sees the index.
        note.write_bytes(b"override\n")
        os.utime(note, (1_700_000_000, 1_700_000_000))
        (self.metadata / "info/attributes").write_bytes(b"note filter=movebranch\n")
        self.git("config", "filter.movebranch.clean", "git symbolic-ref HEAD refs/heads/main && cat")
        self.handoff("Prepare", "checkout changed")
        self.assertEqual(self.git("branch", "--show-current"), "main")
        self.assertEqual(self.git("write-tree"), tree)
        self.assertEqual(json.loads(self.journal.read_bytes()), pending)
        self.assertFalse(self.calls.exists())
        self.git("config", "--remove-section", "filter.movebranch")
        self.git("symbolic-ref", "HEAD", "refs/heads/" + BRANCH)
        self.handoff("Prepare")
        self.assertEqual(self.git("diff", "--cached", "--name-only"), "")
        self.assertEqual(note.read_bytes(), b"override\n")
        self.assertFalse(self.journal.exists())

    def test_failed_commit_unstages_unchanged_selection(self):
        note = self.checkout / "note"
        note.write_bytes(b"selected\n")
        self.request("note")
        (self.metadata / "hooks/pre-commit").write_bytes(b"#!/bin/sh\nexit 1\n")
        self.handoff("Publish", "Git commit failed")
        self.assertEqual(self.git("diff", "--cached", "--name-only"), "")
        self.assertEqual(note.read_bytes(), b"selected\n")
        self.assertFalse(self.journal.exists())
        self.assertFalse(self.guard.exists())
        self.assertFalse(self.calls.exists())

    def set_candidate_filter(self, command):
        # A filter runs inside git add on the temporary index. Model another
        # writer precisely between candidate selection and use.
        (self.metadata / "info/attributes").write_bytes(b"note filter=stageother\n")
        script = ('#!/bin/sh\ncase "$GIT_INDEX_FILE" in\n'
                  '  ""|*index) ;;\n'
                  f'  *) {command} || exit 1 ;;\n'
                  'esac\ncat\n')
        (self.metadata / "stage-other.sh").write_bytes(script.encode())
        self.git("config", "filter.stageother.clean", "sh .git/stage-other.sh")
        self.git("config", "filter.stageother.required", "true")

    def test_attempt_cannot_move_to_another_issue_branch_at_same_parent(self):
        (self.checkout / "note").write_bytes(b"selected\n")
        self.request("note")
        other = BRANCH + "-other"
        self.git("switch", "-c", other)
        self.handoff("Publish", "Stale publication request")
        self.assertEqual(self.git("rev-parse", other), self.git("rev-parse", BRANCH))
        self.assertFalse(self.calls.exists())
        self.assertFalse(self.journal.exists())
        self.handoff("Prepare")
        self.request("note")
        self.handoff("Publish")
        self.assertEqual(self.git("show", other + ":note", cwd=self.origin), "selected")

    def test_branch_or_parent_changed_during_candidate_build(self):
        note = self.checkout / "note"
        parent = self.git("rev-parse", "HEAD")
        replacement = self.git("commit-tree", "HEAD^{tree}", "-p", parent, "-m", "Other work")
        note.write_bytes(b"selected\n")
        for command, expected in (("git symbolic-ref HEAD refs/heads/main", parent),
                                  (f"git update-ref HEAD {replacement}", replacement)):
            self.set_candidate_filter(command)
            self.request("note")
            self.handoff("Publish", "checkout changed")
            self.assertEqual(self.git("rev-parse", "main"), parent)
            self.assertEqual(self.git("rev-parse", BRANCH), expected)
            self.assertEqual(self.git("diff", "--cached", "--name-only"), "")
            self.assertEqual(note.read_bytes(), b"selected\n")
            self.assertFalse(self.calls.exists())
            self.assertFalse(self.journal.exists())
            self.git("config", "--remove-section", "filter.stageother")
            self.git("symbolic-ref", "HEAD", "refs/heads/" + BRANCH)
            self.git("update-ref", "HEAD", parent, expected)
            self.handoff("Prepare")
        self.request("note")
        self.handoff("Publish")
        self.assertEqual(self.git("show", BRANCH + ":note", cwd=self.origin), "selected")
        self.assertEqual(self.git("rev-parse", "main"), parent)

    def test_selected_file_staged_during_candidate_build_is_not_overwritten(self):
        note = self.checkout / "note"
        note.write_bytes(b"concurrent staging\n")
        blob = self.git("hash-object", "-w", "note")
        note.write_bytes(b"requested\n")
        self.set_candidate_filter(f"GIT_INDEX_FILE=.git/index git update-index --cacheinfo 100644,{blob},note")
        self.request("note")
        self.handoff("Publish", "staged files changed")
        self.assertEqual(self.git("show", ":note"), "concurrent staging")
        self.assertEqual(note.read_bytes(), b"requested\n")
        self.assertEqual(self.git("rev-parse", "HEAD"), self.git("rev-parse", "origin/main"))
        self.assertFalse(self.calls.exists())
        self.assertTrue(self.journal.exists())
        self.git("config", "--remove-section", "filter.stageother")
        self.git("restore", "--staged", "--", "note")
        self.handoff("Prepare")
        self.assertFalse(self.journal.exists())
        self.request("note")
        self.handoff("Publish")
        self.assertEqual(self.git("show", BRANCH + ":note", cwd=self.origin), "requested")

    def test_failed_commit_keeps_concurrent_staging_and_journal(self):
        note = self.checkout / "note"
        note.write_bytes(b"selected\n")
        self.request("note")
        # A failed pre-commit hook can leave staged changes that differ from both
        # the working file and the tree selected by the publisher.
        hook = self.metadata / "hooks/pre-commit"
        hook.write_bytes(b"#!/bin/sh\nprintf 'staged only\\n' >note\ngit add note\n"
                         b"printf 'working only\\n' >note\nexit 1\n")
        self.handoff("Publish", "staged files changed")
        self.assertEqual(self.git("show", ":note"), "staged only")
        self.assertEqual(note.read_bytes(), b"working only\n")
        journal = self.journal.read_bytes()
        self.handoff("Prepare", "staged files changed")
        self.assertEqual(self.journal.read_bytes(), journal)
        self.assertEqual(self.git("show", ":note"), "staged only")
        self.assertFalse(self.calls.exists())
        self.assertFalse((self.metadata / "symphony-attempt").exists())
        # Explicitly restore the publisher's staged tree, then resume normally.
        self.git("read-tree", json.loads(journal)["tree"])
        self.handoff("Prepare")
        self.assertFalse(self.journal.exists())
        self.assertEqual(self.git("diff", "--cached", "--name-only"), "")
        self.assertEqual(note.read_bytes(), b"working only\n")
        hook.unlink()
        self.request("note")
        self.handoff("Publish")
        self.assertEqual(self.git("show", BRANCH + ":note", cwd=self.origin), "working only")

    def test_push_destination_changed_during_github_lookup(self):
        other = self.origin.parent / "other.git"
        self.git("init", "--bare", str(other))
        (self.checkout / "note").write_bytes(b"selected\n")
        self.request("note")
        self.env["CHANGE"] = "redirect-origin"
        self.handoff("Publish", "Unexpected origin")
        commit = self.git("rev-parse", "HEAD")
        self.assertEqual(self.git("branch", "--list", BRANCH, cwd=other), "")
        self.assertEqual(self.git("branch", "--list", BRANCH, cwd=self.origin), "")
        self.assertEqual(json.loads(self.journal.read_bytes())["commit"], commit)
        self.assertNotIn("pr create", self.calls.read_text())
        self.git("config", "--unset", "remote.origin.pushurl")
        del self.env["CHANGE"]
        self.handoff("Prepare")
        self.assertEqual(self.git("rev-parse", BRANCH, cwd=self.origin), commit)
        self.assertFalse(self.journal.exists())

    def test_recovery_rechecks_local_tip_after_github_lookup(self):
        (self.checkout / "note").write_bytes(b"selected\n")
        self.request("note")
        self.env["CHANGE"] = "closed"
        self.handoff("Publish", "no longer eligible")
        commit = self.git("rev-parse", "HEAD")
        journal = self.journal.read_bytes()
        self.env["CHANGE"] = "amend-during-read"
        self.handoff("Prepare", "checkout changed")
        self.assertNotEqual(self.git("rev-parse", "HEAD"), commit)
        self.assertEqual(self.journal.read_bytes(), journal)
        self.assertFalse((self.metadata / "symphony-attempt").exists())
        self.assertEqual(self.git("branch", "--list", BRANCH, cwd=self.origin), "")
        self.assertNotIn("pr create", self.calls.read_text())
        self.git("update-ref", "HEAD", commit, self.git("rev-parse", "HEAD"))
        del self.env["CHANGE"]
        self.handoff("Prepare")
        self.assertEqual(self.git("rev-parse", BRANCH, cwd=self.origin), commit)
        self.assertEqual(self.calls.read_text().splitlines().count("pr create"), 1)
        self.assertFalse(self.journal.exists())

    def test_recovery_rejects_replaced_commit_with_identical_tree(self):
        (self.checkout / "note").write_bytes(b"selected\n")
        self.request("note")
        self.env["CHANGE"] = "closed"
        self.handoff("Publish", "no longer eligible")
        del self.env["CHANGE"]
        original = self.git("rev-parse", "HEAD")
        journal = self.journal.read_bytes()
        calls = self.calls.read_text()
        self.git("commit", "--amend", "-m", "Unreviewed replacement")
        self.assertNotEqual(self.git("rev-parse", "HEAD"), original)
        self.assertEqual(self.git("rev-parse", "HEAD^{tree}"), self.git("rev-parse", original + "^{tree}"))
        self.handoff("Prepare", "pending commit changed")
        self.assertEqual(self.journal.read_bytes(), journal)
        self.assertEqual(self.calls.read_text(), calls)
        self.assertEqual(self.git("branch", "--list", BRANCH, cwd=self.origin), "")
        # Restore the original tip without changing the index or working files.
        self.git("update-ref", "HEAD", original, self.git("rev-parse", "HEAD"))
        self.handoff("Prepare")
        self.assertEqual(self.git("rev-parse", BRANCH, cwd=self.origin), original)
        self.assertFalse(self.journal.exists())

    def test_interrupted_journal_update_preserves_pinned_commit(self):
        (self.checkout / "note").write_bytes(b"selected\n")
        self.request("note")
        self.env["CHANGE"] = "closed"
        self.handoff("Publish", "no longer eligible")
        del self.env["CHANGE"]
        # Simulate interruption after the guard was pinned but before the
        # corresponding journal update became visible.
        pending = json.loads(self.journal.read_bytes())
        guard, calls = self.guard.read_bytes(), self.calls.read_bytes()
        self.guard.unlink()
        self.handoff("Prepare", "Missing publication guard")
        self.assertEqual(self.calls.read_bytes(), calls)
        self.guard.write_bytes(guard)
        original = pending.pop("commit")
        pending.pop("guarded")
        journal = json.dumps(pending).encode()
        self.journal.write_bytes(journal)
        self.git("commit", "--amend", "-m", "Unreviewed replacement")
        amended = self.git("rev-parse", "HEAD")
        for tip in (amended, pending["parent"]):
            self.git("update-ref", "HEAD", tip)
            self.handoff("Prepare", "pending commit changed")
            self.assertEqual(self.git("write-tree"), pending["tree"])
            self.assertEqual(self.journal.read_bytes(), journal)
            self.assertEqual(self.guard.read_bytes(), guard)
            self.assertEqual(self.calls.read_bytes(), calls)
            self.assertEqual(self.git("branch", "--list", BRANCH, cwd=self.origin), "")
        self.git("update-ref", "HEAD", original)
        self.handoff("Prepare")
        self.assertEqual(self.git("rev-parse", BRANCH, cwd=self.origin), original)
        self.assertEqual(self.calls.read_text().splitlines().count("pr create"), 1)
        self.assertFalse(self.journal.exists())
        self.assertFalse(self.guard.exists())

    def test_interrupted_journal_rejects_an_extra_parent(self):
        parent = self.git("rev-parse", "HEAD")
        (self.checkout / "note").write_bytes(b"selected\n")
        self.git("add", "note")
        tree = self.git("write-tree")
        other = self.git("commit-tree", tree, "-m", "Other history")
        merge = self.git("commit-tree", tree, "-p", parent, "-p", other, "-m", "Merge")
        self.git("update-ref", "HEAD", merge, parent)
        pending = dict(branch=BRANCH, parent=parent, tree=tree, files=["note"], title="Fix", body="Test")
        self.journal.write_text(json.dumps(pending))
        self.handoff("Prepare", "pending commit changed")
        self.assertTrue(self.journal.exists())
        self.assertFalse(self.calls.exists())
        self.assertEqual(self.git("branch", "--list", BRANCH, cwd=self.origin), "")

    def test_issue_identity_requires_an_integer_and_exact_open_state(self):
        (self.checkout / "note").write_bytes(b"selected\n")
        self.request("note")
        issue = '{"number":37,"state":"OPEN","labels":[{"name":"symphony"}]}'
        for stage, response in (("Publish", issue.replace("37", "37.000000000000000000001")),
                                ("Prepare", issue.replace("37", '"37"')),
                                ("Prepare", issue.replace("OPEN", "O\\u200dPEN"))):
            self.env["ISSUE_RESPONSE"] = response
            self.handoff(stage, "no longer eligible")
            self.assertTrue(self.journal.exists())
            self.assertTrue(self.guard.exists())
            self.assertEqual(self.git("branch", "--list", BRANCH, cwd=self.origin), "")
            self.assertNotIn("pr create", self.calls.read_text())
        self.env["ISSUE_RESPONSE"] = issue
        self.handoff("Prepare")
        self.assertEqual(self.calls.read_text().splitlines().count("pr create"), 1)
        self.assertFalse(self.journal.exists())
        self.assertFalse(self.guard.exists())

    def test_closed_during_pr_lookup_then_redirected_on_retry(self):
        (self.checkout / "note").write_bytes(b"requested\n")
        self.request("note")
        for stage, change in (("Publish", "close"), ("Prepare", "redirect")):
            self.env["CHANGE"] = change
            self.handoff(stage, "no longer eligible")
            self.assertTrue(self.journal.exists())
            self.assertFalse((self.metadata / "symphony-attempt").exists())
            self.assertNotIn("pr create", self.calls.read_text())
            self.assertEqual(self.git("branch", "--list", BRANCH, cwd=self.origin), "")

    def test_workflow_changes_during_issue_read_then_stricter_retry(self):
        (self.checkout / "note").write_bytes(b"requested\n")
        self.request("note")
        self.env["CHANGE"] = "edit"
        self.handoff("Publish", "Workflow changed")
        self.assertTrue(self.journal.exists())
        self.assertEqual(self.git("branch", "--list", BRANCH, cwd=self.origin), "")
        del self.env["CHANGE"]
        self.env["SYMPHONY_WORKFLOW_SHA256"] = hashlib.sha256(self.workflow.read_bytes()).hexdigest()
        self.env["SYMPHONY_REQUIRED_LABELS"] = json.dumps(["symphony", "approved"])
        self.handoff("Prepare", "no longer eligible")
        self.assertNotIn("pr create", self.calls.read_text())
        self.assertTrue(self.journal.exists())
        self.assertFalse((self.metadata / "symphony-attempt").exists())
        self.assertEqual(self.git("branch", "--list", BRANCH, cwd=self.origin), "")

    def test_distinct_labels_block_publication_and_recovery(self):
        (self.checkout / "note").write_bytes(b"requested\n")
        self.request("note")
        plane = "\u2708\ufe0f feature"
        self.env["SYMPHONY_REQUIRED_LABELS"] = json.dumps(["symphony", plane])

        # Windows PowerShell's linguistic comparisons ignore both differences.
        for stage, names in (("Publish", ["symphony", "\u2708 feature"]),
                             ("Prepare", ["symphony\u200d", plane])):
            self.env["ISSUE_LABELS"] = json.dumps([dict(name=name) for name in names])
            self.handoff(stage, "no longer eligible")
            self.assertTrue(self.journal.exists())
            self.assertNotIn("pr create", self.calls.read_text())
            self.assertEqual(self.git("branch", "--list", BRANCH, cwd=self.origin), "")
            self.env["SYMPHONY_RUN_SUCCEEDED"] = "0"

        commit = self.git("rev-parse", "HEAD")
        self.env["ISSUE_LABELS"] = json.dumps([dict(name=" Symphony "), dict(name=plane.upper())])
        self.handoff("Prepare")
        self.assertEqual(self.git("rev-parse", BRANCH, cwd=self.origin), commit)
        self.assertEqual(self.calls.read_text().splitlines().count("pr create"), 1)
        self.assertFalse(self.journal.exists())

    def test_remote_tip_changed_during_final_eligibility_check(self):
        (self.checkout / "note").write_bytes(b"selected\n")
        self.request("note")
        self.env["CHANGE"] = "move-head"
        self.handoff("Publish", "remote branch changed")
        self.assertTrue(self.journal.exists())
        self.assertNotIn("pr create", self.calls.read_text())
        self.assertFalse((self.metadata / "symphony-pr-url").exists())
        self.assertFalse((self.metadata / "symphony-pr-body.md").exists())
        del self.env["CHANGE"]
        self.handoff("Prepare")
        self.assertEqual(self.git("rev-parse", BRANCH, cwd=self.origin), self.git("rev-parse", "HEAD"))
        self.assertEqual(self.calls.read_text().splitlines().count("pr create"), 1)
        self.assertFalse(self.journal.exists())

    def test_prepare_cleans_orphaned_guard_after_journal_removal(self):
        self.guard.write_bytes(b"left after journal removal")
        self.handoff("Prepare")
        self.assertFalse(self.guard.exists())
        self.assertFalse(self.calls.exists())
        (self.checkout / "note").write_bytes(b"selected\n")
        self.request("note")
        self.handoff("Publish")
        self.assertEqual(self.calls.read_text().splitlines().count("pr create"), 1)
        self.assertFalse(self.journal.exists())
        self.assertFalse(self.guard.exists())

    def test_journal_replaced_by_post_commit_hook(self):
        (self.checkout / "note").write_bytes(b"selected\n")
        self.request("note")
        hook = self.metadata / "hooks/post-commit"
        hook.write_bytes(b"#!/bin/sh\ncp .git/symphony-pending.json .git/original\n"
                         b"sed 's/Summary/Replaced/' .git/original >.git/symphony-pending.json\n")
        self.handoff("Publish", "pending journal changed")
        changed = self.journal.read_bytes()
        self.assertIn("Replaced", json.loads(changed)["body"])
        # A new PowerShell process must remember the mismatch on automatic retry.
        self.handoff("Prepare", "pending journal changed")
        self.assertEqual(self.journal.read_bytes(), changed)
        self.assertTrue(self.guard.exists())
        self.assertFalse(self.calls.exists())
        self.assertEqual(self.git("branch", "--list", BRANCH, cwd=self.origin), "")
        commit = self.git("rev-parse", "HEAD")
        self.journal.write_bytes((self.metadata / "original").read_bytes())
        self.handoff("Prepare")
        self.assertEqual(self.git("rev-parse", BRANCH, cwd=self.origin), commit)
        self.assertEqual(self.calls.read_text().splitlines().count("pr create"), 1)
        self.assertFalse(self.journal.exists())
        self.assertFalse(self.guard.exists())

    def test_process_exit_releases_the_checkout_for_recovery(self):
        (self.checkout / "note").write_bytes(b"selected\n")
        self.request("note")
        self.env["CHANGE"] = "interrupt"
        self.handoff("Publish", "Simulated publisher exit")
        commit = self.git("rev-parse", "HEAD")
        self.assertEqual(json.loads(self.journal.read_bytes())["commit"], commit)
        self.assertTrue(self.guard.exists())
        self.assertEqual(self.git("branch", "--list", BRANCH, cwd=self.origin), "")
        del self.env["CHANGE"]
        self.handoff("Prepare")
        self.assertEqual(self.git("rev-parse", BRANCH, cwd=self.origin), commit)
        self.assertEqual(self.calls.read_text().splitlines().count("pr create"), 1)
        self.assertFalse(self.journal.exists())
        self.assertFalse(self.guard.exists())

    def test_locked_attempt_does_not_leave_cancelled_request_for_replay(self):
        (self.checkout / "note").write_bytes(b"selected\n")
        self.request("note")
        parent = self.git("rev-parse", "HEAD")
        self.env["SYMPHONY_RUN_SUCCEEDED"] = "0"
        with (self.metadata / "symphony-attempt").open("rb"):
            self.handoff("Publish", "IOException")
            self.assertFalse((self.workspace / ".symphony-publish.json").exists())
        self.env["SYMPHONY_RUN_SUCCEEDED"] = "1"
        self.handoff("Publish")
        self.assertEqual(self.git("rev-parse", "HEAD"), parent)
        self.assertFalse(self.calls.exists())
        self.assertFalse((self.metadata / "symphony-attempt").exists())

    def test_locked_body_cannot_prevent_revocation_of_cancelled_request(self):
        (self.checkout / "note").write_bytes(b"selected\n")
        self.request("note")
        body = self.metadata / "symphony-pr-body.md"
        body.write_bytes(b"abandoned")
        parent = self.git("rev-parse", "HEAD")
        self.env["SYMPHONY_RUN_SUCCEEDED"] = "0"
        with body.open("rb"):
            self.handoff("Publish")
            self.assertFalse((self.metadata / "symphony-attempt").exists())
            self.assertFalse((self.workspace / ".symphony-publish.json").exists())
        self.env["SYMPHONY_RUN_SUCCEEDED"] = "1"
        self.handoff("Publish")
        self.assertEqual(self.git("rev-parse", "HEAD"), parent)
        self.assertFalse(self.calls.exists())
        self.handoff("Prepare")
        self.assertFalse(body.exists())

    def test_interrupted_creation_releases_body_and_reuses_open_pr(self):
        (self.checkout / "note").write_bytes(b"selected\n")
        self.request("note")
        self.env["CHANGE"] = "interrupt-create"
        self.handoff("Publish", "Simulated exit after PR creation")
        self.assertTrue(self.journal.exists())
        self.assertTrue(self.guard.exists())
        del self.env["CHANGE"]
        self.handoff("Prepare")
        self.assertEqual(self.calls.read_text().splitlines().count("pr create"), 1)
        self.assertFalse((self.metadata / "symphony-pr-body.md").exists())
        self.assertFalse(self.journal.exists())
        self.assertFalse(self.guard.exists())

    def test_prepare_cannot_replay_an_inflight_pr_creation(self):
        (self.checkout / "note").write_bytes(b"selected\n")
        self.request("note")
        self.env["CHANGE"] = "pause-create"
        with ThreadPoolExecutor(max_workers=1) as pool:
            publishing = pool.submit(self.handoff, "Publish")
            try:
                deadline = time.monotonic() + 15
                while not (self.workspace / "creating").exists():
                    if publishing.done():
                        publishing.result()
                        self.fail("Publisher did not reach PR creation")
                    self.assertLess(time.monotonic(), deadline)
                    time.sleep(0.02)
                journal, guard = self.journal.read_bytes(), self.guard.read_bytes()
                body = self.metadata / "symphony-pr-body.md"
                self.assertEqual(body.read_bytes(), json.loads(journal)["body"].encode("utf-8"))
                with self.assertRaises(PermissionError):
                    body.write_bytes(b"unreviewed")
                self.handoff("Prepare", "Publication already in progress")
                self.assertEqual(self.journal.read_bytes(), journal)
                self.assertEqual(self.guard.read_bytes(), guard)
                self.assertFalse((self.metadata / "symphony-attempt").exists())
            finally:
                (self.workspace / "release").touch()
            publishing.result()
        self.assertEqual(self.calls.read_text().splitlines().count("pr create"), 1)
        self.assertFalse(self.journal.exists())
        self.assertFalse(self.guard.exists())
        # The next attempt can acquire the same checkout immediately.
        self.handoff("Prepare")
        self.assertTrue((self.metadata / "symphony-attempt").exists())

    def test_guard_removed_during_commit_cannot_be_recreated(self):
        (self.checkout / "note").write_bytes(b"selected\n")
        self.request("note")
        hook = self.metadata / "hooks/post-commit"
        hook.write_bytes(b"#!/bin/sh\nmv .git/symphony-pending.guard .git/original\n")
        self.handoff("Publish", "Missing publication guard")
        self.handoff("Prepare", "Missing publication guard")
        self.assertFalse(self.calls.exists())
        self.assertFalse(self.guard.exists())
        self.assertEqual(self.git("branch", "--list", BRANCH, cwd=self.origin), "")
        (self.metadata / "original").rename(self.guard)
        self.handoff("Prepare")
        self.assertFalse(self.guard.exists())
        self.assertFalse(self.journal.exists())
        self.assertEqual(self.calls.read_text().splitlines().count("pr create"), 1)

    def test_guard_changed_during_lookup_blocks_push_and_recovers(self):
        (self.checkout / "note").write_bytes(b"selected\n")
        self.request("note")
        self.env["CHANGE"] = "closed"
        self.handoff("Publish", "no longer eligible")
        journal, guard = self.journal.read_bytes(), self.guard.read_bytes()
        self.env["CHANGE"] = "guard-before-push"
        self.handoff("Prepare", "pending guard changed")
        self.assertEqual(self.journal.read_bytes(), journal)
        self.assertEqual(self.guard.read_bytes(), b"replacement")
        self.assertEqual(self.git("branch", "--list", BRANCH, cwd=self.origin), "")
        self.guard.write_bytes(guard)
        del self.env["CHANGE"]
        self.handoff("Prepare")
        self.assertEqual(self.calls.read_text().splitlines().count("pr create"), 1)
        self.assertFalse(self.guard.exists())
        self.assertFalse(self.journal.exists())

    def test_guard_changed_during_creation_is_preserved(self):
        (self.checkout / "note").write_bytes(b"selected\n")
        self.request("note")
        self.env["CHANGE"] = "guard-after-create"
        self.handoff("Publish", "pending guard changed")
        self.assertEqual(self.guard.read_bytes(), b"replacement")
        self.assertTrue(self.journal.exists())
        self.assertFalse((self.metadata / "symphony-pr-url").exists())
        self.guard.write_bytes((self.workspace / "snapshot").read_bytes())
        del self.env["CHANGE"]
        self.handoff("Prepare")
        self.assertEqual(self.calls.read_text().splitlines().count("pr create"), 1)
        self.assertFalse(self.guard.exists())
        self.assertFalse(self.journal.exists())

    def test_journal_replacement_during_pr_creation_is_not_consumed(self):
        (self.checkout / "note").write_bytes(b"selected\n")
        self.request("note")
        self.env["CHANGE"] = "replace-journal"
        self.handoff("Publish", "pending journal changed")
        self.assertEqual(self.journal.read_bytes(), b'{"replacement":true}')
        self.assertFalse((self.metadata / "symphony-pr-url").exists())
        self.assertFalse((self.metadata / "symphony-pr-body.md").exists())
        self.assertFalse((self.metadata / "symphony-attempt").exists())
        # Restoring the original verified journal can reuse the open draft.
        del self.env["CHANGE"]
        self.journal.write_bytes((self.workspace / "snapshot").read_bytes())
        self.handoff("Prepare")
        self.assertEqual(self.calls.read_text().splitlines().count("pr create"), 1)
        self.assertFalse(self.journal.exists())
        self.assertTrue((self.metadata / "symphony-pr-url").read_text().endswith("/999"))

    def update_issue_base(self):
        self.git("fetch", self.origin.as_posix(), "main:refs/remotes/origin/main")
        self.git("merge", "--ff-only", "origin/main")
        self.handoff("Prepare")

    def install_host_verifier(self):
        # Both checkouts start before --repo. Model the unit test's dependency
        # on the matching SYM_WORKFLOW_STORE constructor without running Eiffel.
        scripts = self.origin / "scripts"
        fixture = self.origin / "tests/fixtures/integration"
        scripts.mkdir(parents=True)
        fixture.mkdir(parents=True)
        for name in ("resolve-ecf.ps1", "test-workspace-cleanup.ps1"):
            (scripts / name).touch()
        (scripts / "build.ps1").write_text(
            'if ($env:FAIL_STEP -eq "build") { exit 31 }\n'
            'if ((Get-Content -Raw src/sample.e) -cne "candidate" -or (Test-Path src/unrelated.e)) { exit 41 }\n')
        (scripts / "test.ps1").write_text(
            '$ErrorActionPreference = "Stop"\n'
            'if ($env:FAIL_STEP -eq "test") { exit 32 }\n'
            'foreach ($file in "tests/support/root.e", "tests/fixtures/duplicate_issues.json", "examples/issues.json") '
            '{ if ((Get-Content -Raw $file) -cne "host") { exit 42 } }\n'
            '$required = Get-Content -Raw tests/unit/test.e\n'
            'if ((Get-Content -Raw src/store.e) -cne $required) { exit 43 }\n'
            'Add-Content -LiteralPath "$env:TEMP/unit-results" -Value $required -Encoding Ascii\n')
        (scripts / "integration-test.ps1").write_text(
            'if ($env:FAIL_STEP -eq "integration-test") { exit 33 }\n'
            'if ((Get-Content -Raw tests/fixtures/integration/fake_codex.sh) -match "\\r") { exit 45 }\n')
        (fixture / "fake_codex.sh").write_bytes(b"#!/bin/bash\nexit 0\n")
        for name in ("WORKFLOW.md", "issues.json"):
            (fixture / name).touch()
        for name in ("tests/support/root.e", "tests/fixtures/duplicate_issues.json", "examples/issues.json",
                     "tests/unit/test.e", "src/store.e", "src/sample.e", "symphony.ecf"):
            path = self.origin / name
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text("make" if name in ("tests/unit/test.e", "src/store.e") else "host")
        self.git("add", ".", cwd=self.origin)
        self.git("commit", "-m", "Before --repo", cwd=self.origin)
        root = self.hook.parent
        self.host = root / "host"
        self.git("clone", self.origin.as_posix(), "host", cwd=root)
        self.git("config", "core.autocrlf", "true", cwd=self.host)
        helper = "Test-SymphonyPublication.ps1"
        shutil.copyfile(PUBLISHER.with_name(helper), self.host / "scripts" / helper)
        (root / helper).write_text(
            'param($Checkout, $Tree, $Parent, [switch]$CleanupOnly)\n'
            'if ($env:CHANGE -eq "interrupt-verify") {\n'
            '    function git {\n'
            '        git.exe @args\n'
            '        if ($LASTEXITCODE -eq 0 -and $args -contains "restore" -and $args -contains "src") {\n'
            '            [Console]::Error.WriteLine("Interrupted verifier"); [Environment]::Exit(19)\n'
            '        }\n'
            '    }\n'
            '}\n'
            '& "$PSScriptRoot/host/scripts/Test-SymphonyPublication.ps1" @PSBoundParameters\n')
        self.update_issue_base()
        (self.checkout / "src/sample.e").write_text("candidate")

    def upgrade_verification_host(self):
        for name in ("src/store.e", "tests/unit/test.e"):
            (self.origin / name).write_text("make_with_repository")
        self.git("commit", "-am", "Add --repo and its unit test", cwd=self.origin)
        self.git("pull", "--ff-only", cwd=self.host)

    def test_existing_workspace_uses_compatible_trusted_tests_after_upgrade(self):
        self.install_host_verifier()
        self.upgrade_verification_host()
        # A previous issue commit is absent from the trusted host clone. Its
        # test scripts and inputs must not be used as the verification baseline.
        (self.checkout / "scripts/test.ps1").write_text("exit 44")
        (self.checkout / "tests/unit/test.e").write_text("worker")
        self.git("commit", "-am", "Previous issue change")
        self.git("push", self.origin.as_posix(), BRANCH)
        self.git("update-ref", "refs/remotes/origin/" + BRANCH, "HEAD")
        self.handoff("Prepare")
        (self.checkout / "note").write_bytes(b"documentation only\n")
        self.request("note")
        self.handoff("Publish")
        self.assertEqual((self.hook.parent / "unit-results").read_text().splitlines(), ["make"])
        self.assertEqual(self.git("rev-parse", BRANCH, cwd=self.origin), self.git("rev-parse", "HEAD"))

    def test_pending_commit_survives_host_upgrade_and_failed_retest(self):
        self.install_host_verifier()
        self.request("src/sample.e")
        self.env["CHANGE"] = "interrupt"
        self.handoff("Publish", "Simulated publisher exit")
        del self.env["CHANGE"]
        pending = self.git("rev-parse", "HEAD")
        before = (self.journal.read_bytes(), self.guard.read_bytes(), self.calls.read_bytes())
        self.upgrade_verification_host()
        (self.checkout / "src/sample.e").write_text("uncommitted")
        self.env["FAIL_STEP"] = "test"
        self.handoff("Prepare", "test.ps1 failed with exit code 32")
        self.assertEqual((self.journal.read_bytes(), self.guard.read_bytes(), self.calls.read_bytes()), before)
        self.assertEqual(self.git("branch", "--list", BRANCH, cwd=self.origin), "")
        del self.env["FAIL_STEP"]
        self.handoff("Prepare")
        self.assertEqual((self.hook.parent / "unit-results").read_text().splitlines(), ["make", "make"])
        self.assertEqual(self.git("rev-parse", BRANCH, cwd=self.origin), pending)
        self.assertEqual((self.checkout / "src/sample.e").read_text(), "uncommitted")
        self.assertFalse(self.journal.exists())
        self.assertFalse(self.guard.exists())
        self.assertNotIn("issue edit", self.calls.read_text().splitlines())

    def test_current_workspace_uses_upgraded_tests(self):
        self.install_host_verifier()
        self.upgrade_verification_host()
        self.update_issue_base()
        self.request("src/sample.e")
        self.handoff("Publish")
        self.assertEqual((self.hook.parent / "unit-results").read_text().splitlines(), ["make_with_repository"])

    def test_missing_shared_history_blocks_verification(self):
        self.install_host_verifier()
        # Identical installed files alone do not establish trusted ancestry.
        unrelated = self.git("commit-tree", "HEAD^{tree}", "-m", "Unrelated root", cwd=self.host)
        self.git("update-ref", "HEAD", unrelated, cwd=self.host)
        parent = self.git("rev-parse", "HEAD")
        self.request("src/sample.e")
        self.handoff("Publish", "No shared verification baseline")
        self.assertEqual(self.git("rev-parse", "HEAD"), parent)
        self.assertEqual(self.git("diff", "--cached", "--name-only"), "")
        self.assertFalse(self.journal.exists())
        self.assertFalse(self.calls.exists())
        self.assertFalse((self.hook.parent / "unit-results").exists())

    def test_host_child_failures_clean_candidate_and_preserve_checkout(self):
        root = self.hook.parent
        self.install_host_verifier()
        parent = self.git("rev-parse", "HEAD")
        for step, code in (("build", 31), ("test", 32), ("integration-test", 33)):
            self.env["FAIL_STEP"] = step
            self.handoff("Prepare")
            self.request("src/sample.e", "symphony.ecf")
            self.handoff("Publish", f"{step}.ps1 failed with exit code {code}")
            self.assertEqual(self.git("rev-parse", "HEAD"), parent)
            self.assertEqual(self.git("diff", "--cached", "--name-only"), "")
            self.assertEqual((self.checkout / "src/sample.e").read_text(), "candidate")
            self.assertFalse(self.calls.exists())
            self.assertFalse(self.journal.exists())
            self.assertFalse(self.guard.exists())
            self.assertEqual(list(root.glob("sym-*")), [])

    def interrupt_verification(self, *paths):
        self.request(*paths)
        self.env["CHANGE"] = "interrupt-verify"
        self.handoff("Publish", "Interrupted verifier")
        del self.env["CHANGE"]
        abandoned, = self.hook.parent.glob("sym-*")
        self.assertTrue((abandoned / "candidate/src/sample.e").is_file())
        self.assertFalse(self.journal.exists())
        self.assertFalse((self.workspace / ".symphony-publish.json").exists())
        self.assertEqual(self.git("diff", "--cached", "--name-only"), "")
        return abandoned

    def test_interrupted_windows_cleanup_preserves_external_links(self):
        self.install_host_verifier()
        abandoned = self.interrupt_verification("src/sample.e", "symphony.ecf")
        other = self.hook.parent / ("sym-" + "0" * 32)
        other.mkdir()
        # A forced hook timeout can leave the Windows cleanup fixture intact.
        sentinel = other / "sentinel"
        sentinel.write_bytes(b"keep")
        try:
            os.link(sentinel, abandoned / "shared")
        except PermissionError:
            self.skipTest("Windows denied hard-link creation")
        sentinel.chmod(stat.S_IREAD)
        junction = subprocess.run(
            ["powershell.exe", "-NoProfile", "-NonInteractive", "-Command",
             "$ErrorActionPreference = 'Stop'; try { New-Item -ItemType Junction -Path ./link "
             "-Target $env:OTHER_DIRECTORY | Out-Null } catch [UnauthorizedAccessException] { exit 77 }"],
            cwd=abandoned, env=dict(self.env, OTHER_DIRECTORY=str(other)), timeout=30)
        if junction.returncode == 77:
            self.skipTest("Windows denied junction creation")
        junction.check_returncode()
        self.handoff("Prepare")
        self.assertFalse(abandoned.exists())
        self.assertEqual(sentinel.read_bytes(), b"keep")
        self.assertTrue(sentinel.stat().st_file_attributes & stat.FILE_ATTRIBUTE_READONLY)

    def test_interrupted_verifier_cleans_up_and_retests_uncommitted_selection(self):
        self.install_host_verifier()
        root = self.hook.parent
        (self.checkout / ".gitattributes").write_bytes(b"src/sample.e export-ignore\n")
        (self.checkout / "src/unrelated.e").write_text("local")
        (self.checkout / "examples/issues.json").write_text("worker")
        paths = (".gitattributes", "src/sample.e", "symphony.ecf", "examples/issues.json")
        abandoned = self.interrupt_verification(*paths)
        self.handoff("Prepare")
        self.assertFalse(abandoned.exists())
        self.assertFalse(self.calls.exists())
        self.request(*paths)
        self.handoff("Publish")
        self.assertEqual(self.git("show", BRANCH + ":src/sample.e", cwd=self.origin), "candidate")
        self.assertEqual(self.git("status", "--porcelain"), "?? src/unrelated.e")
        self.assertEqual(list(root.glob("sym-*")), [])
        self.assertNotIn("issue edit", self.calls.read_text().splitlines())

    def test_host_failure_blocks_commit_and_retry_push(self):
        parent = self.git("rev-parse", "HEAD")
        (self.checkout / "note").write_bytes(b"selected\n")
        self.request("note")
        self.env["CHANGE"] = "fail-tests"
        self.handoff("Publish", "Host integration failed")
        self.assertEqual(self.git("rev-parse", "HEAD"), parent)
        self.assertEqual(self.git("diff", "--cached", "--name-only"), "")
        self.assertFalse(self.journal.exists())
        self.assertFalse(self.calls.exists())
        self.handoff("Prepare")
        self.request("note")
        self.env["CHANGE"] = "interrupt"
        self.handoff("Publish", "Simulated publisher exit")
        self.assertEqual(self.git("branch", "--list", BRANCH, cwd=self.origin), "")
        before = self.calls.read_bytes()
        self.env["CHANGE"] = "fail-tests"
        self.handoff("Prepare", "Host integration failed")
        self.assertEqual(self.calls.read_bytes(), before)
        self.assertEqual(self.git("branch", "--list", BRANCH, cwd=self.origin), "")
        self.assertTrue(self.journal.exists())
        self.assertTrue(self.guard.exists())
        del self.env["CHANGE"]
        self.handoff("Prepare")
        self.assertFalse(self.journal.exists())
        tree = self.git("rev-parse", "HEAD^{tree}")
        self.assertEqual((self.workspace / "verified").read_text().splitlines(), [tree] * 4)
        self.assertEqual(self.git("rev-parse", BRANCH, cwd=self.origin), self.git("rev-parse", "HEAD"))
        self.assertFalse(self.guard.exists())
        self.assertNotIn("issue edit", self.calls.read_text().splitlines())

    def test_remote_tip_changed_during_pr_creation(self):
        (self.checkout / "note").write_bytes(b"selected\n")
        self.request("note")
        self.env["CHANGE"] = "move-creating"
        self.handoff("Publish", "remote branch changed")
        self.assertTrue(self.journal.exists())
        self.assertFalse((self.metadata / "symphony-pr-url").exists())
        self.assertFalse((self.metadata / "symphony-pr-body.md").exists())
        del self.env["CHANGE"]
        self.handoff("Prepare")
        self.assertEqual(self.git("rev-parse", BRANCH, cwd=self.origin), self.git("rev-parse", "HEAD"))
        self.assertEqual(self.calls.read_text().splitlines().count("pr create"), 1)
        self.assertTrue((self.metadata / "symphony-pr-url").read_text().endswith("/999"))
        self.assertFalse(self.journal.exists())

    def test_existing_pr_closed_during_push(self):
        (self.checkout / "note").write_bytes(b"selected\n")
        self.request("note")
        self.env["CHANGE"] = "close-pr"
        for stage in ("Publish", "Prepare"):
            self.handoff(stage, "already closed or merged")
            self.assertTrue(self.journal.exists())
            self.assertFalse((self.metadata / "symphony-pr-url").exists())
            self.assertNotIn("pr create", self.calls.read_text())

    def test_unlabelled_during_push_then_eligible_again(self):
        (self.checkout / "note").write_bytes(b"requested\n")
        self.request("note")
        self.env["CHANGE"] = "unlabel"
        self.handoff("Publish", "no longer eligible")
        commit = self.git("rev-parse", "HEAD")
        self.assertEqual(self.git("rev-parse", BRANCH, cwd=self.origin), commit)
        self.assertNotIn("pr create", self.calls.read_text())
        self.assertTrue(self.journal.exists())
        self.assertFalse((self.metadata / "symphony-pr-body.md").exists())
        del self.env["CHANGE"]
        self.handoff("Prepare")
        self.assertEqual(self.git("rev-parse", BRANCH, cwd=self.origin), commit)
        self.assertEqual(self.calls.read_text().splitlines().count("pr create"), 1)
        self.assertFalse(self.journal.exists())
        self.assertFalse((self.metadata / "symphony-pr-body.md").exists())


if __name__ == "__main__":
    unittest.main()
