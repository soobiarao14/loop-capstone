# loop-capstone GitHub connector
# Real GitHub PRs are created with the GitHub CLI (`gh`) against the origin
# remote. A local bare-remote "test double" mode exercises the exact same
# gating logic for tests and the controlled demo -- clearly labeled, never
# presented as a real GitHub event.
#
# HARD RULES
#   - A PR is only ever created when the reviewer verdict is PASS.
#   - auto-merge is always refused.
#   - credentials are never written to logs or files.

function Resolve-ConnectorMode {
    param([string]$Mode, [string]$RepoRoot)
    if ($Mode -eq 'auto' -or -not $Mode) {
        if ($env:LOOP_CONNECTOR_MODE -in @('gh', 'testdouble')) { return $env:LOOP_CONNECTOR_MODE }
        if (Test-Path -LiteralPath (Join-Path (Join-Path $RepoRoot 'loop\tests') 'tmp\.testdouble')) { return 'testdouble' }
        return 'gh'
    }
    return $Mode
}

function Test-ConnectorReady {
    param([string]$Mode, [string]$RepoRoot)
    $reasons = New-Object System.Collections.ArrayList
    if ($Mode -eq 'gh') {
        $gh = Get-GhPath
        if (-not $gh) {
            [void]$reasons.Add('gh executable not found on PATH or known locations')
            return [pscustomobject]@{ ready = $false; detail = ($reasons -join '; ') }
        }
        $auth = Invoke-Captured $gh @('auth', 'status', '--hostname', 'github.com')
        if ($auth.ExitCode -ne 0) {
            [void]$reasons.Add('gh is not authenticated (run: gh auth login)')
        }
        $git = Get-GitPath
        $url = ((Invoke-Captured $git @('-C', $RepoRoot, 'config', '--get', 'remote.origin.url')).StdOut).Trim()
        if (-not $url) { [void]$reasons.Add('no origin remote configured') }
    }
    elseif ($Mode -eq 'testdouble') {
        $bare = Get-TestDoubleRemote $RepoRoot
        if (-not $bare -or -not (Test-Path -LiteralPath $bare)) {
            [void]$reasons.Add('test-double bare remote not found')
        }
    }
    if ($reasons.Count -eq 0) { return [pscustomobject]@{ ready = $true; detail = ($Mode + ' ready') } }
    return [pscustomobject]@{ ready = $false; detail = ($reasons -join '; ') }
}

function Get-TestDoubleRemote {
    param([string]$RepoRoot)
    if ($env:LOOP_TEST_DOUBLE_REMOTE) { return $env:LOOP_TEST_DOUBLE_REMOTE }
    return (Join-Path (Join-Path (Join-Path $RepoRoot 'loop') 'tests') 'tmp\origin-test-double.git')
}

function Get-OwnerRepo {
    param([string]$RepoRoot)
    $git = Get-GitPath
    $url = ((Invoke-Captured $git @('-C', $RepoRoot, 'config', '--get', 'remote.origin.url')).StdOut).Trim()
    if (-not $url) { return $null }
    if ($url -match 'github\.com[:/]([^/]+)/([^/]+?)(\.git)?\s*$') {
        return ($Matches[1] + '/' + $Matches[2])
    }
    return $null
}

function Get-PullNumber {
    param([string]$BareRepo)
    $git = Get-GitPath
    $max = 0
    $refs = (Invoke-Captured $git @('-C', $BareRepo, 'for-each-ref', '--format=%(refname)', 'refs/pull/*/head')).StdOut
    foreach ($r in ($refs.Split("`n") | Where-Object { $_ -match 'refs/pull/(\d+)/head$' })) {
        $n = [int]$Matches[1]
        if ($n -gt $max) { $max = $n }
    }
    return ($max + 1)
}

function Invoke-Connector {
    param(
        [Parameter(Mandatory)][object]$Candidate,
        [Parameter(Mandatory)][string]$Verdict,
        [Parameter(Mandatory)][string]$Branch,
        [Parameter(Mandatory)][string]$Sha,
        [Parameter(Mandatory)][string]$RepoRoot,
        [Parameter(Mandatory)][string]$RunId,
        [string]$Mode = 'auto',
        [string]$PrBase = 'main',
        [string]$MakerEvidence = ''
    )
    if ($Verdict -ne 'PASS') {
        return [pscustomobject]@{ status = 'refused'; reason = 'connector called without reviewer PASS'; mode = $Mode; number = $null; url = $null }
    }
    $git = Get-GitPath
    $mode = Resolve-ConnectorMode $Mode $RepoRoot
    $title = "docs-fresh(loop): fix $($Candidate.claim_type) in $($Candidate.file) (run $RunId)"
    $body = @"
Documentation-freshness loop (loop-capstone).

- run: $RunId
- candidate: $($Candidate.id)
- claim: $($Candidate.claim_type) in `$($Candidate.file)` line $($Candidate.line)
- before: `$($Candidate.found)`
- after:  `$($Candidate.expected)`
- maker commit: `$Sha`
- reviewer verdict: PASS
- created by the unattended heartbeat; needs a human to review and merge.

Generated evidence:
$MakerEvidence
"@
    $body = $body.Trim()

    if ($mode -eq 'gh') {
        $gh = Get-GhPath
        if (-not $gh) { return [pscustomobject]@{ status = 'not_configured'; reason = 'gh executable not found'; mode = $mode } }
        $auth = Invoke-Captured $gh @('auth', 'status', '--hostname', 'github.com')
        if ($auth.ExitCode -ne 0) { return [pscustomobject]@{ status = 'not_configured'; reason = 'gh not authenticated'; mode = $mode } }
        $ownerRepo = Get-OwnerRepo $RepoRoot
        if (-not $ownerRepo) { return [pscustomobject]@{ status = 'not_configured'; reason = 'no origin remote / unable to parse owner and repo'; mode = $mode } }

        $push = Invoke-Captured $git @('-C', $RepoRoot, 'push', 'origin', "$Branch")
        if ($push.ExitCode -ne 0) {
            return [pscustomobject]@{ status = 'error'; reason = "push failed: $($push.StdErr)$($push.StdOut)"; mode = $mode }
        }
        # gh pr create does not support --json (verified against the installed
        # GitHub CLI). The PR is created first, then number/url are read back
        # with gh pr view which DOES support --json.
        $pr = Invoke-Captured $gh @('pr', 'create', '--repo', $ownerRepo, '--base', $PrBase, '--head', $Branch, '--title', $title, '--body', $body)
        if ($pr.ExitCode -ne 0) {
            return [pscustomobject]@{ status = 'error'; reason = "gh pr create failed: $($pr.StdErr)$($pr.StdOut)"; mode = $mode }
        }
        $view = Invoke-Captured $gh @('pr', 'view', $Branch, '--repo', $ownerRepo, '--json', 'number,url')
        if ($view.ExitCode -ne 0) {
            return [pscustomobject]@{ status = 'error'; reason = "gh pr view failed: $($view.StdErr)$($view.StdOut)"; mode = $mode }
        }
        try {
            $json = $view.StdOut | ConvertFrom-Json
            return [pscustomobject]@{ status = 'pr_created'; number = $json.number; url = $json.url; mode = $mode; branch = $Branch; sha = $Sha }
        } catch {
            return [pscustomobject]@{ status = 'error'; reason = "unable to parse gh pr view output: $($view.StdOut)"; mode = $mode }
        }
    }

    if ($mode -eq 'testdouble') {
        $bare = Get-TestDoubleRemote $RepoRoot
        if (-not $bare -or -not (Test-Path -LiteralPath $bare)) {
            return [pscustomobject]@{ status = 'not_configured'; reason = 'test-double bare remote missing'; mode = $mode }
        }
        $push = Invoke-Captured $git @('-C', $RepoRoot, 'push', $bare, "$Branch")
        if ($push.ExitCode -ne 0) {
            return [pscustomobject]@{ status = 'error'; reason = "test-double push failed: $($push.StdErr)$($push.StdOut)"; mode = $mode }
        }
        $number = Get-PullNumber $bare
        [void](Invoke-Captured $git @('-C', $bare, 'update-ref', "refs/pull/$number/head", $Sha))
        [void](Invoke-Captured $git @('-C', $bare, 'update-ref', "refs/pull/$number/merge", $Sha))
        $prsDir = Join-Path $bare 'prs'
        if (-not (Test-Path -LiteralPath $prsDir)) { New-Item -ItemType Directory -Force -Path $prsDir | Out-Null }
        $meta = [ordered]@{
            number = $number
            title  = $title
            body   = $body
            head   = $Branch
            sha    = $Sha
            base   = $PrBase
            mode   = 'testdouble'
            verdict = $Verdict
        } | ConvertTo-Json -Depth 6
        Write-TextFile (Join-Path $prsDir ("$number.json")) $meta
        return [pscustomobject]@{
            status = 'pr_created'
            number = $number
            url    = ("file:///" + ($bare -replace '\\', '/') + "#pull/$number")
            mode   = $mode
            branch = $Branch
            sha    = $Sha
        }
    }

    return [pscustomobject]@{ status = 'not_configured'; reason = "unknown connector mode $mode"; mode = $mode }
}