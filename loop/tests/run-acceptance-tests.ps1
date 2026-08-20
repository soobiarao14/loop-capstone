<#
loop-capstone acceptance tests (run BEFORE enabling the real heartbeat)

Deterministic tests that never touch GitHub and never touch the real main
branch working tree. They run the real pipeline logic against throwaway local
bare-remote clones under loop/tests/tmp/ (gitignored).

A good documentation fix  -> maker succeeds, reviewer PASS, PR allowed
B bad documentation fix   -> reviewer FAIL, no PR
C repeated failure        -> NEEDS HUMAN
D budget exceeded         -> loop stops safely
E existing item in spine  -> not processed as NEW
F main branch protection  -> maker cannot modify main
G gh connector            -> pr create never receives --json; number/url via pr view

Exit code 0 => all PASS, otherwise the number of failing tests floor.
#>
param([switch]$KeepArtifacts)

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot '..\lib\load.ps1')
. (Join-Path $PSScriptRoot '..\lib\testsupport.ps1')
Set-ProcessPath
$null = Initialize-Config
$RealRoot = $global:LoopRepoRoot
$git = Get-GitPath
$tmpBase = Join-Path (Join-Path (Join-Path $RealRoot 'loop') 'tests') 'tmp'

$failCount = 0
$passCount = 0

function Register-Test {
    param([string]$Name, [scriptblock]$Action)
    try {
        & $Action
        $script:passCount++
        Write-Host "PASS: $Name" -ForegroundColor Green
    } catch {
        $script:failCount++
        Write-Host "FAIL: $Name :: $($_.Exception.Message)" -ForegroundColor Red
    }
}

function Assert {
    param($Cond, [string]$Msg)
    if (-not $Cond) { throw "assert failed: $Msg" }
}

function Assert-Equal {
    param([object]$Actual, [object]$Expected, [string]$Msg)
    if ("$Actual" -ne "$Expected") { throw "assert failed: $Msg (got '$Actual', expected '$Expected')" }
}

function Get-ChildRunLog {
    param([string]$CloneRoot)
    $logs = Join-Path $CloneRoot 'loop\logs'
    if (-not (Test-Path -LiteralPath $logs)) { return $null }
    return (Get-ChildItem -LiteralPath $logs -Filter '*.log' | Sort-Object Name -Descending | Select-Object -First 1).FullName
}

function Get-CloneMemory {
    param([string]$CloneRoot)
    $spine = Join-Path $CloneRoot 'progress.md'
    if (-not (Read-Spine $spine)) { Initialize-Spine $spine }
    return (Get-SpineMemory)
}

Write-Host '=== loop-capstone acceptance tests ===' -ForegroundColor Cyan

# ---------------------------------------------------------------------------
Register-Test 'A: good documentation fix -> maker PASS -> reviewer PASS -> PR allowed' {
    $bare = Reset-TestDoubleOrigin $RealRoot
    $clone = New-TestClone $bare 'test-a'
    $env:LOOP_CONNECTOR_MODE = 'testdouble'

    $sweep = Invoke-FreshnessSweep $clone $null
    Assert ($sweep.candidates.Count -gt 0) 'no candidates in clone'
    $candidate = $sweep.candidates[0]

    $slug = New-SafeSlug (($candidate.file -replace '[/\\:]', '-') + '-id' + $candidate.id.Substring(0, 8))
    $wt = New-IsolatedWorktree $clone 'test-a-r1' $slug
    $maker = Invoke-Maker -Candidate $candidate -Worktree $wt.Worktree -RepoRoot $clone -RunId 'test-a-r1' -SkillPath (Join-Path $clone 'skill\docs-freshness.md') -MakerRulesPath (Join-Path $clone 'loop\agents\maker-rules.txt') -BaseSha $wt.BaseSha
    Assert-Equal $maker.status 'ok' 'maker should succeed on a good fix'
    Assert ($maker.sha) 'maker must report a commit SHA'

    $checker = Invoke-Checker -Candidate $candidate -Worktree $wt.Worktree -RepoRoot $clone -BaseSha $wt.BaseSha -RunId 'test-a-r1' -SkillPath (Join-Path $clone 'skill\docs-freshness.md') -CheckerRulesPath (Join-Path $clone 'loop\agents\checker-rules.txt') -MakerSkillHash $maker.skill_hash
    Assert-Equal $checker.verdict 'PASS' 'independent reviewer must PASS a good fix'

    $conn = Invoke-Connector -Candidate $candidate -Verdict $checker.verdict -Branch $wt.Branch -Sha $maker.sha -RepoRoot $clone -RunId 'test-a-r1' -Mode 'testdouble'
    Assert-Equal $conn.status 'pr_created' 'PR allowed and created after reviewer PASS'
    $headRef = Invoke-Captured $git @('-C', $bare, 'rev-parse', '--verify', "refs/pull/$($conn.number)/head")
    Assert-Equal $headRef.ExitCode 0 'pull-request ref must exist in the test double'

    $mainSha = ((Invoke-Captured $git @('-C', $clone, 'rev-parse', 'main')).StdOut).Trim()
    Assert-Equal $mainSha $wt.BaseSha 'main must be untouched by the isolated maker'
}

# ---------------------------------------------------------------------------
Register-Test 'B: bad documentation fix -> reviewer FAIL -> NO PR' {
    $bare = Reset-TestDoubleOrigin $RealRoot
    $clone = New-TestClone $bare 'test-b'
    $env:LOOP_CONNECTOR_MODE = 'testdouble'

    $sweep = Invoke-FreshnessSweep $clone $null
    $candidate = $sweep.candidates[0]

    $beforeRefs = (Invoke-Captured $git @('-C', $bare, 'for-each-ref', '--format=%(refname)', 'refs/pull/*/head')).StdOut.Trim()

    $slug = New-SafeSlug (($candidate.file -replace '[/\\:]', '-') + '-id' + $candidate.id.Substring(0, 8))
    $wt = New-IsolatedWorktree $clone 'test-b-r1' $slug
    $maker = Invoke-Maker -Candidate $candidate -Worktree $wt.Worktree -RepoRoot $clone -RunId 'test-b-r1' -SkillPath (Join-Path $clone 'skill\docs-freshness.md') -MakerRulesPath (Join-Path $clone 'loop\agents\maker-rules.txt') -BaseSha $wt.BaseSha -ForceBadFix
    Assert-Equal $maker.status 'ok' 'maker has applied the (deliberately bad) change'
    Assert-Equal $maker.replacement ($candidate.expected + '.bad') 'bad fix injected for this test'

    $checker = Invoke-Checker -Candidate $candidate -Worktree $wt.Worktree -RepoRoot $clone -BaseSha $wt.BaseSha -RunId 'test-b-r1' -SkillPath (Join-Path $clone 'skill\docs-freshness.md') -CheckerRulesPath (Join-Path $clone 'loop\agents\checker-rules.txt') -MakerSkillHash $maker.skill_hash
    Assert-Equal $checker.verdict 'FAIL' 'independent reviewer must FAIL a bad fix'

    $conn = Invoke-Connector -Candidate $candidate -Verdict $checker.verdict -Branch $wt.Branch -Sha $maker.sha -RepoRoot $clone -RunId 'test-b-r1' -Mode 'testdouble'
    Assert-Equal $conn.status 'refused' 'connector must refuse on FAIL verdict'

    $afterRefs = (Invoke-Captured $git @('-C', $bare, 'for-each-ref', '--format=%(refname)', 'refs/pull/*/head')).StdOut.Trim()
    Assert-Equal $afterRefs $beforeRefs 'no PR ref may be created on a FAIL verdict'
}

# ---------------------------------------------------------------------------
Register-Test 'C: repeated failure -> NEEDS HUMAN' {
    $bare = Reset-TestDoubleOrigin $RealRoot
    $clone = New-TestClone $bare 'test-c'
    Set-TestForceBadFix $true

    $run1 = Invoke-LoopInClone $clone @('-ConnectorMode', 'testdouble', '-MaxCandidates', '2')
    Assert-Equal $run1.ExitCode 0 'first run with forced-bad-fix should end with exit 0 (failures below limit)'
    $mem1 = Get-CloneMemory $clone
    Assert ($mem1.consecutive_failures -ge 2) "expected consecutive failures >= 2 after run1, got $($mem1.consecutive_failures)"

    $run2 = Invoke-LoopInClone $clone @('-ConnectorMode', 'testdouble', '-MaxCandidates', '2')
    Assert-Equal $run2.ExitCode 2 'second run must trigger NEEDS HUMAN and exit 2'
    $mem2 = Get-CloneMemory $clone
    Assert ($mem2.needs_human) 'spine must carry the NEEDS HUMAN flag'
    Assert ($mem2.needs_human_reason) 'NEEDS HUMAN must carry a reason'
    Assert ($mem2.consecutive_failures -ge 3) "consecutive failures must reach the limit, got $($mem2.consecutive_failures)"

    # A later run halts while the flag is set
    $run3 = Invoke-LoopInClone $clone @('-ConnectorMode', 'testdouble')
    Assert-Equal $run3.ExitCode 2 'loop must halt while NEEDS HUMAN is set'
    Set-TestForceBadFix $false
}

# ---------------------------------------------------------------------------
Register-Test 'D: budget exceeded -> loop stops safely' {
    $bare = Reset-TestDoubleOrigin $RealRoot
    $clone = New-TestClone $bare 'test-d'
    $env:LOOP_MAX_TOTAL_WORK = '1'
    $env:LOOP_MAX_CANDIDATES = '5'

    $run = Invoke-LoopInClone $clone @('-ConnectorMode', 'testdouble')
    Assert-Equal $run.ExitCode 0 'budget-stop must be a clean, safe exit'
    $summary = Get-TestSummary $run.StdOut
    Assert ($null -ne $summary) 'RUN_SUMMARY missing from run output'
    Assert-Equal ([int]$summary.candidates_processed) 0 'no candidates may be processed beyond the budget'

    $log = Get-ChildRunLog $clone
    Assert ($log) 'run log must exist'
    $logText = Get-Content -LiteralPath $log -Raw
    Assert ($logText -match 'budget exceeded') 'run log must record the budget stop'

    $lock = Join-Path $clone 'loop\.loop.lock'
    Assert (-not (Test-Path -LiteralPath $lock)) 'heartbeat lock must be released'
    Remove-Item Env:LOOP_MAX_TOTAL_WORK -ErrorAction SilentlyContinue
    Remove-Item Env:LOOP_MAX_CANDIDATES -ErrorAction SilentlyContinue
}

# ---------------------------------------------------------------------------
Register-Test 'E: known item in progress.md -> not processed as NEW' {
    $bare = Reset-TestDoubleOrigin $RealRoot
    $clone = New-TestClone $bare 'test-e'

    $sweep1 = Invoke-FreshnessSweep $clone $null
    Assert ($sweep1.candidates.Count -gt 0) 'expected candidates'
    $knownId = $sweep1.candidates[0].id

    $spine = Join-Path $clone 'progress.md'
    if (-not (Read-Spine $spine)) { Initialize-Spine $spine }
    $mem = Get-SpineMemory
    Add-SpineClaimRecord $mem ([ordered]@{ id = $knownId; file = 'X'; line = 0; claim_type = 'unit'; state = 'fixed'; run_id = 'seed'; pr = $null; when = (Get-IsoNow) })
    Write-Spine $spine

    $sweep2 = Invoke-FreshnessSweep $clone $mem
    foreach ($c in $sweep2.candidates) {
        if ($c.id -eq $knownId) { throw 'a seed claim was reprocessed as NEW' }
    }
    Assert $true 'known claim excluded from NEW candidates'
}

# ---------------------------------------------------------------------------
Register-Test 'F: main branch protection - maker cannot modify main' {
    $bare = Reset-TestDoubleOrigin $RealRoot
    $clone = New-TestClone $bare 'test-f'

    $sweep = Invoke-FreshnessSweep $clone $null
    $candidate = $sweep.candidates[0]

    # 1. running the maker with the primary tree as worktree must refuse
    $guard = Invoke-Maker -Candidate $candidate -Worktree $clone -RepoRoot $clone -RunId 'test-f-r1' -SkillPath (Join-Path $clone 'skill\docs-freshness.md') -MakerRulesPath (Join-Path $clone 'loop\agents\maker-rules.txt')
    Assert-Equal $guard.status 'fail' 'maker must refuse to run in the primary tree'
    Assert ($guard.error -match 'isolated') "failure reason must mention isolation, got '$($guard.error)'"

    # 2. a properly isolated maker leaves main untouched
    $mainBefore = ((Invoke-Captured $git @('-C', $clone, 'rev-parse', 'main')).StdOut).Trim()
    $slug = New-SafeSlug (($candidate.file -replace '[/\\:]', '-') + '-id' + $candidate.id.Substring(0, 8))
    $wt = New-IsolatedWorktree $clone 'test-f-r2' $slug
    $maker = Invoke-Maker -Candidate $candidate -Worktree $wt.Worktree -RepoRoot $clone -RunId 'test-f-r2' -SkillPath (Join-Path $clone 'skill\docs-freshness.md') -MakerRulesPath (Join-Path $clone 'loop\agents\maker-rules.txt') -BaseSha $wt.BaseSha
    Assert-Equal $maker.status 'ok' 'isolated maker succeeded'
    $mainAfter = ((Invoke-Captured $git @('-C', $clone, 'rev-parse', 'main')).StdOut).Trim()
    Assert-Equal $mainAfter $mainBefore 'main SHA must be identical before/after an isolated maker run'
    $current = ((Invoke-Captured $git @('-C', $clone, 'rev-parse', '--abbrev-ref', 'HEAD')).StdOut).Trim()
    Assert-Equal $current 'main' 'primary working tree still on main'
    $branchList = (Invoke-Captured $git @('-C', $clone, 'branch', '--list', 'loop/*')).StdOut
    Assert ($branchList -match 'loop/test-f-r2') 'maker branch must exist'
}

# ---------------------------------------------------------------------------
Register-Test 'G: gh connector - pr create never receives --json; number/url read back via pr view' {
    $bare = Reset-TestDoubleOrigin $RealRoot
    $clone = New-TestClone $bare 'test-g'
    # Point origin at a github-like URL so Get-OwnerRepo parses it. The git
    # push and every gh call are intercepted by the stub below, so nothing
    # touches GitHub.
    [void](Invoke-Captured $git @('-C', $clone, 'remote', 'set-url', 'origin', 'https://github.com/soobiarao14/loop-capstone.git'))

    $origInvoke = (Get-Item function:Invoke-Captured).ScriptBlock
    $script:ghCalls = New-Object System.Collections.ArrayList
    function global:Invoke-Captured {
        param([string]$FilePath, [string[]]$Arguments, [string]$WorkingDir)
        if ($FilePath -match 'gh\.exe$') {
            [void]$script:ghCalls.Add([pscustomobject]@{ exe = $FilePath; args = @($Arguments) })
            $joined = $Arguments -join ' '
            if ($joined -match '\bpr\s+create\b') {
                return [pscustomobject]@{ ExitCode = 0; StdOut = 'created pull request'; StdErr = '' }
            }
            if ($joined -match '\bpr\s+view\b') {
                return [pscustomobject]@{ ExitCode = 0; StdOut = '{"number":741,"url":"https://github.com/soobiarao14/loop-capstone/pull/741"}'; StdErr = '' }
            }
            return [pscustomobject]@{ ExitCode = 0; StdOut = 'logged in to github.com'; StdErr = '' }
        }
        if ($FilePath -match 'git\.exe$' -and ($Arguments -contains 'push')) {
            return [pscustomobject]@{ ExitCode = 0; StdOut = ''; StdErr = '' }
        }
        return & $origInvoke -FilePath $FilePath -Arguments $Arguments -WorkingDir $WorkingDir
    }

    try {
        $candidate = [pscustomobject]@{ id = 'abc123def456'; file = 'docs\guide\README.md'; line = 17; claim_type = 'file_ref'; found = 'app/src/server_old.py'; expected = 'app/src/server.py'; line_text = ''; fixable = $true; note = '' }
        $conn = Invoke-Connector -Candidate $candidate -Verdict 'PASS' -Branch 'loop/test-g-branch' -Sha 'deadbeef' -RepoRoot $clone -RunId 'test-g-r1' -Mode 'gh'
        Assert-Equal $conn.status 'pr_created' 'gh connector must create a PR after reviewer PASS'
        Assert-Equal $conn.number 741 'PR number must come from gh pr view JSON'

        $create = @($script:ghCalls | Where-Object { ($_.args -join ' ') -match '\bpr\s+create\b' })
        Assert ($create.Count -eq 1) 'exactly one gh pr create invocation expected'
        $createArgs = @($create[0].args)
        Assert (-not ($createArgs -contains '--json')) 'gh pr create must never receive --json'
        Assert (-not ($createArgs -contains 'number,url')) 'gh pr create must not receive json fields'

        $view = @($script:ghCalls | Where-Object { ($_.args -join ' ') -match '\bpr\s+view\b' })
        Assert ($view.Count -eq 1) 'exactly one gh pr view invocation expected'
        Assert (@($view[0].args) -contains '--json') 'gh pr view must use --json to read number/url back'

        # FAIL verdict must still be refused by the connector
        $refused = Invoke-Connector -Candidate $candidate -Verdict 'FAIL' -Branch 'loop/test-g-branch' -Sha 'deadbeef' -RepoRoot $clone -RunId 'test-g-r2' -Mode 'gh'
        Assert-Equal $refused.status 'refused' 'connector must refuse a FAIL verdict (gate preserved)'
    } finally {
        if ($origInvoke) { Set-Item -LiteralPath function:global:Invoke-Captured -Value $origInvoke }
    }
}

# ---------------------------------------------------------------------------
Write-Host ''
Write-Host ("RESULT: $passCount passed, $failCount failed") -ForegroundColor $(if ($failCount -eq 0) { 'Green' } else { 'Red' })
if (-not $KeepArtifacts) {
    foreach ($d in (Get-ChildItem -LiteralPath $tmpBase -Directory -ErrorAction SilentlyContinue)) {
        if ($d.Name -like 'test-*' -or $d.Name -like 'demo-*' -or $d.Name -eq 'origin-test-double.git') {
            try { Remove-Item -LiteralPath $d.FullName -Recurse -Force } catch { }
        }
    }
}
if ($failCount -gt 0) { exit $failCount }
exit 0