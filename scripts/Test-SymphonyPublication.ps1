[CmdletBinding()]
param(
    [Parameter(Mandatory)] [string] $Checkout,
    [Parameter(Mandatory, ParameterSetName = 'Verify')]
    [ValidatePattern('\A[0-9a-f]{40}(?:[0-9a-f]{24})?\z')] [string] $Tree,
    [Parameter(Mandatory, ParameterSetName = 'Cleanup')] [switch] $CleanupOnly
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$hostRoot = Split-Path -Parent $PSScriptRoot
# The publisher holds the checkout lease. Derive a stable, short path so the next
# Prepare can reclaim a killed verification without trusting a worker-supplied path.
$Checkout = (Resolve-Path -LiteralPath $Checkout).ProviderPath
$tempRoot = [IO.Path]::GetTempPath().TrimEnd('\')
$sha = [Security.Cryptography.SHA256]::Create()
try {
    $digest = $sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($Checkout.ToUpperInvariant()))
    $key = [BitConverter]::ToString($digest, 0, 16).Replace('-', '')
} finally {
    $sha.Dispose()
}
$root = Join-Path $tempRoot "sym-$key"

function Remove-VerificationRemnants([IO.DirectoryInfo] $Directory) {
    # A kill during the cleanup tests can leave junctions and read-only hard
    # links. Unlink the entry itself, preserving attributes on other links.
    # Same FileDispositionInfoEx flags as src/platform/sym_workspace_delete.h.
    if (-not ('Symphony.VerificationCleanup' -as [type])) {
        Add-Type -Namespace Symphony -Name VerificationCleanup -MemberDefinition @'
[System.Runtime.InteropServices.DllImport("kernel32.dll", CharSet=System.Runtime.InteropServices.CharSet.Unicode, SetLastError=true)]
static extern Microsoft.Win32.SafeHandles.SafeFileHandle CreateFile(string path, int access, int share,
    IntPtr security, int creation, int flags, IntPtr template);
[System.Runtime.InteropServices.DllImport("kernel32.dll", SetLastError=true)]
static extern bool SetFileInformationByHandle(Microsoft.Win32.SafeHandles.SafeFileHandle file,
    int infoClass, ref int flags, int size);
public static void Unlink(string path) {
    const int deleteAccess = 0x10000, openReparsePoint = 0x200000, backupSemantics = 0x2000000;
    using (var file = CreateFile(path, deleteAccess, 1, IntPtr.Zero, 3,
                                 openReparsePoint | backupSemantics, IntPtr.Zero)) {
        int flags = 0x01 | 0x02 | 0x10; // Delete, POSIX semantics, ignore read-only
        if (file.IsInvalid || !SetFileInformationByHandle(file, 21, ref flags, sizeof(int)))
            throw new System.ComponentModel.Win32Exception(System.Runtime.InteropServices.Marshal.GetLastWin32Error());
    }
}
'@
    }
    foreach ($entry in $Directory.GetFileSystemInfos()) {
        if ($entry -is [IO.DirectoryInfo] -and -not ($entry.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
            Remove-VerificationRemnants $entry
        } else {
            [Symphony.VerificationCleanup]::Unlink($entry.FullName)
        }
    }
    $Directory.Delete()
}

function Clear-VerificationDirectory {
    if (Test-Path -LiteralPath $root) {
        $directory = Get-Item -LiteralPath $root -Force
        if (-not $directory.PSIsContainer -or $directory.Parent.FullName -ne $tempRoot -or
            ($directory.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
            throw 'Unexpected publication test directory.'
        }
        # Directory.Delete does not traverse junctions left by interrupted tests.
        try {
            [IO.Directory]::Delete($directory.FullName, $true)
        } catch [UnauthorizedAccessException] {
            Remove-VerificationRemnants $directory
        }
    }
}

Clear-VerificationDirectory
if ($CleanupOnly) { return }
$savedYaml = $env:SYMPHONY_YAML
$savedConfig = $env:SYMPHONY_ECF
$null = New-Item -ItemType Directory -Path $root
try {
    # Restore a checkout from the selected tree. Unlike git archive this includes
    # export-ignore files. Both the index and work tree are private to this build.
    $candidate = (New-Item -ItemType Directory -Path "$root/candidate").FullName
    $savedIndex = $env:GIT_INDEX_FILE
    try {
        $env:GIT_INDEX_FILE = Join-Path $root 'index'
        & git -C $Checkout "--work-tree=$candidate" -c core.sparseCheckout=false -c core.symlinks=false restore "--source=$Tree" --staged --worktree -- src symphony.ecf
        if ($LASTEXITCODE -ne 0) { throw 'Cannot restore publication tree.' }
    } finally {
        $env:GIT_INDEX_FILE = $savedIndex
    }
    # Use trusted host scripts and test inputs. Do not copy previous test workspaces.
    $scripts = New-Item -ItemType Directory -Path "$candidate/scripts"
    foreach ($name in 'build.ps1', 'resolve-ecf.ps1', 'test.ps1', 'integration-test.ps1', 'test-workspace-cleanup.ps1') {
        Copy-Item -LiteralPath (Join-Path $PSScriptRoot $name) -Destination $scripts.FullName
    }
    foreach ($name in 'support', 'unit') {
        $destination = New-Item -ItemType Directory -Path "$candidate/tests/$name" -Force
        Get-ChildItem -LiteralPath "$hostRoot/tests/$name" -File -Filter '*.e' |
            Copy-Item -Destination $destination.FullName
    }
    $null = New-Item -ItemType Directory -Path "$candidate/examples"
    Copy-Item -LiteralPath "$hostRoot/examples/issues.json" -Destination "$candidate/examples"
    $fixture = New-Item -ItemType Directory -Path "$candidate/tests/fixtures/integration" -Force
    Copy-Item -LiteralPath "$hostRoot/tests/fixtures/duplicate_issues.json" -Destination "$candidate/tests/fixtures"
    foreach ($name in 'WORKFLOW.md', 'issues.json', 'fake_codex.sh') {
        Copy-Item -LiteralPath "$hostRoot/tests/fixtures/integration/$name" -Destination $fixture.FullName
    }
    $env:SYMPHONY_ECF = $null
    if (-not $savedYaml) {
        $env:SYMPHONY_YAML = "$hostRoot/.build/es-libraries/Src/contrib/library/text/parser/yaml/library"
    }
    Push-Location -LiteralPath $candidate
    try {
        foreach ($step in 'build.ps1', 'test.ps1', 'integration-test.ps1') {
            & "$env:SystemRoot/System32/WindowsPowerShell/v1.0/powershell.exe" -NoProfile -NonInteractive -ExecutionPolicy RemoteSigned -File "$candidate/scripts/$step"
            if ($LASTEXITCODE -ne 0) { throw "$step failed with exit code $LASTEXITCODE for tree $Tree" }
        }
    } finally {
        Pop-Location
    }
} finally {
    $env:SYMPHONY_YAML = $savedYaml
    $env:SYMPHONY_ECF = $savedConfig
    Clear-VerificationDirectory
}
