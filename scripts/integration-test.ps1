[CmdletBinding()]
param(
    [string] $Executable
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$repositoryRoot = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..')).Path
if ([string]::IsNullOrWhiteSpace($Executable)) {
    $executableName = if ($env:OS -eq 'Windows_NT') { 'symphony.exe' } else { 'symphony' }
    $Executable = Join-Path $repositoryRoot ".build/eiffel/EIFGENs/symphony/W_code/$executableName"
}
$Executable = (Resolve-Path -LiteralPath $Executable -ErrorAction Stop).Path
if ($env:OS -eq 'Windows_NT') {
    & (Join-Path $PSScriptRoot 'test-workspace-cleanup.ps1') -Executable $Executable
    & (Join-Path $PSScriptRoot 'test-codex-lookup.ps1') -Executable $Executable
}
$workflow = Join-Path $repositoryRoot 'tests/fixtures/integration/WORKFLOW.md'

$rawLines = @(& $Executable --once $workflow 2>&1)
$applicationExitCode = $LASTEXITCODE
$lines = @($rawLines | ForEach-Object { $_.ToString() })
$lines | ForEach-Object { Write-Host $_ }

if ($applicationExitCode -ne 0) {
    throw "Symphony integration run exited $applicationExitCode."
}

$allEvents = @($lines | Where-Object { $_.TrimStart().StartsWith('{') } | ForEach-Object { $_ | ConvertFrom-Json })
$events = @($allEvents | Where-Object { $_.issue_identifier -ceq 'MOCK-1' })
$sessions = @($events | Where-Object { $_.event -eq 'session_started' })
$toolCalls = @($events | Where-Object { $_.event -in 'unsupported_tool_call', 'session_started' } | Select-Object -ExpandProperty event)
$unclassified = @($events | Where-Object { $_.event -eq 'other_message' })
$usageEvents = @($events | Where-Object { $_.message -eq 'thread/tokenUsage/updated' })
$rateLimitEvents = @($events | Where-Object { $_.message -eq 'account/rateLimits/updated' })
$completed = @($events | Where-Object { $_.event -eq 'worker_completed' })
$pids = @($sessions | ForEach-Object { $_.fields.codex_app_server_pid } | Select-Object -Unique)

if ($sessions.Count -ne 2) { throw "Expected two continuation turns; observed $($sessions.Count)." }
if ($pids.Count -ne 1) { throw "Expected both turns to reuse one app-server process." }
if (($toolCalls -join ',') -cne 'unsupported_tool_call,session_started,unsupported_tool_call,session_started') {
    throw 'Expected a tool request before and after the first turn started.'
}
if ($unclassified.Count -ne 1) { throw 'Expected one safely summarized unclassified protocol message.' }
if ($rateLimitEvents.Count -ne 1) { throw 'Expected one rate-limit update event.' }
if ($usageEvents.Count -ne 2 -or $usageEvents[-1].fields.input_tokens -ne 2 -or
    $usageEvents[-1].fields.output_tokens -ne 2 -or $usageEvents[-1].fields.total_tokens -ne 4) {
    throw 'Expected cumulative tokenUsage.total counters from the current app-server schema.'
}
if (($lines -join "`n") -match 'SYMPHONY_PROTOCOL_SECRET_SENTINEL') {
    throw 'Raw mock app-server data appeared in application logs.'
}
foreach ($case in @(
    @{ Identifier = 'MOCK-INITIALIZE-EXIT'; Events = 'startup_failed,worker_failed'; Fields = '(phase=initialize)', '(exit_code=42)' },
    @{ Identifier = 'MOCK-THREAD-EXIT'; Events = 'startup_failed,worker_failed'; Fields = '(phase=thread/start)', '(exit_code=43)' },
    @{ Identifier = 'MOCK-TURN-EXIT'; Events = 'worker_failed'; Fields = '(phase=turn/start)', '(exit_code=44)' },
    @{ Identifier = 'MOCK-UNKNOWN-REQUEST'; Events = 'unsupported_request,startup_failed,worker_failed'; Fields = 'Unsupported app-server request method' }
)) {
    $observed = @($allEvents | Where-Object {
        $_.issue_identifier -ceq $case.Identifier -and
        $_.event -in 'startup_failed', 'unsupported_request', 'session_started', 'worker_completed', 'worker_failed'
    })
    $sequence = ($observed | Select-Object -ExpandProperty event) -join ','
    if ($sequence -cne $case.Events) {
        throw "Expected $($case.Events) for $($case.Identifier), got $sequence."
    }
    foreach ($entry in $observed) {
        foreach ($field in $case.Fields) {
            if (-not $entry.message.Contains($field)) {
                throw "Missing $field in $($case.Identifier) $($entry.event)."
            }
        }
    }
}
if ($completed.Count -ne 1) { throw 'Expected a successful worker completion.' }
$terminalEvents = @($allEvents | Where-Object {
    $_.issue_identifier -ceq 'MOCK-MISSING-STATUS' -and
    $_.event -in 'turn_completed', 'turn_failed', 'turn_cancelled', 'worker_completed', 'worker_failed'
} | Select-Object -ExpandProperty event)
if (($terminalEvents -join ',') -ne 'turn_completed,turn_failed,worker_failed') {
    throw "Expected a successful first turn and a failed worker after the second turn omitted its status. Got $terminalEvents."
}
foreach ($identifier in 'MOCK-1', 'MOCK-MISSING-STATUS') {
    $descendantPidFile = Join-Path $repositoryRoot "tests/fixtures/integration/workspaces/$identifier/.fake-descendant.pid"
    $descendantProcessId = [int](Get-Content -LiteralPath $descendantPidFile -Raw).Trim()
    if ($descendantProcessId -le 0) { throw "Invalid descendant PID for $identifier." }
    if ($null -ne (Get-Process -Id $descendantProcessId -ErrorAction SilentlyContinue)) {
        throw "App-server descendant process $descendantProcessId for $identifier survived session shutdown."
    }
}

Write-Host 'Mock integration passed for successful completion, missing turn status, descendant cleanup, overlapping request IDs, rejected requests and exits during initialize, thread/start and turn/start.'
