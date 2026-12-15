[CmdletBinding()]
param([Parameter(Mandatory)][string] $Executable)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$Executable = (Resolve-Path -LiteralPath $Executable).Path
$build = (New-Item -ItemType Directory -Force -Path "$PSScriptRoot/../.build").FullName
$fixture = (New-Item -ItemType Directory -Path (Join-Path $build ("lookup-" + [guid]::NewGuid()))).FullName
$previousBashEnv = $env:BASH_ENV

try {
    $workflow = Join-Path $fixture 'WORKFLOW.md'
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
codex:
  command: codex.exe --symphony-lookup-test app-server
---
Handle {{ issue.identifier }}.
'@ | Set-Content -LiteralPath $workflow -Encoding Ascii
    $cases = @{ PRIORITY = 45; FALLBACK = 46; MISSING = 127 }
    $issues = foreach ($name in $cases.Keys) {
        @{ id = $name; identifier = $name; title = $name; state = 'Todo'; dispatchable = $true }
    }
    $issues | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $fixture 'issues.json') -Encoding Ascii

    # Control only the test child's login shell. Neither the real CLI nor the package manager is needed.
    $env:BASH_ENV = (Join-Path $fixture 'setup.sh').Replace('\','/')
    $setup = @'
PATH=/usr/bin:/bin
if [[ $PWD == */PRIORITY ]]; then PATH="$PWD/../../path cli:$PATH"; fi
function powershell.exe {
    [[ $PWD == */FALLBACK && $* == *Get-AppxPackage*OpenAI.Codex* ]] || return 1
    cygpath -aw "$PWD/../../desktop package"
}
'@
    [IO.File]::WriteAllText($env:BASH_ENV, $setup.Replace("`r`n", "`n") + "`n")
    $mock = @'
#!/usr/bin/bash
IFS= read -r message || exit 50
[[ $message == *initialize* && $1 == --symphony-lookup-test && $2 == app-server ]] || exit 51
'@
    foreach ($cli in @{'path cli' = 45; 'desktop package/app/resources' = 46}.GetEnumerator()) {
        $bin = New-Item -ItemType Directory -Path (Join-Path $fixture $cli.Key) -Force
        [IO.File]::WriteAllText((Join-Path $bin.FullName 'codex.exe'), $mock.Replace("`r`n", "`n") + "`nexit $($cli.Value)`n")
    }
    $output = @(& $Executable --once $workflow)
    if ($LASTEXITCODE -ne 0) { throw "Lookup fixture failed. $output" }
    $failures = @($output | Where-Object { $_.StartsWith('{') } | ForEach-Object { $_ | ConvertFrom-Json } |
        Where-Object { $_.event -eq 'worker_failed' })
    foreach ($name in $cases.Keys) {
        $failure = @($failures | Where-Object { $_.issue_identifier -ceq $name })
        if ($failure.Count -ne 1 -or -not $failure[0].message.Contains('(phase=initialize)') -or
            -not $failure[0].message.Contains("(exit_code=$($cases[$name]))")) {
            throw "Unexpected lookup result for $name. $output"
        }
    }
} finally {
    $env:BASH_ENV = $previousBashEnv
    $path = (Resolve-Path -LiteralPath $fixture).Path
    if ((Split-Path -Parent $path) -ne $build) { throw "Unexpected fixture path $path" }
    Remove-Item -LiteralPath $path -Recurse -Force
}
Write-Host 'Windows CLI lookup passed for PATH priority, desktop fallback and missing installation.'
