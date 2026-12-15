[CmdletBinding()]
param(
    [string] $Executable
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
if ([string]::IsNullOrWhiteSpace($Executable)) {
    $Executable = Join-Path $PSScriptRoot '../.build/eiffel/EIFGENs/symphony/W_code/symphony.exe'
}
$Executable = (Resolve-Path -LiteralPath $Executable).Path
$buildRoot = (New-Item -ItemType Directory -Force -Path "$PSScriptRoot/../.build").FullName
$fixture = (New-Item -ItemType Directory -Path (Join-Path $buildRoot ("cleanup-" + [guid]::NewGuid()))).FullName
$workspaces = Join-Path $fixture 'workspaces'
$outside = Join-Path $fixture 'outside'
$workflow = Join-Path $fixture 'WORKFLOW.md'

function Get-CleanupWarnings {
    # Keep native stderr available for diagnosing nonzero exits in Windows PowerShell.
    $ErrorActionPreference = 'Continue'
    $output = @(& $Executable --once $workflow 2>&1 | ForEach-Object { $_.ToString() })
    if ($LASTEXITCODE -ne 0) { throw "Symphony exited $LASTEXITCODE.`n$($output -join "`n")" }
    $output | Where-Object { $_.StartsWith('{') } | ForEach-Object { $_ | ConvertFrom-Json -ErrorAction Stop } |
        Where-Object { $_.event -eq 'workspace_cleanup_failed' }
}

$junction = Join-Path $workspaces 'AFTER-LOCK/checkout'
Push-Location -LiteralPath $fixture
try {
    @'
---
tracker:
  kind: json_file
  provider:
    path: ./issues.json
  active_states: [Todo]
  terminal_states: [Done]
workspace:
  root: ./workspaces
---
Handle {{ issue.identifier }}.
'@ | Set-Content -LiteralPath $workflow -Encoding Ascii
    $issues = foreach ($identifier in 'READONLY', 'LOCKED', 'AFTER-LOCK') {
        New-Item -ItemType Directory -Path (Join-Path $workspaces $identifier) -Force | Out-Null
        @{ id = $identifier; identifier = $identifier; title = $identifier; state = 'Done'; dispatchable = $false }
    }
    $issues | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $fixture 'issues.json') -Encoding Ascii

    $objects = (New-Item -ItemType Directory -Path (Join-Path $workspaces 'READONLY/.git/objects/ab') -Force).FullName
    New-Item -ItemType Directory -Path $outside | Out-Null
    $sentinel = Join-Path $outside 'contents.txt'
    [IO.File]::WriteAllText($sentinel, 'preserved')
    $externalObject = Join-Path $outside 'original'
    [IO.File]::WriteAllText($externalObject, 'object')
    New-Item -ItemType HardLink -Path (Join-Path $objects 'shared') -Target $externalObject | Out-Null
    (Get-Item -LiteralPath $externalObject).IsReadOnly = $true
    $privateObject = Join-Path $objects 'private'
    [IO.File]::WriteAllText($privateObject, 'object')
    (Get-Item -LiteralPath $privateObject).IsReadOnly = $true
    New-Item -ItemType Junction -Path $junction -Target $outside | Out-Null

    $lockedFile = Join-Path $workspaces 'LOCKED/busy'
    $handle = [IO.File]::Open($lockedFile, 'CreateNew', 'ReadWrite', 'None')
    try {
        $warnings = @(Get-CleanupWarnings)
        if ($warnings.Count -ne 1 -or $warnings[0].issue_identifier -cne 'LOCKED' -or
            $warnings[0].message -notmatch 'workspace_remove_error' -or
            -not $warnings[0].message.Contains($lockedFile)) {
            throw 'Expected a single workspace_remove_error warning identifying LOCKED and its busy file.'
        }
        if (-not [IO.File]::Exists($lockedFile)) { throw 'Expected locked file to remain until released.' }
        if (-not (Test-Path -LiteralPath (Join-Path $workspaces 'LOCKED/.symphony-incomplete'))) {
            throw 'A partially removed workspace must be marked for reset if its issue reopens.'
        }
        foreach ($identifier in 'READONLY', 'AFTER-LOCK') {
            if (Test-Path -LiteralPath (Join-Path $workspaces $identifier)) { throw "Workspace $identifier survived cleanup." }
        }
        if ([IO.File]::ReadAllText($sentinel) -cne 'preserved') { throw 'Cleanup changed the junction target.' }
        if ([IO.File]::ReadAllText($externalObject) -cne 'object' -or -not (Get-Item -LiteralPath $externalObject).IsReadOnly) {
            throw 'Cleanup changed the external hard link.'
        }
    } finally {
        $handle.Dispose()
    }
    if (@(Get-CleanupWarnings).Count -ne 0 -or (Test-Path -LiteralPath (Join-Path $workspaces 'LOCKED'))) {
        throw 'Expected the next startup to remove LOCKED after its file handle closed.'
    }
} finally {
    Pop-Location
    if (Test-Path -LiteralPath $junction) { [IO.Directory]::Delete($junction) }
    $fixturePath = (Resolve-Path -LiteralPath $fixture).Path
    if ((Split-Path -Parent $fixturePath) -ne $buildRoot) { throw "Unexpected fixture path $fixturePath" }
    Remove-Item -LiteralPath $fixturePath -Recurse -Force
}
Write-Host 'Windows terminal workspace cleanup passed for read-only files, hard links, a junction, and a locked file across two startups.'
