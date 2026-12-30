[CmdletBinding()]
param(
    [Parameter(Mandatory)] [string] $Checkout,
    [Parameter(Mandatory)] [ValidatePattern('\A[0-9a-f]{40}(?:[0-9a-f]{24})?\z')] [string] $Tree
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$hostRoot = Split-Path -Parent $PSScriptRoot
$tempRoot = [IO.Path]::GetTempPath()
$root = (New-Item -ItemType Directory -Path (Join-Path $tempRoot ("sym-" + [guid]::NewGuid().ToString('N')))).FullName
$savedYaml = $env:SYMPHONY_YAML
$savedConfig = $env:SYMPHONY_ECF
try {
    # Never reuse the worker's build products, scripts or integration fixture.
    $archive = Join-Path $root 'candidate.zip'
    & git -C $Checkout archive --format=zip "--output=$archive" $Tree -- src symphony.ecf
    if ($LASTEXITCODE -ne 0) { throw 'Cannot export publication tree.' }
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $candidate = Join-Path $root 'candidate'
    [IO.Compression.ZipFile]::ExtractToDirectory($archive, $candidate)
    $scripts = New-Item -ItemType Directory -Path "$candidate/scripts"
    foreach ($name in 'build.ps1', 'resolve-ecf.ps1', 'integration-test.ps1', 'test-workspace-cleanup.ps1') {
        Copy-Item -LiteralPath (Join-Path $PSScriptRoot $name) -Destination $scripts.FullName
    }
    $fixture = New-Item -ItemType Directory -Path "$candidate/tests/fixtures/integration" -Force
    foreach ($name in 'WORKFLOW.md', 'issues.json', 'fake_codex.sh') {
        Copy-Item -LiteralPath "$hostRoot/tests/fixtures/integration/$name" -Destination $fixture.FullName
    }
    $env:SYMPHONY_ECF = $null
    if (-not $savedYaml) {
        $env:SYMPHONY_YAML = "$hostRoot/.build/es-libraries/Src/contrib/library/text/parser/yaml/library"
    }
    Push-Location -LiteralPath $candidate
    try {
        foreach ($step in 'build.ps1', 'integration-test.ps1') {
            & "$env:SystemRoot/System32/WindowsPowerShell/v1.0/powershell.exe" -NoProfile -NonInteractive -ExecutionPolicy RemoteSigned -File "$candidate/scripts/$step"
            if ($LASTEXITCODE -ne 0) { throw "$step failed with exit code $LASTEXITCODE for tree $Tree" }
        }
    } finally {
        Pop-Location
    }
} finally {
    $env:SYMPHONY_YAML = $savedYaml
    $env:SYMPHONY_ECF = $savedConfig
    if ((Split-Path -Parent $root) -ne $tempRoot.TrimEnd('\')) { throw 'Unexpected publication test directory.' }
    Remove-Item -LiteralPath $root -Recurse -Force
}
