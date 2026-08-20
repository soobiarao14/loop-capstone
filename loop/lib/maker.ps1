# loop-capstone maker agent
# The maker receives a candidate and works ONLY inside its isolated worktree.
# It reads the skill first (hashing it into evidence), reproduces the claim,
# makes the smallest safe one-line change, validates, and commits. It never
# pushes and can never run in the primary working tree.

function Test-WorktreeIsolation {
    param([string]$RepoRoot, [string]$Worktree)
    $rootFull = [System.IO.Path]::GetFullPath((Resolve-Path -LiteralPath $RepoRoot).Path).TrimEnd('\')
    $wtFull = [System.IO.Path]::GetFullPath((Resolve-Path -LiteralPath $Worktree).Path).TrimEnd('\')
    if ($wtFull -ieq $rootFull) { return $false }
    $git = Get-GitPath
    $mainTop = ((Invoke-Captured $git @('-C', $RepoRoot, 'rev-parse', '--show-toplevel')).StdOut).Trim()
    if (-not $mainTop) { return $false }
    $mainTop = [System.IO.Path]::GetFullPath($mainTop).TrimEnd('\')
    if ($mainTop -ine $rootFull) { return $false }
    # The worktree must share the same git common dir as the repository.
    $mainCommon = ((Invoke-Captured $git @('-C', $RepoRoot, 'rev-parse', '--git-common-dir')).StdOut).Trim()
    if (-not [System.IO.Path]::IsPathRooted($mainCommon)) { $mainCommon = [System.IO.Path]::GetFullPath((Join-Path $RepoRoot $mainCommon)) }
    $wtCommon = ((Invoke-Captured $git @('-C', $Worktree, 'rev-parse', '--git-common-dir')).StdOut).Trim()
    if (-not [System.IO.Path]::IsPathRooted($wtCommon)) { $wtCommon = [System.IO.Path]::GetFullPath((Join-Path $Worktree $wtCommon)) }
    if (($mainCommon -replace '\\', '/').TrimEnd('/') -ine ($wtCommon -replace '\\', '/').TrimEnd('/')) { return $false }
    return $true
}

function Split-TextLines {
    param([string]$Text)
    $eol = "`n"
    $m = [regex]::Match($Text, "`r`n|`r|`n")
    if ($m.Success) { $eol = $m.Value }
    $lines = $Text -split "`r?`n"
    if ($lines.Count -gt 0 -and $lines[$lines.Count - 1] -eq '') {
        $hadTrailing = $true
        [array]::Resize([ref]$lines, $lines.Count - 1)
    } else {
        $hadTrailing = $false
    }
    return [pscustomobject]@{ Lines = $lines; Eol = $eol; Trailing = $hadTrailing }
}

function Join-TextLines {
    param($Split)
    $body = [string]::Join($Split.Eol, $Split.Lines)
    if ($Split.Trailing) { $body += $Split.Eol }
    return $body
}

function Get-BadReplacement {
    param([string]$Type, [string]$Expected)
    if ($Type -eq 'file_ref' -or $Type -eq 'command') {
        return ($Expected -replace '\.(py|txt|json|yml)$', '_wrong.$1')
    }
    return ($Expected + '.bad')
}

function Invoke-Maker {
    param(
        [Parameter(Mandatory)][object]$Candidate,
        [Parameter(Mandatory)][string]$Worktree,
        [Parameter(Mandatory)][string]$RepoRoot,
        [Parameter(Mandatory)][string]$RunId,
        [string]$SkillPath,
        [string]$MakerRulesPath,
        [switch]$ForceBadFix,
        [string]$BaseSha
    )
    $git = Get-GitPath
    $result = [ordered]@{ status = 'fail'; sha = $null; before = $null; after = $null; replacement = $null; skill_hash = $null; evidence = New-Object System.Collections.ArrayList; error = $null }
    try {
        if (-not (Test-WorktreeIsolation $RepoRoot $Worktree)) {
            throw 'maker must run inside an isolated git worktree (primary tree protection)'
        }
        if ($Candidate.fixable -ne $true) {
            throw 'candidate is not auto-fixable; refusing'
        }
        $relFile = $Candidate.file
        if (-not (Is-Under $relFile 'docs')) {
            throw "candidate targets non-doc file: $relFile"
        }
        $fullPath = Join-Path $Worktree ($relFile -replace '/', '\')
        if (-not (Test-Path -LiteralPath $fullPath)) {
            throw "target doc file not present in worktree: $relFile"
        }

        $skillText = Read-TextFile $SkillPath
        $rulesText = Read-TextFile $MakerRulesPath
        $skillHash = Get-HashOfString $skillText
        $result.skill_hash = $skillHash
        [void]$result.evidence.Add("skill_hash=$skillHash")

        $clean = ((Invoke-Captured $git @('-C', $Worktree, 'status', '--porcelain')).StdOut).Trim()
        if ($clean) { throw "worktree not clean before maker started: $clean" }

        if ($BaseSha) {
            $headSha = ((Invoke-Captured $git @('-C', $Worktree, 'rev-parse', 'HEAD')).StdOut).Trim()
            if ($headSha -ne $BaseSha) { throw "worktree HEAD drift: expected $BaseSha got $headSha" }
        }

        $raw = Read-TextFile $fullPath
        $split = Split-TextLines $raw
        if ($Candidate.line -lt 1 -or $Candidate.line -gt $split.Lines.Count) {
            throw "claim line out of range: $($Candidate.line)"
        }
        $targetLine = $split.Lines[$Candidate.line - 1]

        $found = $Candidate.found
        $occurrences = ([regex]::Matches($targetLine, [regex]::Escape($found))).Count
        if ($occurrences -ne 1) {
            throw "claim token not uniquely reproducible on line $($Candidate.line): $occurrences matches"
        }

        $replacement = $Candidate.expected
        if ($ForceBadFix) { $replacement = Get-BadReplacement $Candidate.claim_type $Candidate.expected }
        $result.replacement = $replacement

        $newLine = $targetLine
        $idx = $newLine.IndexOf($found, [System.StringComparison]::Ordinal)
        $newLine = $newLine.Substring(0, $idx) + $replacement + $newLine.Substring($idx + $found.Length)

        $result.before = $targetLine
        $result.after = $newLine

        $split.Lines[$Candidate.line - 1] = $newLine
        $newText = Join-TextLines $split
        if ($newText -eq $raw) { throw 'no change produced (replacement equals original)' }
        Write-TextFile $fullPath $newText

        # ---- self validation (skipped deliberately when injecting a bad fix) ----
        if (-not $ForceBadFix) {
            $changed = (Invoke-Captured $git @('-C', $Worktree, 'diff', '--name-only')).StdOut.Trim()
            $changedList = @($changed | Where-Object { $_ })
            if ($changedList.Count -ne 1 -or (($changedList[0] -replace '\\', '/') -ine ($relFile -replace '\\', '/'))) {
                throw "scope violation: expected only '$relFile' changed, got: $changed"
            }
            $unified = (Invoke-Captured $git @('-C', $Worktree, 'diff', '--unified=0', '--', $relFile)).StdOut
            $plus = @($unified.Split("`n") | Where-Object { $_ -like '+*' -and $_ -notlike '+++*' })
            $minus = @($unified.Split("`n") | Where-Object { $_ -like '-*' -and $_ -notlike '---*' })
            if ($plus.Count -ne 1 -or $minus.Count -ne 1) {
                throw "maker produced multi-line/multi-token diff (self-check failed): +$($plus.Count) -$($minus.Count)"
            }
            $newText2 = Read-TextFile $fullPath
            if (-not $newText2.Contains($replacement)) {
                throw 'replacement not present after edit'
            }
            $python = Get-PythonPath
            if ($python) {
                $chk = Invoke-Captured $python @((Join-Path $Worktree 'app\src\server.py'), '--check') $Worktree
                if ($chk.ExitCode -ne 0) {
                    throw "python self-check failed: $($chk.StdErr)$($chk.StdOut)"
                }
            }
            $diffCheck = Invoke-Captured $git @('-C', $Worktree, 'diff', '--check')
            if ($diffCheck.ExitCode -ne 0) {
                throw "git diff --check failed: $($diffCheck.StdOut)"
            }
        }

        # ---- commit ----
        $env:GIT_AUTHOR_NAME = 'loop-capstone'
        $env:GIT_AUTHOR_EMAIL = 'loop@localhost'
        $env:GIT_COMMITTER_NAME = 'loop-capstone'
        $env:GIT_COMMITTER_EMAIL = 'loop@localhost'
        [void](Invoke-Captured $git @('-C', $Worktree, 'add', '--', $relFile))
        $msg = "docs-fresh(loop): fix $($Candidate.claim_type) in $($Candidate.file) (run $RunId | candidate $($Candidate.id))"
        $commit = Invoke-Captured $git @('-C', $Worktree, 'commit', '-m', $msg)
        if ($commit.ExitCode -ne 0) {
            throw "commit failed: $($commit.StdErr)$($commit.StdOut)"
        }
        $sha = ((Invoke-Captured $git @('-C', $Worktree, 'rev-parse', 'HEAD')).StdOut).Trim()
        $result.sha = $sha
        [void]$result.evidence.Add("commit_sha=$sha")
        [void]$result.evidence.Add(('file=' + $relFile))
        [void]$result.evidence.Add(('line=' + $Candidate.line))
        [void]$result.evidence.Add(('before=' + $targetLine))
        [void]$result.evidence.Add(('after=' + $newLine))
        $result.status = 'ok'
    } catch {
        $result.status = 'fail'
        $result.error = $_.Exception.Message
    }
    return [pscustomobject]$result
}