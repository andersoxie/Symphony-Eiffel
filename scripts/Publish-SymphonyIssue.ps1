[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [ValidateSet('Prepare', 'Publish')]
    [string] $Stage
)

# Called by Symphony in the issue workspace. Only the host uses GitHub credentials.
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$env:GIT_TERMINAL_PROMPT = '0'
$env:GH_PROMPT_DISABLED = '1'
$repository = $env:SYMPHONY_REPOSITORY
if ($repository -cnotmatch '\A([a-zA-Z0-9._-]+)/([a-zA-Z0-9._-]+)\z' -or
    $Matches[1] -in '.', '..' -or $Matches[2] -in '.', '..') {
    throw 'Expected a GitHub owner/repository from Symphony.'
}
$owner = $Matches[1]
$repo = "github.com/$repository"
$workspacePrefix = [regex]::Escape($repo.Replace('/', '_'))
$utf8 = [Text.UTF8Encoding]::new($false)
$workspace = (Get-Location).Path
if ((Split-Path -Leaf $workspace) -notmatch ('^' + $workspacePrefix + '_([1-9][0-9]*)-[a-f0-9]{16}$')) {
    throw 'Unexpected issue workspace.'
}
$number = $Matches[1]
$branch = "codex/issue-$number"
$checkout = Join-Path $workspace 'repository'
$metadata = Join-Path $checkout '.git'
foreach ($directory in $checkout, $metadata) {
    $item = Get-Item -Force -LiteralPath $directory
    if (-not $item.PSIsContainer -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
        throw 'Expected a local Git checkout.'
    }
}
$attemptFile = Join-Path $metadata 'symphony-attempt'
$requestFile = Join-Path $workspace '.symphony-publish.json'
$pendingFile = Join-Path $metadata 'symphony-pending.json'
$guardFile = Join-Path $metadata 'symphony-pending.guard'
$bodyFile = Join-Path $metadata 'symphony-pr-body.md'
$resultFile = Join-Path $metadata 'symphony-pr-url'
# Use the same target as the origin and GitHub checks, including a CLI override.
# A matching file layout in another repository is not permission to run it here.
$verifySymphony = $repo.Equals('github.com/andersoxie/Symphony-Eiffel', [StringComparison]::OrdinalIgnoreCase)

function Invoke-CheckoutGit {
    $output = & git -C $checkout --literal-pathspecs @args
    if ($LASTEXITCODE -ne 0) { throw "Git $($args[0]) failed with exit code $LASTEXITCODE." }
    $output
}

function Invoke-IssueGitHub {
    $gh = Get-Command gh -ErrorAction Stop
    if ($gh.CommandType -eq 'Application') {
        # Windows PowerShell normally decodes native stdout using the shared
        # console code page. Read gh's UTF-8 output on a private pipe instead.
        $process = [Diagnostics.Process]::new()
        $bytes = [IO.MemoryStream]::new()
        try {
            $start = $process.StartInfo
            $start.FileName = $gh.Path
            $start.WorkingDirectory = $workspace
            $start.UseShellExecute = $false
            $start.RedirectStandardOutput = $true
            # .NET Framework has no ArgumentList. Quote each Windows argument,
            # doubling backslashes before embedded quotes and the closing quote.
            $quoted = foreach ($arg in $args) {
                '"' + ([string]$arg -replace '(\\*)"', '$1$1\"' -replace '(\\+)$', '$1$1') + '"'
            }
            $start.Arguments = $quoted -join ' '
            if (-not $process.Start()) { throw 'Could not launch GitHub CLI.' }
            # Drain and reap even if the command returned invalid UTF-8.
            $process.StandardOutput.BaseStream.CopyTo($bytes)
            $process.WaitForExit()
            $exitCode = $process.ExitCode
            if ($exitCode -eq 0) {
                $output = [Text.UTF8Encoding]::new($false, $true).GetString($bytes.GetBuffer(), 0, [int]$bytes.Length)
            }
        } finally {
            $bytes.Dispose()
            $process.Dispose()
        }
    } else {
        # PowerShell commands already return decoded strings.
        $output = & $gh @args
        $exitCode = $LASTEXITCODE
    }
    if ($exitCode -ne 0) { throw "GitHub $($args[0]) failed with exit code $exitCode." }
    ($output -join "`n").Trim()
}

function ConvertFrom-PublicationJson([string] $Json) {
    # ConvertFrom-Json silently maps unpaired surrogate escapes to U+FFFD.
    # Consume escaped backslashes and complete pairs before looking for a lone half.
    $escapes = '\\(?:\\|uD[89AB][0-9A-F]{2}\\uD[C-F][0-9A-F]{2}|(?<lone>uD[89A-F][0-9A-F]{2}))'
    foreach ($escape in [regex]::Matches($Json, $escapes, 'IgnoreCase')) {
        if ($escape.Groups['lone'].Success) { throw 'Unpaired surrogate in publication JSON.' }
    }
    ConvertFrom-Json -InputObject $Json
}

function Read-PublicationText([string] $Path) {
    # Never substitute a replacement character for a filename or pending PR text.
    $bytes = [IO.File]::ReadAllBytes($Path)
    try {
        $json = [Text.UTF8Encoding]::new($false, $true).GetString($bytes)
    } catch [Text.DecoderFallbackException] {
        throw 'Invalid UTF-8 in publication file.'
    }
    if ($json.Length -gt 0 -and $json[0] -eq [char]0xfeff) { $json = $json.Substring(1) }
    $json
}

function Write-PublicationFile([string] $Path, [string] $Content, [switch] $CreateOnly) {
    # Do not truncate an existing link or expose a half-written retry journal.
    $temporary = Join-Path $metadata ([IO.Path]::GetRandomFileName())
    try {
        [IO.File]::WriteAllText($temporary, $Content, $utf8)
        if (-not $CreateOnly -and [IO.File]::Exists($Path)) {
            # A brief reader can deny delete sharing on Windows. Retry only
            # the atomic rename, never truncate or delete the original.
            $stamp = [IO.File]::GetLastWriteTimeUtc($Path)
            for ($retry = 0; ; $retry++) {
                try {
                    [IO.File]::Replace($temporary, $Path, [NullString]::Value)
                    break
                } catch [IO.IOException] {
                    $code = $_.Exception.GetBaseException().HResult -band 0xffff
                    # Sharing/lock violation or ERROR_UNABLE_TO_REMOVE_REPLACED.
                    if ($code -notin 32, 33, 1175) { throw }
                    if ($retry -ge 5) { throw 'Publication file is busy. Retry when the reader closes it.' }
                    Start-Sleep -Milliseconds (50 * ($retry + 1))
                    if ([IO.File]::GetLastWriteTimeUtc($Path) -ne $stamp) {
                        throw 'Publication file changed while waiting for replacement.'
                    }
                }
            }
        } else {
            [IO.File]::Move($temporary, $Path)
        }
    } finally {
        [IO.File]::Delete($temporary)
    }
}

function Get-PublicationTree {
    # A literal path can still stage unlisted deletions when a file replaces a
    # directory or vice versa. Build the candidate without touching the actual index.
    $previousIndex = $env:GIT_INDEX_FILE
    $temporary = Join-Path $metadata ([IO.Path]::GetRandomFileName())
    try {
        $env:GIT_INDEX_FILE = $temporary
        Invoke-CheckoutGit read-tree $parent
        Invoke-CheckoutGit add -A '--' @paths
        Invoke-CheckoutGit diff --cached --check
        Invoke-CheckoutGit write-tree
    } finally {
        $env:GIT_INDEX_FILE = $previousIndex
        [IO.File]::Delete($temporary)
    }
}

function Assert-PublicationPaths($Pending) {
    # Check both sides of renames, including journals created by older hooks.
    # Read UTF-8 bytes directly to avoid console code pages and Git path quoting.
    $allowed = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    foreach ($path in $Pending.files) { [void]$allowed.Add($path) }
    $temporary = Join-Path $metadata ([IO.Path]::GetRandomFileName())
    try {
        Invoke-CheckoutGit diff --name-only --no-renames --ignore-submodules=none -z "--output=$temporary" $Pending.parent $Pending.tree '--'
        $names = [Text.UTF8Encoding]::new($false, $true).GetString([IO.File]::ReadAllBytes($temporary))
        foreach ($name in $names.Split([char]0)) {
            if ($name.Length -ne 0 -and -not $allowed.Contains($name)) { throw 'The publication includes an unlisted path.' }
        }
    } finally {
        [IO.File]::Delete($temporary)
    }
}

function Assert-CurrentWorkflow {
    # Use the host's dispatch snapshot, including when Prepare resumes a journal.
    $sha = [Security.Cryptography.SHA256]::Create()
    try {
        $bytes = [IO.File]::ReadAllBytes($env:SYMPHONY_WORKFLOW_PATH)
        $digest = [BitConverter]::ToString($sha.ComputeHash($bytes)).Replace('-', '')
    } finally {
        $sha.Dispose()
    }
    if ($digest -ne $env:SYMPHONY_WORKFLOW_SHA256) {
        throw 'Workflow changed or could not be verified before publication.'
    }
}

function Assert-PublicationTitle($Title) {
    if ($Title -isnot [string] -or [string]::IsNullOrWhiteSpace($Title)) { throw 'Invalid title.' }
    # Count Unicode scalars, including letters outside the basic multilingual plane.
    $titleLength = $Title.Length - [regex]::Matches($Title, '[\uD800-\uDBFF][\uDC00-\uDFFF]').Count
    if (-not [char]::IsLetter($Title, 0) -or $Title -match '[\p{Cc}\p{Zl}\p{Zp}"]' -or $titleLength -gt 120) {
        throw 'Invalid title.'
    }
}

function Assert-PublicationEligible {
    $issue = ConvertFrom-PublicationJson (Invoke-IssueGitHub issue view $number --repo $repo --json 'number,state,labels')
    # Keep the array as an object property across PowerShell versions.
    $routing = ConvertFrom-PublicationJson ('{"required":' + $env:SYMPHONY_REQUIRED_LABELS + '}')
    # Converting arbitrary JSON values to text can round fractional IDs.
    # Require the CLI's integer token and compare protocol strings literally.
    if (($issue.number -isnot [int] -and $issue.number -isnot [long]) -or
        -not $number.Equals([string]$issue.number, [StringComparison]::Ordinal) -or
        $issue.state -isnot [string] -or -not $issue.state.Equals('OPEN', [StringComparison]::Ordinal) -or
        $issue.labels -isnot [array] -or $routing.required -isnot [array]) {
        throw 'The issue is no longer eligible for publication.'
    }
    # Match the host's trimmed, lowercase label identity. A linguistic
    # comparison can silently discard joiners and variation selectors.
    $labels = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    foreach ($entry in $issue.labels) {
        if ($entry.name -is [string]) {
            [void]$labels.Add($entry.name.Trim().ToLowerInvariant())
        }
    }
    foreach ($label in (@('symphony') + $routing.required)) {
        if ($label -isnot [string] -or [string]::IsNullOrWhiteSpace($label) -or
            -not $labels.Contains($label.Trim().ToLowerInvariant())) {
            throw 'The issue is no longer eligible for publication.'
        }
    }
    # The issue lookup itself can block while the operator edits the workflow.
    Assert-CurrentWorkflow
}

function Get-OpenPullRequest {
    $pulls = Invoke-IssueGitHub pr list --repo $repo --base $baseBranch --head $branch --state all --json 'state,url,headRepositoryOwner' |
        ConvertFrom-Json
    $matchesForBranch = @($pulls | Where-Object { $_ -and $_.headRepositoryOwner.login -eq $owner })
    $open = $matchesForBranch | Where-Object state -eq 'OPEN' | Select-Object -First 1
    if (-not $open -and $matchesForBranch.Count) { throw 'The pull request was already closed or merged.' }
    $open
}

function Test-PublicationOrigin($Url) {
    # A reused checkout retains its original spelling. Only the GitHub
    # owner and repository can vary in case, never the URL structure.
    $Url -is [string] -and
        $Url -cmatch '\Ahttps://github\.com/([a-zA-Z0-9._-]+/[a-zA-Z0-9._-]+)\.git\z' -and
        $repository.Equals($Matches[1], [StringComparison]::OrdinalIgnoreCase)
}

function Assert-PublicationOrigin {
    # Git configuration can change while a GitHub read is in flight.
    $fetch = Invoke-CheckoutGit remote get-url origin
    $push = Invoke-CheckoutGit remote get-url --push --all origin
    if (-not (Test-PublicationOrigin $fetch) -or -not (Test-PublicationOrigin $push)) {
        throw 'Unexpected origin. Check the issue checkout.'
    }
}

function Assert-PublishedTip([string] $Commit) {
    # GitHub opens a PR by branch name. A concurrent push during the issue
    # lookup must not silently substitute a different commit.
    $ref = "refs/heads/$branch"
    Assert-PublicationOrigin
    $tip = Invoke-CheckoutGit ls-remote --refs origin $ref
    if ($tip -isnot [string] -or -not $tip.Equals("$Commit`t$ref", [StringComparison]::Ordinal)) {
        throw 'The remote branch changed. Inspect it before publishing.'
    }
    Assert-CurrentWorkflow
}

function Assert-PublicationCheckout([string] $ExpectedBranch, [string] $ExpectedCommit) {
    if (-not $ExpectedBranch.Equals([string](Invoke-CheckoutGit branch --show-current), [StringComparison]::Ordinal) -or
        (Invoke-CheckoutGit rev-parse HEAD) -cne $ExpectedCommit) {
        throw 'The issue checkout changed. Inspect it before publishing.'
    }
}

function Get-HandoffDigest($Pending) {
    # Persist the selected fields separately so a later Prepare can tell a
    # replacement from a legacy journal. The commit ID is pinned after commit.
    $fields = [ordered]@{
        branch = $Pending.branch
        parent = $Pending.parent
        tree = $Pending.tree
        files = @($Pending.files)
        title = $Pending.title
        body = $Pending.body
    }
    # Keep the digest of pre-upgrade journals intact.
    if ($Pending -is [hashtable] -or $null -ne $Pending.PSObject.Properties['base']) {
        $fields.repository = $Pending.repository
        $fields.base = $Pending.base
    }
    $json = $fields | ConvertTo-Json -Compress
    $sha = [Security.Cryptography.SHA256]::Create()
    try {
        [BitConverter]::ToString($sha.ComputeHash($utf8.GetBytes($json))).Replace('-', '')
    } finally {
        $sha.Dispose()
    }
}

function Confirm-PendingHandoff($Pending, [string] $Commit) {
    # Persist the pin first. If the journal update is interrupted, the same
    # commit can finish it. A different tip must not be pinned or rolled back.
    $digest = Get-HandoffDigest $Pending
    $hasGuard = Test-Path -LiteralPath $guardFile
    # In-memory requests and new journals require their guard even before
    # the commit ID has been recorded. Only older journals can lack one.
    $marked = $Pending -is [hashtable] -or $null -ne $Pending.PSObject.Properties['guarded']
    if ($hasGuard) {
        if ((Get-Item -LiteralPath $guardFile -Force).Attributes -band [IO.FileAttributes]::ReparsePoint) {
            throw 'Unexpected publication guard link.'
        }
        $guard = Read-PublicationText $guardFile
        if ($guard.StartsWith("$digest ", [StringComparison]::Ordinal)) {
            if (-not $Commit -or -not $guard.Equals("$digest $Commit", [StringComparison]::Ordinal)) {
                throw 'The pending commit changed. Restore the original tip before retrying.'
            }
            return $guard
        }
        if (($marked -and $null -ne $Pending.PSObject.Properties['commit']) -or
            -not $guard.Equals($digest, [StringComparison]::Ordinal)) {
            throw 'The pending journal changed. Restore the original handoff before retrying.'
        }
    } elseif ($marked) {
        throw 'Missing publication guard. Restore it with the original journal.'
    }
    if ($Commit) {
        Write-PublicationFile $guardFile "$digest $Commit" -CreateOnly:(-not $hasGuard)
        return "$digest $Commit"
    }
    if ($hasGuard) { return $digest }
    return ''
}

function Assert-PendingJournal([string] $Expected, [string] $Guard) {
    # A slow Git or GitHub request can outlive the journal it started with.
    # Do not publish, roll back or consume a different handoff.
    if (-not [IO.File]::Exists($pendingFile) -or
        ((Get-Item -LiteralPath $pendingFile -Force).Attributes -band [IO.FileAttributes]::ReparsePoint) -or
        -not $Expected.Equals((Read-PublicationText $pendingFile), [StringComparison]::Ordinal)) {
        throw 'The pending journal changed. Inspect it before publishing.'
    }
    # Recheck both parts of the handoff after blocking calls. Never create
    # a missing guard or repin a replacement while verifying ownership.
    if ($PSBoundParameters.ContainsKey('Guard')) {
        $exists = Test-Path -LiteralPath $guardFile
        if ($exists -ne ($Guard.Length -gt 0) -or ($exists -and (
            ((Get-Item -LiteralPath $guardFile -Force).Attributes -band [IO.FileAttributes]::ReparsePoint) -or
            -not $Guard.Equals((Read-PublicationText $guardFile), [StringComparison]::Ordinal)))) {
            throw 'The pending guard changed. Restore the original handoff before retrying.'
        }
    }
}

function Clear-UncommittedPublication($Pending, [string] $Journal) {
    Assert-PendingJournal $Journal
    $guard = Confirm-PendingHandoff $Pending
    # A failing commit hook may itself have staged edits. Preserve those and
    # the journal for inspection, just as on recovery from an interrupted commit.
    $index = Invoke-CheckoutGit write-tree
    if ($index -eq $Pending.tree) {
        Assert-PublicationPaths $Pending
        Assert-PublicationCheckout $Pending.branch $Pending.parent
        Assert-PendingJournal $Journal $guard
        # A two-tree merge compares index entries under Git's index lock.
        # Ignore the working tree and never replace a newly staged version.
        Invoke-CheckoutGit read-tree -i -m $Pending.tree $Pending.parent
        if ((Invoke-CheckoutGit write-tree) -ne (Invoke-CheckoutGit rev-parse 'HEAD^{tree}')) {
            throw 'The staged files changed. Inspect the index before retrying.'
        }
    } elseif ($index -ne (Invoke-CheckoutGit rev-parse 'HEAD^{tree}')) {
        throw 'The staged files changed. Inspect the index before retrying.'
    }
    Assert-PublicationCheckout $Pending.branch $Pending.parent
    Assert-PendingJournal $Journal $guard
    [IO.File]::Delete($pendingFile)
    [IO.File]::Delete($guardFile)
}

function Assert-PendingFields($Pending) {
    # Legacy journals have no guard. Check field types before PowerShell can
    # coerce an array into text or pass its elements as multiple Git arguments.
    if ($Pending -isnot [pscustomobject] -or $Pending.branch -isnot [string] -or
        -not $branch.Equals($Pending.branch, [StringComparison]::Ordinal)) {
        throw 'Invalid pending branch. Inspect it before publishing.'
    }
    if ($null -eq $Pending.PSObject.Properties['base'] -and $null -eq $Pending.PSObject.Properties['repository']) {
        # Older publishers only targeted main.
        if ($baseBranch -cne 'main') { throw 'Legacy publication requires main.' }
    } elseif ($Pending.repository -isnot [string] -or $Pending.base -isnot [string] -or
        -not $repository.Equals($Pending.repository, [StringComparison]::OrdinalIgnoreCase) -or
        -not $baseBranch.Equals($Pending.base, [StringComparison]::Ordinal)) {
        throw 'Pending publication targets a different repository or base branch.'
    }
    foreach ($oid in $Pending.parent, $Pending.tree) {
        if ($oid -isnot [string] -or $oid -cnotmatch '\A[0-9a-f]{40}(?:[0-9a-f]{24})?\z') {
            throw 'Invalid pending Git object ID.'
        }
    }
    if ($Pending.files -isnot [array] -or $Pending.files.Count -eq 0 -or
        $Pending.body -isnot [string] -or [string]::IsNullOrWhiteSpace($Pending.body)) {
        throw 'Invalid pending publication details.'
    }
    foreach ($path in $Pending.files) {
        if ($path -isnot [string] -or [string]::IsNullOrEmpty($path)) { throw 'Invalid pending path.' }
    }
    Assert-PublicationTitle $Pending.title
}

function Publish-PendingCommit([string] $ExpectedJournal) {
    # The journal is written before commit. Retry only the exact reviewed tree.
    if ((Get-Item -LiteralPath $pendingFile -Force).Attributes -band [IO.FileAttributes]::ReparsePoint) {
        throw 'Unexpected journal link.'
    }
    $journal = Read-PublicationText $pendingFile
    # Fresh publication must continue the exact handoff selected before
    # commit, even if a hook edited only the title or body.
    if ($PSBoundParameters.ContainsKey('ExpectedJournal') -and
        -not $ExpectedJournal.Equals($journal, [StringComparison]::Ordinal)) {
        throw 'The pending journal changed during commit.'
    }
    $pending = ConvertFrom-PublicationJson $journal
    Assert-PendingFields $pending
    $commit = Invoke-CheckoutGit rev-parse HEAD
    $recorded = $pending.PSObject.Properties['commit']
    if ($null -ne $recorded -and ($recorded.Value -isnot [string] -or
        -not $commit.Equals($recorded.Value, [StringComparison]::Ordinal))) {
        throw 'The pending commit changed. Inspect it before publishing.'
    }
    if ($commit -eq $pending.parent) {
        Clear-UncommittedPublication $pending $journal
        return
    }
    # A merge can have the expected first parent and tree while introducing
    # unrelated history. The host only creates single-parent commits.
    if ((Invoke-CheckoutGit rev-list --parents -n 1 $commit) -cne "$commit $($pending.parent)" -or
        (Invoke-CheckoutGit rev-parse "$commit^{tree}") -ne $pending.tree -or
        -not $pending.branch.Equals([string](Invoke-CheckoutGit branch --show-current), [StringComparison]::Ordinal)) {
        throw 'The pending commit changed. Inspect it before publishing.'
    }
    Assert-PublicationPaths $pending
    Assert-PendingJournal $journal
    $guard = Confirm-PendingHandoff $pending $commit
    $needsMarker = $null -eq $pending.PSObject.Properties['guarded']
    if ($null -eq $recorded -or $needsMarker) {
        # Record both fields in one atomic replacement, including on upgrade.
        if ($null -eq $recorded) { $pending | Add-Member -NotePropertyName commit -NotePropertyValue $commit }
        if ($needsMarker) { $pending | Add-Member -NotePropertyName guarded -NotePropertyValue $true }
        Assert-PendingJournal $journal $guard
        $journal = $pending | ConvertTo-Json
        Write-PublicationFile $pendingFile $journal
    }
    # Only the fresh commit has a verified tree from this hook invocation.
    if ($verifySymphony -and -not $PSBoundParameters.ContainsKey('ExpectedJournal')) {
        Assert-CurrentWorkflow
        & "$PSScriptRoot/Test-SymphonyPublication.ps1" -Checkout $checkout -Tree $pending.tree -Parent $pending.parent
        Assert-CurrentWorkflow
        Assert-PublicationCheckout $branch $commit
        Assert-PendingJournal $journal $guard
    }
    # Refuse to update a branch whose pull request was already closed.
    $null = Get-OpenPullRequest
    # Both the PR lookup and push can block. Verify eligibility just before
    # each write, including when Prepare resumes a pending publication.
    Assert-PublicationEligible
    Assert-PublicationCheckout $branch $commit
    Assert-PendingJournal $journal $guard
    Assert-PublicationOrigin
    Assert-CurrentWorkflow
    Invoke-CheckoutGit push origin "${commit}:refs/heads/$branch"
    # The push may have outlasted the PR. Discover a concurrent creation too.
    $open = Get-OpenPullRequest
    if ($open) {
        $url = $open.url
    } else {
        Assert-PublicationEligible
        Assert-PublishedTip $commit
        # The remote ref read can block. Refresh routing before creating a
        # body file and keep its verified bytes read-only until gh exits.
        Assert-PublicationEligible
        Write-PublicationFile $bodyFile $pending.body -CreateOnly
        $reader = $null
        try {
            $reader = [IO.File]::OpenRead($bodyFile)
            if (-not $pending.body.Equals((Read-PublicationText $bodyFile), [StringComparison]::Ordinal)) {
                throw 'The PR body changed before publication.'
            }
            Assert-PublicationCheckout $branch $commit
            Assert-PendingJournal $journal $guard
            Assert-CurrentWorkflow
            $url = Invoke-IssueGitHub pr create --repo $repo --base $baseBranch --head $branch --draft --title $pending.title --body-file $bodyFile
        } finally {
            if ($reader) { $reader.Dispose() }
            [IO.File]::Delete($bodyFile)
        }
    }
    if ($url -notmatch ('^https://' + [regex]::Escape($repo) + '/pull/[0-9]+$')) {
        throw 'No pull request URL returned.'
    }
    # PR creation and branch changes are separate GitHub operations. Do not
    # consume the journal if the tip moved while the request was in flight.
    Assert-PublishedTip $commit
    Assert-PublicationCheckout $branch $commit
    Assert-PendingJournal $journal $guard
    Write-PublicationFile $resultFile $url
    Assert-PendingJournal $journal $guard
    [IO.File]::Delete($pendingFile)
    [IO.File]::Delete($guardFile)
    Write-Output $url
}

function Invoke-PublicationStage {
    if ($Stage -eq 'Prepare' -or $env:SYMPHONY_RUN_SUCCEEDED -cne '1') {
        # after_run also fires after cancellation, failed turns and failed tracker refreshes.
        # A worker may have written its request before the failure became visible.
        # Revoke both halves independently, before any other cleanup. A
        # reader blocking one delete must not leave a usable cancelled pair.
        try {
            [IO.File]::Delete($attemptFile)
        } finally {
            [IO.File]::Delete($requestFile)
        }
        if ($Stage -eq 'Publish') { return }
    }
    # Under the exclusive checkout lease, clear a body left by a terminated
    # publisher even if recovery finds an open PR and skips creation.
    [IO.File]::Delete($bodyFile)
    Assert-PublicationOrigin
    # Git records the cloned default branch here. Never infer it from the
    # current branch, which is normally the issue branch on subsequent runs.
    $baseRef = Invoke-CheckoutGit symbolic-ref refs/remotes/origin/HEAD
    if ($baseRef -isnot [string] -or $baseRef -cnotmatch '\Arefs/remotes/origin/(.+)\z') {
        throw 'Expected a default branch under origin.'
    }
    $baseBranch = $Matches[1]
    if ($baseBranch -match "^codex/issue-$number(-[a-zA-Z0-9._-]+)?$") {
        throw 'The default branch cannot be the issue branch.'
    }
    $current = Invoke-CheckoutGit branch --show-current
    if ($current -cmatch "^codex/issue-$number(-[a-zA-Z0-9._-]+)?$") {
        $branch = $current
    } elseif ($Stage -eq 'Prepare' -and $current -ceq $baseBranch) {
        if (Invoke-CheckoutGit branch --list $branch) {
            Invoke-CheckoutGit switch $branch
        } elseif (Invoke-CheckoutGit branch --remotes --list "origin/$branch") {
            Invoke-CheckoutGit switch --track "origin/$branch"
        } else {
            Invoke-CheckoutGit switch -c $branch
        }
    } else {
        throw 'Expected the issue branch.'
    }
    Invoke-CheckoutGit status --short
    # Bind the worker's opaque token to its target even if origin/HEAD
    # changes to another branch at the same commit during the turn.
    $target = [Convert]::ToBase64String($utf8.GetBytes($repository.ToLowerInvariant() + ':' + $baseBranch))
    if ($Stage -eq 'Prepare') {
        # A terminated hook may have skipped its finally block, even before journaling.
        if ($verifySymphony) {
            & "$PSScriptRoot/Test-SymphonyPublication.ps1" -Checkout $checkout -CleanupOnly
        }
        if (Test-Path -LiteralPath $pendingFile) {
            Publish-PendingCommit
        } else {
            # Recovery may have stopped between deleting the two files.
            [IO.File]::Delete($guardFile)
        }
        $attempt = [guid]::NewGuid().ToString('N') + "-$target-$branch-" + (Invoke-CheckoutGit rev-parse HEAD)
        Write-PublicationFile $attemptFile $attempt
        return
    }

    # Consume the handoff once. A failed push or PR creation resumes from the journal.
    if (-not (Test-Path -LiteralPath $attemptFile)) { return }
    $attempt = [IO.File]::ReadAllText($attemptFile)
    [IO.File]::Delete($attemptFile)
    if (-not (Test-Path -LiteralPath $requestFile)) { return }
    if ((Get-Item -LiteralPath $requestFile -Force).Attributes -band [IO.FileAttributes]::ReparsePoint) {
        throw 'Unexpected publication request link.'
    }
    try {
        $request = ConvertFrom-PublicationJson (Read-PublicationText $requestFile)
    } finally {
        [IO.File]::Delete($requestFile)
    }
    $parent = Invoke-CheckoutGit rev-parse HEAD
    # Attempt IDs are opaque. Linguistic comparison ignores some Unicode characters.
    if ($request.attempt -isnot [string] -or
        -not $attempt.Equals($request.attempt, [StringComparison]::Ordinal) -or
        -not $attempt.EndsWith("-$target-$branch-$parent", [StringComparison]::Ordinal)) {
        throw 'Stale publication request.'
    }
    foreach ($value in $request.title, $request.summary, $request.tests) {
        if ($value -isnot [string] -or [string]::IsNullOrWhiteSpace($value)) { throw 'Missing publication details.' }
    }
    Assert-PublicationTitle $request.title
    $review = "Remove the ``symphony`` label from #$number to pause further runs during review."
    if ($null -ne $request.PSObject.Properties['review']) {
        if ($request.review -isnot [string] -or [string]::IsNullOrWhiteSpace($request.review)) {
            throw 'Invalid review information.'
        }
        $review = "$($request.review)`n`n$review"
    }
    if ($request.files -isnot [array]) { throw 'Expected a list of files.' }
    $paths = @($request.files)
    if ($paths.Count -eq 0) { return }
    foreach ($path in $paths) {
        if ($path -isnot [string] -or $path -match '[:\\\x00-\x1f"]|(^|/)(\.{1,2}|\.git|)(/|$)' -or
            (Test-Path -LiteralPath (Join-Path $checkout $path) -PathType Container)) {
            throw 'Expected explicit repository-relative file paths.'
        }
        # A missing directory would otherwise stage every deletion below it.
        if (-not (Test-Path -LiteralPath (Join-Path $checkout $path)) -and
            (Invoke-CheckoutGit cat-file -t "HEAD:$path") -ne 'blob') {
            throw 'A deletion must name one tracked file.'
        }
    }
    $originalTree = Invoke-CheckoutGit rev-parse 'HEAD^{tree}'
    if ((Invoke-CheckoutGit write-tree) -ne $originalTree) { throw 'Review pre-existing staged changes first.' }
    if (Invoke-CheckoutGit branch --remotes --list "origin/$branch") { $baseRef = "refs/remotes/origin/$branch" }
    if ((Invoke-CheckoutGit rev-parse $baseRef) -ne $parent) { throw 'Review local-only commits before publishing.' }
    $tree = Get-PublicationTree
    if ($tree -eq $originalTree) { return }
    $pending = @{
        guarded = $true
        repository = $repository
        base = $baseBranch
        parent = $parent
        branch = $branch
        tree = $tree
        files = $paths
        title = $request.title
        body = "Closes #$number.`n`n$($request.summary)`n`n## Review`n`n$review`n`n## Verification`n`n$($request.tests)`n"
    }
    Assert-PublicationPaths $pending
    Assert-CurrentWorkflow
    # Test the selected tree before writing a journal or changing the real index.
    if ($verifySymphony) {
        & "$PSScriptRoot/Test-SymphonyPublication.ps1" -Checkout $checkout -Tree $tree -Parent $parent
        $pending.body += "`nHost build and Windows unit and integration suites passed using the host's test scripts and fixtures.`n"
    }
    Assert-CurrentWorkflow
    # Filters can run for the duration of candidate construction. Verify both
    # the symbolic branch and the expected parent before touching the real index.
    Assert-PublicationCheckout $branch $parent
    $journal = $pending | ConvertTo-Json
    # Under the checkout lease, create the guard first. An interruption
    # leaves an orphan guard that Prepare can clear, never a legacy journal.
    if (Test-Path -LiteralPath $pendingFile) { throw 'A publication is already pending.' }
    $guard = Get-HandoffDigest $pending
    Write-PublicationFile $guardFile $guard -CreateOnly
    Write-PublicationFile $pendingFile $journal -CreateOnly
    try {
        # Updating the real index is conditional on the old entries still matching.
        # A concurrent staging change must not be overwritten by this handoff.
        Invoke-CheckoutGit read-tree -i -m $originalTree $tree
        if ((Invoke-CheckoutGit write-tree) -ne $tree) { throw 'The index changed during publication.' }
        Assert-PublicationCheckout $branch $parent
        Assert-PendingJournal $journal $guard
        Invoke-CheckoutGit commit -m "$($pending.title) (#$number)"
    } catch {
        if ((Invoke-CheckoutGit branch --show-current) -ceq $branch -and
            (Invoke-CheckoutGit rev-parse HEAD) -ceq $parent) {
            Clear-UncommittedPublication $pending $journal
        }
        throw
    }
    Publish-PendingCommit -ExpectedJournal $journal
}

# The scheduler owns a workspace in one process. A separate runner or a
# manual retry must not consume its handoff while GitHub is still responding.
# Ownership follows the open handle, so a failed process leaves no stale lock.
$lockPath = Join-Path $metadata 'symphony-publication.lock'
if ((Test-Path -LiteralPath $lockPath) -and
    ((Get-Item -LiteralPath $lockPath -Force).Attributes -band [IO.FileAttributes]::ReparsePoint)) {
    throw 'Unexpected publication lock link.'
}
try {
    $lease = [IO.File]::Open($lockPath, [IO.FileMode]::OpenOrCreate, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None)
} catch [IO.IOException] {
    if (($_.Exception.GetBaseException().HResult -band 0xffff) -in 32, 33) {
        throw 'Publication already in progress. Retry when the other hook exits.'
    }
    throw
}
try {
    Invoke-PublicationStage
} finally {
    $lease.Dispose()
}
