# loop-capstone independent checker (reviewer)
# The checker does NOT trust the maker. It recomputes the expected value from
# ground truth itself, inspects the real git diff, verifies scope, re-runs the
# checks, and returns exactly PASS or FAIL with numbered reasons.
# A checker that approves everything is itself a failure.

function Get-HunkInfo {
    param([string]$DiffText)
    # Returns first hunk's old/new claim-line positions (exact line of the +/-
    # changes), counts of +/- content lines, and the first minus/plus bodies.
    $result = [pscustomobject]@{ Hunk = $null; OldStart = 0; NewStart = 0; OldClaimLine = 0; NewClaimLine = 0; MinusCount = 0; PlusCount = 0; HunkCount = 0; MinusText = $null; PlusText = $null; Invalid = $true }
    $lines = $DiffText.Split("`n")
    $hunkHeader = $null
    $minus = @()
    $plus = @()
    $inBody = $false
    $hunkCount = 0
    $oldCursor = 0
    $newCursor = 0
    foreach ($l in $lines) {
        if ($l -match '^@@ -(\d+)(?:,(\d+))? \+(\d+)(?:,(\d+))? @@') {
            $result.HunkCount++
            if ($null -eq $hunkHeader) {
                $hunkHeader = $l
                $result.OldStart = [int]$Matches[1]
                $result.NewStart = [int]$Matches[3]
                $oldCursor = $result.OldStart
                $newCursor = $result.NewStart
                $inBody = $true
                $minus = New-Object System.Collections.ArrayList
                $plus = New-Object System.Collections.ArrayList
            } else {
                $inBody = $false
            }
            continue
        }
        if ($inBody) {
            if ($l.StartsWith('-') -and -not $l.StartsWith('---')) {
                if ($minus.Count -eq 0) { $result.OldClaimLine = $oldCursor }
                [void]$minus.Add($l)
                $oldCursor++
            } elseif ($l.StartsWith('+') -and -not $l.StartsWith('+++')) {
                if ($plus.Count -eq 0) { $result.NewClaimLine = $newCursor }
                [void]$plus.Add($l)
                $newCursor++
            } elseif (-not $l.StartsWith('\')) {
                $oldCursor++
                $newCursor++
            }
        }
    }
    if ($hunkHeader) {
        $result.Hunk = $hunkHeader
        $result.MinusCount = $minus.Count
        $result.PlusCount = $plus.Count
        if ($minus.Count -gt 0) { $result.MinusText = $minus[0] }
        if ($plus.Count -gt 0) { $result.PlusText = $plus[0] }
        $result.Invalid = $false
    }
    return $result
}

function Invoke-Checker {
    param(
        [Parameter(Mandatory)][object]$Candidate,
        [Parameter(Mandatory)][string]$Worktree,
        [Parameter(Mandatory)][string]$RepoRoot,
        [Parameter(Mandatory)][string]$BaseSha,
        [Parameter(Mandatory)][string]$RunId,
        [string]$SkillPath,
        [string]$CheckerRulesPath,
        [string]$MakerSkillHash = $null
    )
    $git = Get-GitPath
    $reasons = New-Object System.Collections.ArrayList
    $script:reasonList = $reasons
    $script:reasonVerdict = 'PASS'
    function Fail-Check {
        param([string]$Msg)
        $script:reasonVerdict = 'FAIL'
        [void]$script:reasonList.Add($Msg)
    }

    $headSha = ((Invoke-Captured $git @('-C', $Worktree, 'rev-parse', 'HEAD')).StdOut).Trim()
    if (-not $headSha) { Fail-Check 'could not resolve worktree HEAD' }

    # skill alignment
    if ($MakerSkillHash) {
        $skillHash = Get-HashOfString (Read-TextFile $SkillPath)
        if ($skillHash -ne $MakerSkillHash) { Fail-Check 'skill file used by maker differs from current skill file' }
    }
    [void]$reasons.Add("skill_read=yes")

    # 1. independent recomputation of expected value
    $gt = Get-GroundTruth $Worktree
    $recomputed = $null
    switch ($Candidate.claim_type) {
        'version'  { $recomputed = $gt.version }
        'port'     { $recomputed = $gt.port }
        { $_ -in @('file_ref', 'command') } { $recomputed = Resolve-MissingPythonReference $Candidate.found $gt }
        default    { $recomputed = $Candidate.expected }
    }
    if ($null -eq $recomputed -or "$recomputed" -ne "$($Candidate.expected)") {
        Fail-Check "maker expectation not independently confirmed (recomputed='$recomputed' expected='$($Candidate.expected)')"
    } else {
        [void]$reasons.Add("expected_recomputed=$recomputed")
    }

    # 2. exact diff scope
    $nameOnly = (Invoke-Captured $git @('-C', $Worktree, 'diff', '--name-only', $BaseSha, $headSha)).StdOut.Trim()
    $nameList = @($nameOnly | Where-Object { $_ })
    if ($nameList.Count -ne 1) {
        Fail-Check "diff touches $($nameList.Count) files, expected exactly 1: $nameOnly"
    } elseif ((($nameList[0] -replace '\\', '/') -ine ($Candidate.file -replace '\\', '/'))) {
        Fail-Check "diff touches unexpected file: $($nameList[0]) (expected $($Candidate.file))"
    } else {
        [void]$reasons.Add("files_changed=$($nameList[0])")
    }
    if (-not (Is-Under $Candidate.file 'docs')) { Fail-Check "candidate file is outside docs/ scope" }

    $diffText = (Invoke-Captured $git @('-C', $Worktree, 'diff', '--no-color', $BaseSha, $headSha, '--', $Candidate.file)).StdOut
    $hunk = Get-HunkInfo $diffText
    if ($hunk.Invalid) { Fail-Check 'no parseable diff hunk' }
    if ($hunk.HunkCount -ne 1) { Fail-Check "expected exactly 1 hunk, got $($hunk.HunkCount)" }
    if ($hunk.MinusCount -ne 1 -or $hunk.PlusCount -ne 1) {
        Fail-Check "expected 1 removed + 1 added line, got -$($hunk.MinusCount)/+$($hunk.PlusCount)"
    } else {
        [void]$reasons.Add('one_line_change=yes')
    }
    $wantedLine = [int]$Candidate.line
    $oldIsClaim = ($hunk.OldClaimLine -eq $wantedLine)
    $newIsClaim = ($hunk.NewClaimLine -eq $wantedLine)
    if (-not $oldIsClaim -or -not $newIsClaim) {
        Fail-Check "changed line $($hunk.OldClaimLine)/$($hunk.NewClaimLine) is not the claimed line $wantedLine"
    } else {
        [void]$reasons.Add("line_changed=$wantedLine")
    }
    if ($hunk.MinusText -and -not $hunk.MinusText.Contains($Candidate.found)) {
        Fail-Check "removed line does not contain the claimed stale value '$($Candidate.found)'"
    }
    if ($hunk.PlusText) {
        if (-not $hunk.PlusText.Contains($Candidate.expected)) {
            Fail-Check "added line does not contain the ground-truth value '$($Candidate.expected)'"
        }
        if ($hunk.MinusText -and $hunk.PlusText -eq $hunk.MinusText) {
            Fail-Check 'added line equals removed line (no real change)'
        }
    }
    # Strict "pure substitution" test: the new line must be exactly the old
    # line with the stale token replaced by the ground-truth token. Anything
    # else (extra text, a wrong token, a moved token) is an unsupported change.
    if ($hunk.MinusText -and $hunk.PlusText) {
        $minusBody = $hunk.MinusText.Substring(1)
        $plusBody = $hunk.PlusText.Substring(1)
        $normBefore = $minusBody.Replace($Candidate.found, '')
        $normAfter = $plusBody.Replace($Candidate.expected, '')
        if ($normBefore -ne $normAfter) {
            Fail-Check 'change is not a pure found->expected substitution on one line'
        } else {
            [void]$reasons.Add('pure_single_token_substitution=yes')
        }
    }
    [void]$reasons.Add('expected_value_present_in_added_line=yes')

    # 3. no unrelated changes / whitespace
    $diffCheck = Invoke-Captured $git @('-C', $Worktree, 'diff', '--check', $BaseSha, $headSha)
    if ($diffCheck.ExitCode -ne 0) { Fail-Check "git diff --check flagged whitespace errors: $($diffCheck.StdOut)" }

    # 4. verification state on the branch
    $gt2 = Get-GroundTruth $Worktree
    $line = Get-FileTextLine $Worktree $Candidate.file ([int]$Candidate.line)
    if ($null -eq $line) { Fail-Check 'claimed line missing from branch file' }
    else {
        $freshOk = $false
        switch ($Candidate.claim_type) {
            'version'   { $mv = [regex]::Match($line, '\d+\.\d+\.\d+'); $freshOk = $mv.Success -and $mv.Value -eq ($gt2.version) }
            'port'      { $mp = [regex]::Match($line, '\b(\d{2,5})\b'); $freshOk = $mp.Success -and $mp.Groups[1].Value -eq ($gt2.port) }
            'file_ref'  { $freshOk = $line.Contains($Candidate.expected) -and -not $line.Contains($Candidate.found) }
            'command'   { $freshOk = $line.Contains($Candidate.expected) -and -not $line.Contains($Candidate.found) }
            default     { $freshOk = $line.Contains($Candidate.expected) }
        }
        if (-not $freshOk) { Fail-Check "claimed line does not verify fresh after change" }
        else { [void]$reasons.Add('claim_verifies_fresh=yes') }
    }

    # 5. repo-level checks
    $python = Get-PythonPath
    if ($python) {
        $chk = Invoke-Captured $python @((Join-Path $Worktree 'app\src\server.py'), '--check') $Worktree
        if ($chk.ExitCode -ne 0) { Fail-Check "python server check failed: $($chk.StdErr)$($chk.StdOut)" }
        else { [void]$reasons.Add('python_server_check=ok') }
    }

    # 6. no remote has the branch (maker never pushed)
    $remotes = @($((Invoke-Captured $git @('-C', $Worktree, 'branch', '-r', '--contains', $headSha)).StdOut | Where-Object { $_ }))
    if ($remotes.Count -gt 0) { Fail-Check "branch already visible on a remote: $($remotes -join ', ')" }
    else { [void]$reasons.Add('branch_not_pushed=yes') }

    if ($script:reasonVerdict -eq 'PASS') {
        [void]$reasons.Add('all_checks_passed=yes')
    }
    return [pscustomobject]@{
        verdict = $script:reasonVerdict
        head_sha = $headSha
        reasons = $reasons
        base_sha = $BaseSha
    }
}