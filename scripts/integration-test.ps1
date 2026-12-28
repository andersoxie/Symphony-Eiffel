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
}
$workflow = Join-Path $repositoryRoot 'tests/fixtures/integration/WORKFLOW.md'

if ($env:OS -eq 'Windows_NT') {
    # A writer may have the workflow locked even after the readability check succeeds.
    $lock = [IO.File]::Open($workflow, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::None)
    $savedPreference = $ErrorActionPreference
    try {
        $ErrorActionPreference = 'Continue'
        $lockedOutput = @(& $Executable --validate $workflow 2>&1)
        $lockedExitCode = $LASTEXITCODE
    } finally {
        $ErrorActionPreference = $savedPreference
        $lock.Dispose()
    }
    if ($lockedExitCode -ne 2 -or ($lockedOutput -join ' ') -notmatch 'missing_workflow_file') {
        throw "Expected a workflow read error while locked. Got exit $lockedExitCode and $lockedOutput."
    }
}

foreach ($level in 'debug', 'info', 'warning', 'error') {
    $output = @(& $Executable --validate --log-level $level $workflow 2>&1)
    if ($LASTEXITCODE -ne 0 -or -not ($output -match 'Workflow and tracker configuration are valid')) {
        throw "Validation failed with --log-level $level."
    }
    $hasInfo = [bool]($output -match 'workflow_applied')
    if ($hasInfo -ne ($level -in 'debug', 'info')) {
        throw "Unexpected visibility of workflow_applied with --log-level $level."
    }
}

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
$toolCalls = @($events | Where-Object { $_.event -eq 'unsupported_tool_call' })
$unclassified = @($events | Where-Object { $_.event -eq 'other_message' })
$usageEvents = @($events | Where-Object { $_.message -eq 'thread/tokenUsage/updated' })
$rateLimitEvents = @($events | Where-Object { $_.message -eq 'account/rateLimits/updated' })
$completed = @($events | Where-Object { $_.event -eq 'worker_completed' })
$pids = @($sessions | ForEach-Object { $_.fields.codex_app_server_pid } | Select-Object -Unique)

if ($sessions.Count -ne 2) { throw "Expected two continuation turns; observed $($sessions.Count)." }
if ($pids.Count -ne 1) { throw "Expected both turns to reuse one app-server process." }
if ($toolCalls.Count -ne 1) { throw 'Expected one structured unsupported dynamic-tool response.' }
if ($unclassified.Count -ne 1) { throw 'Expected one safely summarized unclassified protocol message.' }
if ($rateLimitEvents.Count -ne 1) { throw 'Expected one rate-limit update event.' }
if ($usageEvents.Count -ne 2 -or $usageEvents[-1].fields.input_tokens -ne 2 -or
    $usageEvents[-1].fields.output_tokens -ne 2 -or $usageEvents[-1].fields.total_tokens -ne 4) {
    throw 'Expected cumulative tokenUsage.total counters from the current app-server schema.'
}
if (($lines -join "`n") -match 'SYMPHONY_PROTOCOL_SECRET_SENTINEL') {
    throw 'An unclassified app-server payload was copied into application logs.'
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

Write-Host 'Mock integration passed for successful completion, missing turn status, descendant cleanup, and structured tool rejection.'
