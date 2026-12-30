# How to start with Symphony-Eiffel

Use Symphony as a **task queue for Codex**:

`GitHub Issues or issues.json → Symphony → separate workspace per issue → Codex edits and tests files`

From the repository root, [WORKFLOW.md](WORKFLOW.md) runs Symphony on its own GitHub issues.
The host posts the final Codex answer on an eligible issue. Windows hooks can also push
commits and open draft PRs. The host's `gh` account needs permission to write issue comments.
See the [Windows execution example](README.md#run-symphony-on-itself-windows) for setup.
For a first run without publication, pass the [local JSON demo](examples/WORKFLOW.md) explicitly.
The [generic GitHub workflow](examples/github/WORKFLOW.md) posts the final answer as an issue comment.

## Quick start

### 1. Build and run the local demo

Set up the [EiffelStudio YAML library](README.md#yaml-library) before building on either platform.

On Ubuntu, install the native EiffelStudio toolchain as described in the
[Ubuntu build instructions](README.md#ubuntu). Run these commands in Bash from the repository root.

```bash
bash scripts/build.sh
bash scripts/test.sh
python3 scripts/integration-test.py

symphony=./.build/ubuntu/eiffel/EIFGENs/symphony/W_code/symphony
"$symphony" --validate examples/WORKFLOW.md
# Starts a real Codex session for an eligible issue. Requires Git and an authenticated Codex CLI.
"$symphony" --once examples/WORKFLOW.md
```

On Windows, run these commands from the repository root in PowerShell, one at a time.
Each script runs with the `RemoteSigned` execution policy for that invocation only.

```powershell
ec -version
powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File .\scripts\build.ps1
powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File .\scripts\test.ps1
powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File .\scripts\integration-test.ps1

$symphony = ".\.build\eiffel\EIFGENs\symphony\W_code\symphony.exe"

# Validate configuration without polling, hooks, workspaces, or Codex.
& $symphony --validate .\examples\WORKFLOW.md
```

Before the live demo, select the CLI bundled with the Codex desktop app. Run the following in
the same PowerShell window. Putting the app's directory first on `PATH` makes Symphony use that
CLI even when an older npm installation is present. Repeat this step in each new window.

```powershell
$codexApp = Get-AppxPackage -Name OpenAI.Codex
$codexDir = Join-Path $codexApp.InstallLocation 'app\resources'
$env:Path = "$codexDir;$env:Path"
codex.exe --version

# Run one scheduling cycle and wait for its work to finish.
& $symphony --once .\examples\WORKFLOW.md

# Read the greeting that DEMO-1 asked Codex to create.
Get-Content -LiteralPath (Join-Path $env:TEMP 'symphony_workspaces\DEMO-1\GREETING.md')
```

A successful live run logs `session_started`, `turn_completed`, and `worker_completed`.
The message `Maximum turns reached while the issue remains active` is expected here. The demo
allows one turn per run, and the sample issue stays in `Todo` until you update the JSON tracker.

The demo asks Codex to create `GREETING.md` in the issue workspace. By default, look under
`/tmp/symphony_workspaces/DEMO-1/` on Ubuntu or `%TEMP%\symphony_workspaces\DEMO-1\` on Windows. Inspect the
file, diff, tests, and JSONL logs before accepting the result. The integration test uses a mock
Codex app-server; it does not validate live GitHub access or Codex authentication.

The repository's protocol defaults and fixtures were validated against `codex-cli 0.130.0-alpha.5`.
Check your installed version and follow the
[compatibility guidance](README.md#codex-app-server-compatibility) before changing versions.
Configuration validation does not check Codex authentication or protocol compatibility.

### 2. Select GitHub Issues or a local JSON queue

For GitHub, copy [examples/github/WORKFLOW.md](examples/github/WORKFLOW.md) to
`pilot/WORKFLOW.md`. Pass `--repo OWNER/REPO` on each run or set `tracker.provider.repository`
in your copy. The clone hook reads the selection from `SYMPHONY_REPOSITORY`.
Install GitHub CLI (`gh`) on `PATH` and authenticate it separately.

```powershell
gh --version
gh auth login --hostname github.com
gh auth status --hostname github.com
```

The tracker settings are:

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

Give the host permission to write issue comments, or set `comment_on_completion: false` for
read-only access. Each successful attempt can add a new comment visible to issue readers.

Create or select an open issue with the `symphony` label, a clear description, and acceptance
criteria. Review the workflow's hooks and prompt, then replace `octo/project` below with your
repository. Validation is local. The first poll checks authentication and repository access.

```powershell
$repo = 'octo/project'
& $symphony --validate --repo $repo .\pilot\WORKFLOW.md
& $symphony --once --repo $repo .\pilot\WORKFLOW.md
```

If you set the repository in the file, omit `--repo $repo` from both commands.
GitHub tasks in this profile are issues; Projects board statuses and task-list checkbox
synchronization are not supported.

For a local queue, copy [examples/WORKFLOW.md](examples/WORKFLOW.md) and
[examples/issues.json](examples/issues.json) together. Each issue needs unique IDs and
identifiers, an active state such as `Todo`, the `symphony` label, and `dispatchable: true`.

For either tracker, choose a dedicated root for disposable issue workspaces. Populate each new
workspace with an `after_create` hook. Clone into a child directory such as `repository`, then
use `git -C repository ...` in hooks and tell the agent to work there. Cloning into `.` fails
because Symphony places an initialization marker in the new workspace. Start with one agent
and a prompt containing the project's build/test commands and expected output.

See the [GitHub tracker reference](README.md#github-tracker) for pagination, issue mapping,
authentication, timeout, response limits, and error handling. Keep tokens out of workflows,
issue fields, and command strings. Symphony removes the four documented GitHub token environment
variables from Codex's child environment, including names declared before workflow reloads;
the host's existing `gh` credential-store access remains available under host access controls.

### 3. Review and preserve results before closing an issue

After `--once` finishes:

1. Stop further dispatch while reviewing: remove the `symphony` label from an open GitHub issue,
   or set a JSON issue to `"state": "Review"` and `"dispatchable": false`.
2. Inspect the workspace, diff, test results, and logs.
3. Push or copy the results somewhere outside the disposable workspace.
4. Close the GitHub issue, or set the JSON issue's state to `Done`, only after preserving the result.

**Marking an issue terminal can cause its workspace to be deleted.** A commit stored only inside
that workspace is not sufficient preservation. An open GitHub issue without the required label
is suitable for review without making it terminal.

When ready, omit `--once` to poll continuously. An issue that remains eligible can run repeatedly,
even after a successful attempt. `max_turns` limits one worker attempt. The demo and generic GitHub
example leave PR creation to the operator. With the default workflow, check the draft PR and
the hook results before closing the issue.

## Svensk arbetsguide

### 1. Vad Symphony gör

Använd Symphony-Eiffel som en arbetsledare för Codex: du beskriver avgränsade utvecklingsuppgifter,
Symphony sköter körningarna och du granskar resultatet.

| Del | Så fungerar det |
| --- | --- |
| Uppdragslista | GitHub Issues via `tracker.kind: github`, en lokal `issues.json` via `json_file`, eller en minnesadapter för tester. |
| Arbetsinstruktioner | `WORKFLOW.md` innehåller körinställningar och instruktionen som Codex får tillsammans med ärendet. |
| Arbetskatalog | Varje ärende får en separat, tillfällig arbetskatalog. En hook kan klona projektets Git-repo i en underkatalog. |
| Utförande | Symphony startar en separat installerad och autentiserad Codex CLI genom `codex app-server` och hanterar samtidighet och återförsök. |
| Uppföljning | Strukturerade JSONL-loggar visar körningarna. Både standardflödet och GitHub-exemplet publicerar Codex slutsvar som en kommentar i ärendet. |

Eiffel är orkestratorns implementationsspråk. Uppdragen kan även gälla exempelvis C#/.NET eller
Python, om projektets bygg- och testverktyg finns på kördatorn. Jira och Linear har ännu inga
inbyggda adaptrar. GitHub-kopplingen läser ärenden; den synkroniserar inte GitHub Projects eller
kryssrutor i uppgiftslistor.

### 2. Börja med ett tydligt uppdrag och en agent

Behåll vanlig Codex-dialog för problemlösning och uppgifter som fortfarande behöver diskuteras.
Använd Symphony när uppgiften har tydliga gränser och acceptanskriterier. Ett lämpligt första
uppdrag är:

> Lägg till tester för felaktiga indata i den angivna komponenten. Ändra inte komponentens
> publika gränssnitt. Kör projektets befintliga testkommando. Redovisa ändrade filer,
> faktiskt utförda kontroller och eventuella kvarstående problem.

Börja med ett projekt, en agent åt gången och manuell granskning efter varje engångskörning.
Du bestämmer uppgiften och acceptanskriterierna, Symphony driver körningen och Codex ändrar och
kontrollerar filerna. En lyckad körning innebär inte automatiskt att resultatet är godkänt.

### 3. Bygg och prova den lokala demonstrationen

Kör kommandona i den engelska snabbstarten ovan från repots rot. Kör dem stegvis och åtgärda
bygg- eller testfel innan du fortsätter. På Ubuntu används Bash för att bygga och köra testerna
och Python 3 för integrationstestet. På Windows används PowerShell. För en riktig körning behövs
även Git, Bash och en autentiserad Codex CLI. Se [kraven i README](README.md#requirements).

`--validate` kontrollerar konfigurationen utan att skapa eller ta bort arbetskataloger, köra
hooks, kontakta GitHub eller starta Codex. `--once` gör däremot en riktig körning om ett ärende
är körbart. Demonstrationen använder en lokal JSON-fil och skapar ett tomt Git-repo, så den
arbetar inte i ditt befintliga projekt. Kontrollera att `GREETING.md` skapats och motsvarar
uppdraget.

Det dokumenterade app-server-schemat är verifierat mot `codex-cli 0.130.0-alpha.5`, vilket inte
innebär att alla CLI-versioner fungerar. Följ [versionskontrollen i README](README.md#codex-app-server-compatibility)
när Codex uppgraderas. Mocktestet kontrollerar klientprotokollet utan riktiga konton; en lokal
validering eller ett mocktest bekräftar inte åtkomst till GitHub.

### 4. Koppla flödet till ett riktigt projekt

Från repots rot använder Symphony [WORKFLOW.md](WORKFLOW.md) när du utelämnar sökvägen.
På Windows kör `& $symphony --validate` en lokal kontroll. **`& $symphony --once` kan publicera
en kommentar, pusha ändringar och skapa en PR som utkast** för öppna ärenden med etiketten `symphony` i
`andersoxie/Symphony-Eiffel`. Läs [körningsexemplet](README.md#run-symphony-on-itself-windows)
och granska [publiceringsskriptet](scripts/Publish-SymphonyIssue.ps1) före körning.

För GitHub Issues kan du kopiera [GitHub-exemplet](examples/github/WORKFLOW.md) till
`pilot/WORKFLOW.md`. Ange `--repo OWNER/REPO` vid varje körning eller sätt
`tracker.provider.repository` i din kopia. Kloningshooken läser ditt val från
`SYMPHONY_REPOSITORY`. Kör `gh --version`, logga in med
`gh auth login --hostname github.com` och kontrollera inloggningen med
`gh auth status --hostname github.com`. Inga tokenvärden ska läggas i konfigurationen.

Exemplet använder `open` som aktiv status, `closed` som terminal status och kräver etiketten
`symphony`. Lägg etiketten på ett öppet ärende som du vill köra. GitHub-adaptern läser alla sidor
och både öppna och stängda ärenden vid uppdateringar, så den kan upptäcka avslutade ärenden och
borttagna etiketter. Pull requests som GitHub returnerar från ärende-API:et ignoreras. Etiketter
filtreras lokalt. Fullständiga begränsningar finns i [referensen](README.md#github-tracker).

För en lokal kö: kopiera i stället [JSON-flödet](examples/WORKFLOW.md) och
[issues.json](examples/issues.json) till `pilot`. Ett avgränsat uppdrag kan se ut så här:

```json
{
  "issues": [
    {
      "id": "pilot-001",
      "identifier": "PILOT-1",
      "title": "Dokumentera kontroll efter installation",
      "description": "Skapa docs/SMOKE_TEST.md med en kort installationskontroll. Utgå från README.md och befintliga scripts. Beskriv validering och en engångskörning. Arbeta i underkatalogen repository. Ändra inga befintliga filer. Kontrollera filnamn och kommandon mot repot. Skilj mellan kontroller du kört och kontroller som bara beskrivs.",
      "state": "Todo",
      "labels": ["symphony"],
      "dispatchable": true
    }
  ]
}
```

Om JSON-flödet ska arbeta på ett riktigt projekt, ersätt dess `git init` med en kloningshook.
Följande Windows-exempel klonar Symphony-repot i en underkatalog:

```yaml
workspace:
  root: C:/SymphonyWorkspaces/pilot

hooks:
  timeout_ms: 60000
  after_create: |-
    git clone https://github.com/andersoxie/Symphony-Eiffel.git repository
    if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
  before_run: |-
    git -C repository status --short
  after_run: |-
    git -C repository status --short
```

Kloning direkt i `.` fungerar inte eftersom Symphony lägger en initieringsmarkör där. Ange även
i prompten att agenten ska göra ändringar och köra kontroller i `repository`. `after_create`
körs bara när arbetskatalogen skapas; projektet klonas inte på nytt inför varje försök. Hooks
körs på värddatorn utanför Codex-sandboxen, så granska dem som körbar kod.

Behåll en samtidig agent och `max_turns: 1` under piloten. Lägg exempelvis till följande i
Markdown-prompten:

> Läs projektets AGENTS.md om den finns. Arbeta i underkatalogen repository. Genomför endast
> det angivna uppdraget. Lämna ändringarna för manuell granskning. Gör ingen commit, push,
> merge, driftsättning, GitHub-kommentar eller ärendestängning. Skriv en kort RESULTAT.md i
> repository med ändrade filer, faktiskt utförda kontroller och eventuella hinder.

För GitHub kan du välja repo på kommandoraden. Byt ut `octo/project` mot ditt repo.

```powershell
$repo = 'octo/project'
& $symphony --validate --repo $repo .\pilot\WORKFLOW.md
& $symphony --once --repo $repo .\pilot\WORKFLOW.md
```

Om du har angett repot i filen eller använder en lokal JSON-kö kör du utan `--repo`.

```powershell
& $symphony --validate .\pilot\WORKFLOW.md
& $symphony --once .\pilot\WORKFLOW.md
```

### 5. Överlämna till granskning innan ärendet avslutas

Både standardflödet och GitHub-exemplet kräver skrivrättighet för att kommentera ärenden.
Sätt `tracker.provider.comment_on_completion` till `false` för att stänga av kommentarerna.
Det påverkar inte standardflödets separata publiceringsskript. En avslutad körning
ändrar inte ärendets status. I kontinuerlig drift kan ett ärende som fortfarande är valbart
köras igen, även efter ett lyckat försök. `max_turns` begränsar ett enskilt arbetsförsök.

| Källa | Stoppa fortsatt körning för granskning | Avsluta efter att resultatet säkrats |
| --- | --- | --- |
| GitHub Issues | Ta bort etiketten `symphony` och behåll ärendet öppet. | Stäng ärendet, vilket gör det terminalt enligt exemplet. |
| Lokal JSON | Sätt `"state": "Review"` och `"dispatchable": false`. | Sätt status till `Done`, som är terminal i JSON-exemplet. |

Gör granskningsändringen efter att `--once` avslutats och före nästa körning. Granska diff,
kontroller och loggar, och spara sedan resultatet utanför den tillfälliga arbetskatalogen.

**Stäng inte GitHub-ärendet och sätt inte `Done` innan resultatet är säkrat.** Terminala ärenden
kan få sin arbetskatalog borttagen vid avstämning, även vid uppstart. En lokal commit som bara
finns i arbetskatalogen räcker inte; kopiera resultatet eller pusha det till ett beständigt repo.

### 6. Bygg vidare från den fungerande kedjan

Standardflödets PowerShell-skript kan publicera en verifierad ändring som en PR kopplad till
ärendet. Kontrollera om `workspace_hook_failed` finns i loggen även när arbetet avslutats med
`worker_completed`. Ta bort etiketten `symphony` under granskningen. Den inbyggda adaptern
ändrar inte ärendets status.

För Jira behövs fortfarande en separat adapter eller en integration som exporterar ärenden till
JSON-kön. En sådan integration behöver även hantera överlämning till granskning och säkra
resultatet innan terminal städning. Börja med dokumentation och tester, gå vidare till mindre
felrättningar och utöka parallelliteten när hela kedjan från uppdrag till granskning fungerar.
