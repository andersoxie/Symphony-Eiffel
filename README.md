# Symphony Eiffel

Symphony Eiffel is a native Eiffel implementation of OpenAI's draft
[Symphony service specification](https://github.com/openai/symphony/blob/main/SPEC.md). It reads a
repository-owned `WORKFLOW.md`, polls a tracker, creates a contained workspace per issue, and drives
Codex through the app-server JSONL protocol.

This repository targets a practical local-production profile: GitHub Issues or a read-only JSON file
is the tracker, workspaces and hooks run on the local host, and structured JSON Lines are the
operator surface. It is not a general distributed workflow engine or a hosted control plane.

**Running from the repository root without a workflow path selects [Symphony's own Windows
workflow](WORKFLOW.md).** It can post the final answer on an issue, push changes and open draft
pull requests for `andersoxie/Symphony-Eiffel`. See the [execution example](#run-symphony-on-itself-windows)
or choose the [local JSON demo](#local-json-demo) explicitly.

## Supported profile

| Area | Included |
| --- | --- |
| Workflow | Markdown with EiffelStudio YAML front matter, typed defaults, strict prompt rendering, reload support |
| Trackers | `github` for repository issues; `json_file` for local production/automation; `memory` for deterministic tests |
| Execution | Per-issue local workspaces, lifecycle hooks, Codex app-server over stdio JSONL |
| Policy | Active/terminal states, required labels, global/per-state concurrency, retry backoff |
| Observability | Structured JSONL events with issue and session context; secret-looking fields redacted |

Symphony uses the EiffelStudio YAML library to read workflow front matter. The document must
be a mapping with unique string keys. Collections can use block or flow style, including
multiline `[]` and `{}`. Literal and folded strings preserve YAML chomping for hook scripts.
In single- and double-quoted hooks, an ordinary line break folds to a space. Use a literal
block (`|`) for separate commands or end a double-quoted line with a backslash to join
the lines without adding a space.
Only plain `true`, `false`, nulls and signed 64-bit decimal integers become typed values.
Quoted values, dates, floating-point text and words such as `on` and `off` remain strings.
Workflow values cannot use anchors, aliases or tags. Nesting is limited to 100 levels.

## Requirements

- EiffelStudio 25.02 or newer, using the classic native compiler.
- A native C toolchain configured for EiffelStudio. Use GCC and Make on Ubuntu
  (`sudo apt install build-essential`), or Visual Studio C++ on Windows.
- The EiffelStudio `base`, `time`, `process`, `thread`, and `testing` libraries, plus the bundled
  contributed `json` and `eel` libraries. `symphony.ecf` resolves them through `$ISE_LIBRARY`.
- The [EiffelStudio YAML library](#yaml-library), with `SYMPHONY_YAML` set to the directory containing `yaml.ecf`.
- Bash for the Ubuntu build and unit-test scripts, and Python 3 for the mock integration test.
  The Windows scripts use PowerShell 5.1 or PowerShell 7+.
- `bash` for launching Codex. On Windows, Git for Windows is the usual provider; set
  `SYMPHONY_BASH` to an explicit `bash.exe` when it is not discoverable.
- An authenticated Codex CLI whose `app-server` protocol matches this client. The Windows
  quick start uses the CLI bundled with the Codex desktop app.
- For `tracker.kind: github`, GitHub CLI (`gh`) on `PATH`, supporting `api --paginate --slurp`, with
  authentication configured separately for the selected GitHub host. The Git clone hook also needs
  access to the selected repository through Git's credentials.

## Build and test

### YAML library

EiffelStudio 25.02 predates the contributed
[YAML parser and generator](https://github.com/EiffelSoftware/es-libraries/tree/a293361e6d4a725ca339a483ecfe4ba173501ed9/Src/contrib/library/text/parser/yaml).
To get the revision tested with Symphony, run these commands once from the repository root
in PowerShell or Bash. The dependency stays in the ignored `.build` directory.

```text
git clone --filter=blob:none --sparse https://github.com/EiffelSoftware/es-libraries.git .build/es-libraries
git -C .build/es-libraries sparse-checkout set Src/contrib/library/text/parser/yaml/library
git -C .build/es-libraries checkout --detach a293361e6d4a725ca339a483ecfe4ba173501ed9
```

The PowerShell build and test scripts detect this checkout automatically when
`SYMPHONY_YAML` is unset. For other entry points, set `SYMPHONY_YAML` in the shell
that starts the compiler or EiffelStudio. If you already
have the library, use its `library` directory in place of the path below.

```powershell
$env:SYMPHONY_YAML = (Resolve-Path .build/es-libraries/Src/contrib/library/text/parser/yaml/library).Path
```

```bash
export SYMPHONY_YAML="$PWD/.build/es-libraries/Src/contrib/library/text/parser/yaml/library"
```

### Ubuntu

Use Ubuntu 22.04 LTS or later. The Linux process launcher requires glibc 2.34 or newer.
Install the Linux edition of EiffelStudio for your CPU. For a 64-bit Intel or AMD host, set
the following in Bash, adjusting the first line to the directory you unpacked. Eiffel Software
lists the platform names and environment setup in its [Linux installation guide](https://www.eiffel.org/doc/eiffelstudio/Linux).

```bash
export ISE_EIFFEL="$HOME/Eiffel_25.02"
export ISE_PLATFORM=linux-x86-64
export ISE_LIBRARY="$ISE_EIFFEL"
export PATH="$ISE_EIFFEL/studio/spec/$ISE_PLATFORM/bin:$PATH"
ec -version
```

From the repository root, build Symphony, run the unit tests, and exercise the mock app-server.
The mock dispatches four issues into separate workspaces, runs two turns per issue, and checks
that each app-server and its child have exited. It and both example validations run locally
without credentials.

```bash
bash scripts/build.sh
bash scripts/test.sh
python3 scripts/integration-test.py
python3 scripts/test-comment-stalls.py
python3 scripts/test-comment-publisher.py

symphony=./.build/ubuntu/eiffel/EIFGENs/symphony/W_code/symphony
python3 scripts/test-workspace-cleanup.py "$symphony"
"$symphony" --validate examples/WORKFLOW.md
"$symphony" --validate examples/github/WORKFLOW.md
```

The comment tests use a mock GitHub CLI. They check stall detection during slow posts and tracker reads,
then hold a post open while two more workers finish. They verify delivery order, workflow
opt-out, issue closure, recovery after failures and timeouts, and cleanup before `--once` exits.

Use `bash scripts/build.sh --clean` for a fresh build. An optimized build with
`bash scripts/build.sh --finalize` produces `.build/ubuntu/eiffel/EIFGENs/symphony/F_code/symphony`.

### Windows

From the repository root in PowerShell, run these commands one at a time. Each script uses
the `RemoteSigned` execution policy for that invocation only.

```powershell
ec -version
powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File .\scripts\build.ps1
powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File .\scripts\test.ps1
powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File .\scripts\integration-test.ps1
```

`build.ps1` creates a workbench build below `.build/eiffel`. Use `-Clean` for a fresh Eiffel project
or `-Finalize` for an optimized final build:

```powershell
powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File .\scripts\build.ps1 -Clean
powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File .\scripts\build.ps1 -Finalize
```

The script prints the executable path. Typical Windows outputs are:

- Workbench: `.build/eiffel/EIFGENs/symphony/W_code/symphony.exe`
- Finalized: `.build/eiffel/EIFGENs/symphony/F_code/symphony.exe`

The equivalent compiler commands are:

```powershell
ec -batch -config symphony.ecf -target symphony `
  -project_path .build/eiffel -freeze -c_compile

ec -batch -config symphony.ecf -target test_runner `
  -project_path .build/eiffel-tests -freeze -c_compile
.build/eiffel-tests/EIFGENs/test_runner/W_code/symphony_tests.exe
```

The test command runs the serial EQA assertion harness and returns nonzero for compilation or test
failures, including native C compiler failures that some Eiffel driver versions do not propagate in
their exit code. The `tests` target can also be opened in EiffelStudio and run from the AutoTest
tool.

The harness currently runs 86 tests. GitHub coverage includes completion comments, configuration
invalidation, fresh ID refreshes, multiple pages, pull-request exclusion, failure and recovery,
malformed and duplicate records, truncated output, and secret-name retention across adapter
replacement. Queued CLI outcomes keep those tracker tests independent of GitHub credentials and
network access. Separate real-process checks verify larger output capture, overflow reset,
timeout, child exit, and reuse.

The credential-free integration test verifies two continuation turns on one mock app-server process,
current-schema cumulative token events, rate-limit telemetry, safe handling of an unclassified
payload, a structured response to an unsupported dynamic-tool request with a string request ID,
and descendant-process containment even when the mock app-server leader exits first. The fixture
also finishes a helper before the main turn, replays a stale completion, and checks that declined
command and file-change requests leave the active turn running.

If configuration loading fails with `VD00` before Eiffel source is checked, verify that every
library referenced by `symphony.ecf` exists and is readable. In particular, a damaged,
permission-restricted, or OS-encrypted `process` library configuration can look like a project XML
error. The helper scripts detect an unreadable stock `base_process.ecf` and, when available, build
an ignored configuration overlay from the readable IRON `process` package under Eiffel User Files.
Set `SYMPHONY_PROCESS_SOURCE_ROOT` to that package's source directory when it is installed in a
nonstandard location, or set `SYMPHONY_ECF` to a complete alternate project configuration. Opening
`symphony.ecf` directly in EiffelStudio still requires repairing the installation or file
permissions; no machine-specific paths are stored in the checked-in configuration.

If the Windows mock exits before the first turn, check Git Bash inside the worker. Older MSYS
runtimes can exit with `0xC0000142` during startup in an MXC AppContainer. The Windows integration
passed inside MXC with the x64 PortableGit 2.98.0-rc0 release candidate. [Git for Windows release notes](https://github.com/git-for-windows/git/releases/tag/v2.98.0-rc0.windows.1).

Set `SYMPHONY_BASH` in the worker environment to the full path of the extracted `bin/bash.exe`.
For example, with PortableGit extracted under `C:/Tools/PortableGit`, use the following workflow command.

```yaml
codex:
  command: codex.exe app-server -c windows.sandbox=mxc -c shell_environment_policy.set.SYMPHONY_BASH=C:/Tools/PortableGit/bin/bash.exe
```

When working on Symphony-Eiffel, the default publisher runs `scripts/test.ps1` and
`scripts/integration-test.ps1` on the Windows host. MXC denies the junctions and hard
links used by some tests. The worker reports those checks as delegated. Start Symphony
with the compiler, YAML library and Git Bash available.

## Quick start

See [How to start](How%20to%20start.md) for an operator guide, including GitHub setup and the handoff
from an agent run to manual review.

### Run Symphony on itself (Windows)

From the repository root, the default [WORKFLOW.md](WORKFLOW.md) selects open GitHub issues in
`andersoxie/Symphony-Eiffel` with the `symphony` label. It runs one agent at a time for one turn.
Review the workflow and [PowerShell publisher](scripts/Publish-SymphonyIssue.ps1) before running.
Use a trusted checkout and queue. The hooks run on the host with your credentials and rely on
the issue checkout's Git metadata. The host compiles and executes candidate code outside
MXC under your Windows account. Only enable this workflow for code you trust to run there.

Only the selected repository `github.com/andersoxie/Symphony-Eiffel` gets these host
checks. For other repositories, the worker runs the project's Windows checks and the
publisher uses the worker's verification report. The host does not build other projects.

Before committing, `scripts/Test-SymphonyPublication.ps1` restores `src` and `symphony.ecf`
from the proposed tree into a temporary working directory. It takes the build scripts,
unit tests and integration fixtures from the newest commit on the trusted host's
first-parent history that the proposal's parent also contains. This keeps older issue
branches compatible after a host upgrade. The two checkouts use separate temporary
indexes. Proposed changes to scripts, tests and fixtures need separate verification.

Run the host from a Git checkout of `main` with its history available. If the checkouts
share no visible baseline, verification stops. Restore the missing history before
retrying. After a pre-commit failure the next worker reviews the uncommitted diff and
submits a fresh request. Recovery uses the parent and tree recorded in the existing
journal and keeps the journal if testing fails.
The hook timeout is 20 minutes. The next Prepare for the same checkout removes any
temporary build left by a terminated hook.

Build the current source, then validate locally. The Python 3 tests exercise the hooks
and completion comments with local Git, simulated Codex turns and a mock GitHub CLI.
They check file selection, retries and changes in publication eligibility. They also verify
that a server request can reuse the ID of a pending `turn/start` request and that a request
named `turn/completed` cannot trigger a comment or publish a branch.

```powershell
powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File .\scripts\build.ps1
$symphony = ".\.build\eiffel\EIFGENs\symphony\W_code\symphony.exe"
& $symphony --validate
python scripts/test-publisher.py
python scripts/test-default-workflow.py
```

For live execution, configure Git author and push credentials and sign in to Codex. Authenticate
the host's `gh` account with permission to read issues, write comments (**Issues: write**)
and create pull requests. Make sure Git Bash can find
`codex.exe` on `PATH`. For the desktop CLI, use the [PowerShell setup in the local demo](#local-json-demo).
The workflow passes the selected Git Bash path to the MXC worker. For a separate PortableGit
installation, set `$env:SYMPHONY_BASH` to its full `bin\bash.exe` path before starting Symphony.

```powershell
gh auth status --hostname github.com
gh issue list --repo andersoxie/Symphony-Eiffel --state open --label symphony

# Live dispatch can post an issue comment, push a branch and open a draft PR.
& $symphony --once
```

To use the same publishing workflow for another GitHub.com repository, run
`& $symphony --once --repo octo/project .\WORKFLOW.md` from this directory.
The tracker, clone hook, origin checks and pull request all use the selected repository.
The publisher reads the default branch from `refs/remotes/origin/HEAD` in the clone.
If an older hook cloned the wrong project, use a fresh `workspace.root` or preserve
the old issue directory elsewhere before retrying. Changing its origin could publish
unrelated history.

Suppose issue #37 is selected. The host clones Symphony into the issue workspace's `repository`
directory and selects `codex/issue-37`. Codex runs the applicable Windows checks and can request
publication by listing the verified files and test results in `.symphony-publish.json`. After
a successful turn, the host checks that the workflow still matches the dispatch snapshot.
An edit or a read failure prevents the handoff. The publisher verifies every changed path
against the request before committing. Immediately before each push and draft PR creation,
it checks that the issue is still open, has `symphony` and every required label, and that
the workflow still matches. These checks also apply when retrying a pending publication.

After the hook, Symphony posts the final answer on #37 if the issue is still eligible.
This can happen even when Codex requested no changes or PR creation failed. Set
`tracker.provider.comment_on_completion` to `false` to disable comments. The publishing
hooks run independently of that setting.

Check for `workspace_hook_failed` even if you see `worker_completed`. The two events report
different outcomes. To find the last published PR for this example, run

```powershell
$issue = 37
$workspace = "$env:TEMP\symphony_workspaces\github.com_andersoxie_symphony-eiffel_$issue-*"
Get-Content -Path "$workspace\repository\.git\symphony-pr-url"
```

Each publication hook holds an exclusive handle on `repository\.git\symphony-publication.lock`
while it runs. If another hook is active in that checkout, wait for it to finish before
retrying. The empty file remains in place. Windows releases the handle on process exit.

If a push or PR creation fails, inspect `repository\.git\symphony-pending.json` and the
checkout before retrying. Keep the adjacent `symphony-pending.guard` file with the journal.
It lets a later run detect changes to the repository, base branch, selected paths, issue branch,
parent, tree, title or body. Journals from before default branch support require `main`.
If they disagree, restore the original handoff before retrying. For older journals without
a guard, the hook creates one after validating the pending commit.

The next eligible run retries the pending commit before starting Codex.
The hook records the commit ID in the guard, then in the journal before contacting GitHub.
If interrupted between writes, it can finish recording only that same commit. A journal
marked as guarded needs its matching guard to resume. If the branch tip changes, recovery
stops for inspection even when the replacement commit has the same tree. A journal left by
an interrupted commit or an older hook must match the branch, single parent, tree and listed
paths before the hook records the ID. After pushing, the hook refreshes the PR list and
checks the remote branch tip before opening or recording a PR. These are separate requests.
A later change on GitHub can still race a write already in progress.

Remove the `symphony` label during review and preserve any local results before closing the
issue. Running `& $symphony` without `--once` keeps polling and can dispatch the same issue again.

### Local JSON demo

The example uses a local JSON tracker and creates a small Git repository for each new issue
workspace. Inspect both files before running because workflow hooks are executable host commands.

On Ubuntu, use the executable produced by the Bash build. The same commands accept
`examples/github/WORKFLOW.md` once the repository and GitHub CLI credentials are configured.

```bash
symphony=./.build/ubuntu/eiffel/EIFGENs/symphony/W_code/symphony
"$symphony" --validate examples/WORKFLOW.md
"$symphony" --once examples/WORKFLOW.md
# For continuous polling, omit --once.
```

On Windows, validate the example from the repository root in PowerShell.

```powershell
$symphony = ".\.build\eiffel\EIFGENs\symphony\W_code\symphony.exe"
& $symphony --validate .\examples\WORKFLOW.md
```

In the same PowerShell window, select the CLI bundled with the Codex desktop app before
starting the live demo. Putting its directory first on `PATH` gives it priority over an older
npm installation. Repeat the selection when you open a new window.

```powershell
$codexApp = Get-AppxPackage -Name OpenAI.Codex
$codexDir = Join-Path $codexApp.InstallLocation 'app\resources'
$env:Path = "$codexDir;$env:Path"
codex.exe --version

& $symphony --once .\examples\WORKFLOW.md
Get-Content -LiteralPath (Join-Path $env:TEMP 'symphony_workspaces\DEMO-1\GREETING.md')
```

For `DEMO-1`, look for `turn_completed` followed by `worker_completed` and check the greeting.
The example allows one turn, so “Maximum turns reached while the issue remains active” is
expected while the issue is still in `Todo`. To poll continuously, omit `--once`.

An eligible issue in `examples/issues.json` causes `--once` to launch a real Codex session. Set its
`dispatchable` field to `false` if you only want to exercise tracker polling.

### GitHub Issues for another repository

For manual review without automatic pushes or pull requests, start with
[`examples/github/WORKFLOW.md`](examples/github/WORKFLOW.md). Select open issues with the
`symphony` label. **The example posts the Codex final answer as an issue comment.**
Grant the host **Issues: write** for comments, or set `comment_on_completion: false` for polling
with **Issues: read**. See GitHub's
[repository issues API](https://docs.github.com/en/rest/issues/issues#list-repository-issues).

Use the same PowerShell window and desktop CLI selection as for the local demo. Replace
`octo/project` below with your repository. Alternatively, set `tracker.provider.repository`
in the workflow and omit `--repo $repo` from both commands.

```powershell
# Configure or check the GitHub CLI login for this host before polling.
gh --version
gh auth login --hostname github.com
gh auth status --hostname github.com

# Validation is local and does not check credentials.
$repo = 'octo/project'
& $symphony --validate --repo $repo .\examples\github\WORKFLOW.md

# Poll GitHub and launch Codex for eligible open issues.
& $symphony --once --repo $repo .\examples\github\WORKFLOW.md
```

The GitHub example clones the selected repository into a `repository` subdirectory of each new
issue workspace. Later attempts reuse that checkout, even if you change the capitalization of
the owner or repository name. Review the hook and prompt before running. `--once` can create
workspaces and start real Codex sessions.

The verified checks include the build, unit-test harness, local example validation, and mock
app-server integration. The live Windows demo also produced `GREETING.md` using the desktop CLI
and local JSON tracker. Verify GitHub authentication, repository access, and CLI compatibility
with a disposable issue before running a production queue.

### CLI modes

```text
symphony [--validate | --once] [--repo OWNER/REPO] [--log-level LEVEL] [path-to-WORKFLOW.md]
```

- `--repo OWNER/REPO` overrides `tracker.provider.repository` for this process, including
  workflow reloads. It requires a GitHub tracker. For example, run
  `symphony --validate --repo octo/project examples/github/WORKFLOW.md`.
  Both bundled GitHub workflows clone the selected repository. Custom clone hooks should
  use `SYMPHONY_REPOSITORY` from the hook environment. Literal URLs stay unchanged.
  The default Windows publisher targets github.com and the cloned default branch.
- `--log-level LEVEL` sets the minimum severity for console logs. Choose `debug` (default),
  `info`, `warning`, or `error`. For example, `symphony --once --log-level warning` shows
  warnings and errors. File logs, validation results, and CLI diagnostics are unaffected.
- With no path, Symphony selects `./WORKFLOW.md` in the process working directory.
- `--validate` loads the workflow, checks the typed configuration and selected tracker profile, and
  exits. It deliberately does not create/remove workspaces, run hooks, poll for dispatch, or launch
  Codex. For GitHub, it does not invoke `gh`, make network requests, or verify authentication.
- `--once` performs one scheduler reconciliation and dispatch pass instead of starting the recurring
  polling loop. Work accepted during that pass reaches orderly completion before shutdown.
- With neither flag, Symphony starts the long-running polling service.
- A clean validation or normal shutdown exits `0`; startup, validation, test, or abnormal host
  failures exit nonzero.

## `github` tracker

Use `tracker.kind: github` to poll issues from one GitHub repository. GitHub tasks are represented
as issues in this profile; GitHub Projects board statuses and task-list checkbox synchronization
are not supported.

```yaml
tracker:
  kind: github
  provider:
    repository: YOUR-OWNER/YOUR-REPO
    hostname: github.com
    request_timeout_ms: 30000
    comment_on_completion: true
  required_labels: [symphony]
  active_states: [open]
  terminal_states: [closed]
```

| Provider key | Required | Default | Behavior |
| --- | --- | --- | --- |
| `repository` | unless supplied by `--repo` | none | Repository in `owner/repo` form, normalized to lowercase for issue and workspace identity |
| `hostname` | no | `github.com` | GitHub host as a DNS name; no scheme, port, or path; normalized to lowercase |
| `request_timeout_ms` | no | `30000` | Integer from `1` through `2147483647`, covering the complete `gh` request |
| `comment_on_completion` | no | `false` | Post the final Codex answer on the issue after a successful attempt |

Configure states using GitHub's `open` and `closed` names. The example dispatches open issues and
treats closed issues as terminal. Terminal workspaces can be deleted during startup cleanup or
when a running worker or scheduled retry observes closure. If the workflow changes before a retry,
terminal cleanup uses the previous dispatch's workspace root and removal hook. A new worker uses
the reloaded configuration. A running worker reserves its workspace until reaped, including
when the reloaded root is a symlink or junction to the same directory. If another
issue takes over an idle workspace, the original retry loses permission to delete it.
Closing an already unclaimed issue
may leave its workspace until the next service startup. Use `required_labels` to select work for
Symphony; the core applies the usual case-insensitive label matching after each read.

For a review handoff with the supplied example, keep the issue open and remove its `symphony` label.
The next successful refresh stops an active worker if it is no longer routable, and later polls
will not dispatch it. Inspect the diff and checks, then preserve the results outside the disposable
workspace before closing the issue. A commit stored only in that workspace can be deleted during
terminal cleanup. Reapply the label to request more work on an open issue.

`max_turns` limits one worker attempt. In continuous mode, an issue that remains open and has all
required labels can run again after a successful attempt; completion does not automatically remove
the label or close the issue. The local JSON example instead uses `dispatchable: false` or a
non-active state such as `Review` for the handoff, followed by `Done` after results are preserved.

The adapter invokes `gh api --paginate --slurp` for the configured host and repository, using
`state=all` and `per_page=100`. The CLI follows every page; see the
[`gh api` manual](https://cli.github.com/manual/gh_api). Each nonempty state or ID fetch reads the
whole repository again and validates the complete result before returning issues. No cached issue
list is required for ID refresh, including after a fresh adapter is created. There is no API-side
label filter, so refreshes can observe closed issues and labels that were removed. Pull requests
returned by the repository issues endpoint are ignored. Empty fetch inputs do not invoke `gh`.

Capture is bounded to 16 MiB per output stream. An oversized response fails with `tracker_response`
instead of publishing a truncated snapshot. Request timeout cleanup can take up to five additional
seconds while the CLI process exits.

GitHub issue fields map to the normalized model as follows:

| Normalized field | GitHub value |
| --- | --- |
| `id` | `github:<hostname>:<database-id>` using the positive numeric issue `id` |
| `identifier` | `<hostname>/<lowercase-owner/repo>#<number>` |
| `title`, `state` | Issue title and `open`/`closed` state |
| `description`, `url` | Optional `body` and `html_url` |
| `labels` | Label names, trimmed, lowercased, and deduplicated |
| `assignee_id` | Optional primary assignee's positive numeric `id`, as a string |
| `created_at`, `updated_at` | Optional RFC 3339 timestamps; invalid timestamps become null |
| `native_ref` | Only `hostname`, `repository`, and numeric issue `number` |

Priority, branch hints, and blockers have no GitHub mapping in this profile. Unknown provider
payload fields are discarded rather than placed in `native_ref` or prompt context.

Authentication is owned by `gh`: use an existing CLI login or its supported token environment
variables, `GH_TOKEN`/`GITHUB_TOKEN` for GitHub.com and
`GH_ENTERPRISE_TOKEN`/`GITHUB_ENTERPRISE_TOKEN` for enterprise hosts. The adapter declares all four
names through `secret_environment_names`, so the existing process boundary removes them from the
Codex child environment. The shared tracker gateway retains the union of declared names across
workflow reloads, protecting workers that launch after an adapter replacement. This does not
isolate the CLI credential store: host credentials already available through `gh` configuration
remain subject to the host's existing access controls. Do not
put tokens in `WORKFLOW.md`, issue fields, or command strings. Validation only checks local
configuration; authentication and repository access are checked when polling begins.

For an enterprise host, set `provider.hostname`, authenticate `gh` for that same hostname, and
update the clone URL in `after_create`. Changing `hostname` does not rewrite the hook. Polling with
`gh` and cloning with Git are separate operations; configure repository access for both.

| Error category | Meaning |
| --- | --- |
| `unsupported_tracker_kind` | Adapter was asked to validate a kind other than `github` |
| `invalid_tracker_config` | Repository, hostname, timeout, or GitHub state configuration is invalid |
| `tracker_request` | `gh` launch failure, timeout, nonzero exit, authentication failure, or rate limit |
| `tracker_response` | Malformed JSON, invalid issue data, duplicate identities, or workspace-key collision |

Request failures expose sanitized categories and messages; captured `gh` stdout and stderr are not
copied into errors or logs. Malformed responses fail the whole operation without a partial result.

### Completion comments

The root Windows workflow and the GitHub example enable `tracker.provider.comment_on_completion`.
Once the `after_run` hook finishes and the worker exits successfully, the host checks the
workflow file against the active configuration. Unreadable files and edits awaiting reload
suppress the comment. The host queues eligible answers in the order workers finalize their results,
even when several finish during one tracker read or their threads exit out of order. One background
thread publishes them with its own GitHub client so a slow comment does not interrupt stall
checks or block other workers' tracker reads. `worker_completed` records the worker outcome.
Use `github_comment_posted` to confirm delivery.

The publisher rechecks the workflow when it takes an answer from the queue, then fetches the
individual issue by number. Its ID and number must still match, and it
must meet the routing rules from both dispatch and completion. Immediately before running
`gh issue comment`, the host compares the workflow file with the same active signature again.
If the file changed or cannot be read, the host logs `completion_skipped` and skips the write.
The host removes the temporary UTF-8 answer file whether the comment is posted, skipped or fails.
An accepted workflow change or failed reload cancels waiting comments. A request that has
already been sent can still complete.

The scheduler defers another attempt for the same issue until its comment finishes. It also
defers new dispatches when active workers plus outstanding comments reach twice
`agent.max_concurrent_agents`. Existing workers continue through reconciliation.
On a graceful stop the scheduler accepts results finalized before the stop request.
A worker that finishes later cannot publish an answer, even if a blocked tracker read
delays cancellation. Hooks already launched may finish. Both `--once` and
graceful service shutdown wait for accepted comments and file cleanup. Each
GitHub read and write uses the configured `request_timeout_ms`. If a completion request
times out, the publisher retains the issue reservation and any comment file until the
CLI exits. An unresponsive process can delay later comments and graceful shutdown.
The host logs `completion_cleanup_pending` if the initial termination attempt is insufficient.

For older models that omit the message phase, Symphony uses the last synchronous agent message.
Only enable this for issues whose readers may see the answer. The agent receives no extra tools
or permissions. The tracker leaves labels and issue state alone. The
[repository default](WORKFLOW.md) uses separate host hooks for pushes and draft PRs.

Each eligible attempt can produce one comment, even when Codex reports a blocker or failed checks.
Failed or cancelled runs, missing or blank answers, and issues that disappear, close or lose a
required label at refresh are skipped. A failed final read logs `github_comment_refresh_failed`
and skips the comment. The host logs `github_comment_posted` or
`github_comment_failed` without the answer or CLI output. A failed comment does not trigger a
retry. A separate `github_comment_cleanup_failed` event means the temporary file may remain.
Remove the `symphony` label for review to avoid repeated runs and comments.

## `json_file` tracker

Use `tracker.kind: json_file`. This is a local, read-only adapter with one recognized provider key:

| Provider key | Required | Default | Behavior |
| --- | --- | --- | --- |
| `path` | yes | none | Nonblank local JSON-file path; relative paths resolve from the directory containing `WORKFLOW.md` |

`path` supports `~`, a leading `$VAR`, and a suffix after the variable such as
`$TRACKER_DATA/issues.json`. A missing or empty referenced variable is invalid configuration.
Additional provider keys are ignored. This profile has no credential fields, secret environment
names, or adapter-owned environment fallbacks. It makes no network requests: the complete file is
the configured scope, with no narrower scope selector, pagination, or provider request limits.

The file is re-read on every nonempty state or ID refresh, so an external process may replace it
atomically while Symphony is running. An empty state or ID request returns an empty result without
reading the file.

The root may be an array or an object containing an `issues` array. Every issue record must contain:

```json
{
  "id": "stable-opaque-id",
  "identifier": "TEAM-123",
  "title": "Human-readable title",
  "state": "Todo",
  "dispatchable": true
}
```

`id` maps directly to Symphony's opaque dispatch ID and is compared exactly. `identifier` maps
directly to the human/workspace identifier. `dispatchable` is the adapter-owned safety gate and
remains required even when it is `false`.

Optional fields are `native_ref`, `description`, `priority`, `branch_name`, `url`, `assignee_id`,
`labels`, `blocked_by`, `created_at`, and `updated_at`. Normalization is deterministic:

- Optional scalar values with unusable types become null. Timestamps are parsed as RFC 3339 or
  become null.
- Labels are trimmed and lowercased; blanks and duplicates are removed, and a missing or unusable
  labels value becomes an empty list. State spelling is retained, while scheduler state comparisons
  trim and lowercase.
- Priorities `1` through `4` sort first; other integers and null share the default bucket.
- A missing or unusable blocker list becomes empty, and non-object blocker entries are dropped.
  `native_ref` must be an object; it is otherwise null.
- A valid `native_ref` object is preserved verbatim unless any nested object or array contains a
  conventionally secret-looking key such as `authorization`, `password`, `api_key`, `token`,
  `private_key`, or the corresponding common suffixes. In that case the whole `native_ref`
  normalizes to null so it cannot enter prompt context.

Each nonempty operation validates the complete file before returning results. A malformed root or
record, duplicate `id`, duplicate identifier, identifiers that differ only by case on Windows or
macOS, or identifiers that resolve to the same workspace key (case-insensitively on those hosts)
fails the whole operation with `tracker_response`; no partial list is returned. ID refresh input is
treated as a set and each dispatch ID appears at most once.

Public error categories are:

| Category | Meaning |
| --- | --- |
| `unsupported_tracker_kind` | Adapter was asked to validate a kind other than `json_file` |
| `invalid_tracker_config` | `provider.path` is missing/blank or its leading `~`/environment variable cannot be resolved |
| `tracker_request` | File is missing, not a readable regular file, or an unexpected file-read failure occurs |
| `tracker_response` | JSON/root/issue normalization or identity-integrity validation fails |

This adapter is read-only. State transitions, comments, and pull-request links must be performed by
an external process, then reflected in the JSON file. It exposes no provider-native agent tools.

## `memory` tracker profile

`tracker.kind: memory` selects the deterministic in-process test adapter. It recognizes no
`tracker.provider` keys, has no defaults, credentials, secret environment names, environment
fallbacks, network scope, pagination, request limits, or provider-native tools. A workflow-created
instance starts empty; tests and embedded Eiffel harnesses populate it programmatically, and its
contents do not survive process exit.

The supplied `SYM_ISSUE` fields map directly to the normalized model. IDs use exact matching; states
use trimmed, case-insensitive matching. Programmatic callers are responsible for supplying valid,
non-secret normalized optional data because this profile does not run objects through the JSON-file
codec. Before any nonempty fetch, it rejects duplicate IDs, duplicate identifiers, identifiers that
differ only by case on Windows or macOS, and workspace-key collisions atomically with
`tracker_response`. `put` replaces an existing issue with the same ID. The only other public
validation error is
`unsupported_tracker_kind`; empty fetch inputs return an empty result without inspecting stored
issues.

## `WORKFLOW.md`

The file is Markdown with optional YAML front matter delimited by exact `---` lines. The Markdown
body is the prompt template. Unknown top-level YAML keys are ignored for forward compatibility.

### Configuration fields and defaults

| Field | Default | Notes |
| --- | --- | --- |
| `tracker.kind` | none | Required; `github`, `json_file`, or `memory` |
| `tracker.provider` | `{}` | `github` requires `repository` or `--repo`. `json_file` requires nonblank `path` with relative, `~`, and leading `$VAR` forms |
| `tracker.required_labels` | `[]` | Every label must match, ignoring case/outer whitespace |
| `tracker.active_states` | none | Required, provider-native state names |
| `tracker.terminal_states` | none | Required, provider-native state names |
| `polling.interval_ms` | `30000` | Must be positive |
| `workspace.root` | `<system-temp>/symphony_workspaces` | Must be nonblank; `~`, leading `$VAR`, and relative paths are supported, relative to the workflow directory |
| `hooks.after_create` | absent | Runs once, only for a newly created workspace; failure aborts creation |
| `hooks.before_run` | absent | Runs before each attempt; failure aborts the attempt |
| `hooks.after_run` | absent | Runs after each attempt; failure emits a structured event and is ignored |
| `hooks.before_remove` | absent | Runs before terminal cleanup; failure emits a structured event and cleanup continues |
| `hooks.timeout_ms` | `60000` | Positive timeout shared by all hooks. After a timeout, the worker retains the workspace until the hook exits. A failed termination can delay retries and shutdown. |
| `agent.max_concurrent_agents` | `10` | Positive global cap |
| `agent.max_turns` | `20` | Positive per-worker session cap |
| `agent.max_retry_backoff_ms` | `300000` | Positive exponential-backoff cap |
| `agent.max_concurrent_agents_by_state` | `{}` | Positive per-state caps; invalid entries are ignored |
| `codex.command` | `codex app-server` | Nonblank command launched through `bash -lc` in the issue workspace |
| `codex.approval_policy` | `on-request` | Passed through to the targeted Codex schema |
| `codex.thread_sandbox` | `workspace-write` | Passed through to `thread/start` |
| `codex.turn_sandbox_policy` | `{type: workspaceWrite, networkAccess: false}` | Workspace root is narrowed to the issue workspace when no writable roots are supplied |
| `codex.turn_timeout_ms` | `3600000` | Positive turn/message timeout |
| `codex.read_timeout_ms` | `5000` | Positive handshake/read timeout |
| `codex.stall_timeout_ms` | `300000` | Each worker starts a fresh inactivity window for each handshake or turn request. Matching replies, requests and notifications count as activity. Unclassified messages do not reset the timer. Tracker waits and hooks are excluded. Non-positive values disable stall detection. |

Hook scripts run in the issue workspace. Ubuntu uses `sh -lc` and Windows uses noninteractive
Windows PowerShell. `SYMPHONY_WORKFLOW_DIR` points to the directory containing the selected
workflow, so hooks can load scripts from the host checkout. The host supplies the absolute
file path in `SYMPHONY_WORKFLOW_PATH`, its dispatch-time digest in `SYMPHONY_WORKFLOW_SHA256`,
and the required labels as a JSON array in `SYMPHONY_REQUIRED_LABELS`.
For GitHub, hooks receive the effective `OWNER/REPO` in `SYMPHONY_REPOSITORY`.
`SYMPHONY_RUN_SUCCEEDED` is `1` only when `after_run` starts after a successful, uncancelled
attempt, the workflow is unchanged, and the refreshed issue is still active and dispatchable
with the required labels. All other hooks receive `0`.
A cancellation or graceful stop prevents a waiting `after_create` or `before_run` hook from launching.
An unfinished new workspace is discarded. An existing pending publication stays available
for a future attempt, and cleanup of an initialized workspace still runs with status `0`.
The value describes the attempt at hook launch. It does not certify the agent's tests.

Each attempt delivers app-server events in order on a separate thread. A slow log
destination cannot block protocol reads. If 1,024 events are waiting and another
arrives, the worker stops the child and reports a retryable `codex_event_backlog`
failure. The worker drains events before running hooks or releasing the workspace,
so a blocked destination can still delay shutdown.

### Prompt syntax

The strict Liquid-style renderer exposes `issue` and `attempt`. Unknown variables and filters fail
the affected run rather than silently rendering empty text. Supported constructs include:

- `{{ issue.identifier }}` and array indexes such as `issue.labels[0]`
- `{% if expression %}...{% else %}...{% endif %}`
- `{% for label in issue.labels %}...{% endfor %}`
- `default`, `strip`, `downcase`, `upcase`, and `json` filters

`issue` has the same normalized field shape for every tracker. The GitHub and JSON tracker sections
describe how their provider data maps to those fields; unmapped optional fields are null or empty.
`attempt` is null on the first run and a positive integer on retries or continuations.

## Codex app-server compatibility

Symphony uses the default stdio transport: one JSON object per line. It performs `initialize`, sends
`initialized`, starts a thread, starts turns, consumes streaming notifications, and waits for a
terminal turn event. See the official
[Codex app-server documentation](https://developers.openai.com/codex/app-server/).

The checked-in defaults and fixtures were validated against the generated v2 schema from
`codex-cli 0.130.0-alpha.5`. That schema spells the thread-level enum values `on-request` and
`workspace-write`, while the turn sandbox policy uses `workspaceWrite`. These values are sent
unchanged; regenerate the schema and update the workflow if a different Codex version uses other
spellings.

The app-server protocol evolves with the Codex CLI; this project does not claim compatibility with
every Codex release. For a deployment:

1. Pin the Codex CLI version you validated and record `codex --version` with release artifacts.
2. Generate that version's schema. On Windows, use the PowerShell window where you selected
   the desktop CLI. On other platforms, invoke `codex` by its installed name.

   ```powershell
   codex.exe app-server generate-json-schema --out .codex-schema
   ```

3. Check `v2/ThreadStartParams.json` and `v2/TurnStartParams.json`, especially approval and sandbox
   values, against the selected `WORKFLOW.md`.
4. Rebuild and run unit tests, `--validate`, and a disposable `--once` integration issue before
   upgrading production.

Generated schemas are version-specific; do not copy values from a different Codex release. The
client currently opts into the experimental API capability but intentionally rejects interactive
input and unsupported dynamic/provider tool calls so a headless run cannot hang waiting for an
operator or an unimplemented tool.

## Safety posture

- Each issue identifier is sanitized into a collision-resistant workspace key. Tracker reads reject
  duplicate IDs, duplicate identifiers, identifiers that differ only by case on Windows or macOS,
  and workspace-key collisions (also compared case-insensitively on those hosts). Windows-ambiguous
  keys such as trailing-dot and reserved device names receive a stable hash suffix.
  If a device name still precedes the first dot after hashing, Windows also prefixes the key
  with an underscore. For example, the workspace for `CON.txt` uses `_CON.txt-<hash>`.
  Existing usable keys and Unix names are unchanged.
  Creation, reuse, hook execution, Codex launch, cleanup, and recursive deletion require the issue
  path to be a real, non-link directory directly below the configured root. Symbolic-link and
  reparse-link workspaces are rejected. Paths are rechecked after `after_create` and
  `before_run`, and after `before_remove` immediately before deletion.
- Newly created workspaces are marked incomplete until `after_create` succeeds. A later attempt
  resets a directory that still has the marker rather than silently reusing partial initialization.
- Terminal cleanup removes read-only Git objects. If a file is locked, startup logs
  `workspace_cleanup_failed` for that issue and continues. The next startup attempts cleanup
  again if the issue is still terminal. Cleanup leaves link targets and their permissions alone.
- Never configure `workspace.root` as a repository root, home directory, drive root, or shared data
  directory. Terminal-issue reconciliation may delete an issue workspace recursively.
- `WORKFLOW.md` is trusted executable configuration. Hooks run on the host, outside the Codex
  sandbox, and can perform any action available to the Symphony process account. Review workflow
  changes like code changes. Hook stdout and stderr capture is bounded to 65536 bytes per stream and
  is never copied into propagated errors or log messages. Hook lifecycle events contain only the
  hook name, status, and a stable error category; best-effort `after_run` and `before_remove`
  failures are observable without exposing their output.
- Codex approval and sandbox objects are passed through to app-server. The default turn policy is
  workspace-write with network disabled and is narrowed to the current issue workspace. Verify the
  generated Codex schema before changing it.
- Under the default `on-request` posture, an unexpected approval request is canceled and fails the
  headless run. A `never` policy is suitable only when the configured sandbox and environment make
  unattended execution acceptable. When a workflow explicitly sets both
  `approval_policy.granular.sandbox_approval` and `approval_policy.granular.rules` to `false`,
  Symphony declines command and file-change approval requests received during a turn. Codex
  can continue the turn with the permissions it already has.
- Tracker adapters may declare secret environment-variable names. Those names are removed from the
  Codex child environment and logs redact conventionally secret keys. The GitHub adapter declares
  `GH_TOKEN`, `GITHUB_TOKEN`, `GH_ENTERPRISE_TOKEN`, and `GITHUB_ENTERPRISE_TOKEN`; the other included
  adapters declare none. Existing `gh` credential-store access is unaffected. The JSON-file codec
  normalizes a `native_ref` containing a nested secret-looking key to null. Do not put credentials
  in prompts, other issue fields, command strings, or unrecognized environment variables.
- App-server lines are bounded, malformed protocol objects fail the session, and interactive input
  requests are rejected.
- App-server subprocesses are tracked through the launched root process and, when attachment
  succeeds, a POSIX process group or Windows kill-on-close Job Object. Startup fails before the
  protocol handshake if group attachment cannot be established. Cleanup and graceful shutdown
  retain the issue claim until the attached group is confirmed empty, preventing a retry or
  workspace deletion from racing a child that remains in that group.
- Process-group ownership is lifecycle containment, not a security sandbox. A deliberately
  detached POSIX session, or a Windows child created in the short launch-to-job-attachment window,
  is outside that guarantee. Use the Codex sandbox and approval policy to prevent untrusted
  breakaway or daemon behavior.

Structured logs are JSONL on stdout and include `timestamp`, `level`, `event`, `message`,
`issue_id`, `issue_identifier`, `session_id`, and sanitized `fields`. Redirect stdout to a collector
or append-only file appropriate for the host. Log sink failure does not change scheduling state.

Rescue handlers report failures through the configured logger. The event names the failed
operation and records the original exception description, falling back to its tag when empty.
Handlers that may receive command text, tracker responses, or app-server payloads record the
exception class.

## Deliberately unimplemented extensions

The following are optional or provider-specific Symphony SPEC surfaces and are not included here:

- Human-oriented dashboard or terminal status UI beyond structured logs
- HTTP status/control server, `server.port`, and CLI `--port`
- SSH/remote worker pools and per-host scheduling
- Provider-native app-server tools or agent-controlled tracker writes
- Additional network tracker adapters such as Linear or Jira
- GitHub Projects board statuses and task-list checkbox synchronization
- WebSocket or Unix-socket app-server transports
- Durable retry/session state across Symphony process restarts

Add these as adapters or extensions without moving provider-specific behavior into the core
orchestrator. In particular, keep tracker credentials host-side and out of the Codex child
environment.
