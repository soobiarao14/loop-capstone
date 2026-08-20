# loop-capstone isolated worktree manager
# Every maker runs in its own git worktree at loop/worktrees/<run-id>/<candidate>
# on a branch named loop/<run-id>/<candidate>. The maker can never touch main.

function New-SafeSlug {
    param([string]$Text)
    $slug = ($Text -replace '[^A-Za-z0-9._-]', '-').Trim('-')
    if ($slug.Length -gt 60) { $slug = $slug.Substring(0, 60).Trim('-') }
    if (-not $slug) { $slug = 'candidate' }
    return $slug
}

function New-IsolatedWorktree {
    param([string]$RepoRoot, [string]$RunId, [string]$Slug, [string]$BaseBranch = 'main')
    if (-not $Slug) { throw 'New-IsolatedWorktree: slug required' }
    $git = Get-GitPath
    if (-not $git) { throw 'git not found' }

    $baseSha = ((Invoke-Captured $git @('-C', $RepoRoot, 'rev-parse', $BaseBranch)).StdOut).Trim()
    if (-not $baseSha) { throw "Unable to resolve base branch '$BaseBranch'" }

    $wtDir = Join-Path (Join-Path $RepoRoot 'loop') 'worktrees'
    $dir = Join-Path (Join-Path $wtDir $RunId) $Slug
    if (Test-Path -LiteralPath $dir) { throw "worktree path already exists: $dir" }
    $branch = "loop/$RunId/$Slug"

    $result = Invoke-Captured $git @('-C', $RepoRoot, 'worktree', 'add', '-b', $branch, $dir, $BaseBranch)
    if ($result.ExitCode -ne 0) {
        throw "worktree add failed: $($result.StdErr)$($result.StdOut)"
    }
    return [pscustomobject]@{
        Worktree = $dir
        Branch   = $branch
        BaseSha  = $baseSha
        Slug     = $Slug
    }
}

function Remove-IsolatedWorktree {
    param([string]$RepoRoot, [string]$Worktree, [string]$Branch, [switch]$KeepBranch)
    $git = Get-GitPath
    if (-not $git) { return }
    if ($Worktree -and (Test-Path -LiteralPath $Worktree)) {
        [void](Invoke-Captured $git @('-C', $RepoRoot, 'worktree', 'remove', '--force', $Worktree))
    }
    if (-not $KeepBranch -and $Branch) {
        $out = Invoke-Captured $git @('-C', $RepoRoot, 'branch', '-D', $Branch)
        if ($out.ExitCode -ne 0 -and -not $out.StdErr.Contains('not found')) {
            Write-LoopLog ("could not delete branch $Branch : $($out.StdErr)") 'WARN'
        }
    }
    [void](Invoke-Captured $git @('-C', $RepoRoot, 'worktree', 'prune'))
    if ($Worktree -and (Test-Path -LiteralPath $Worktree)) {
        try { Remove-Item -LiteralPath $Worktree -Recurse -Force -ErrorAction SilentlyContinue } catch { }
    }
}

function Cleanup-AbandonedWorktrees {
    param([string]$RepoRoot, [int]$MaxAgeHours = 72, [string[]]$KeepPaths = @())
    $git = Get-GitPath
    if (-not $git) { return }
    $wtRoot = Join-Path (Join-Path $RepoRoot 'loop') 'worktrees'
    if (-not (Test-Path -LiteralPath $wtRoot)) { return }
    $active = New-Object 'System.Collections.Generic.HashSet[string]'
    foreach ($wp in (Invoke-Captured $git @('-C', $RepoRoot, 'worktree', 'list', '--porcelain')).StdOut) {
        if ($wp -match '^\s*worktree\s+(.+)$') { [void]$active.Add(([System.IO.Path]::GetFullPath($Matches[1])).Trim()) }
    }
    $now = Get-Date
    foreach ($runDir in (Get-ChildItem -LiteralPath $wtRoot -Directory -ErrorAction SilentlyContinue)) {
        foreach ($cand in (Get-ChildItem -LiteralPath $runDir.FullName -Directory -ErrorAction SilentlyContinue)) {
            $full = ([System.IO.Path]::GetFullPath($cand.FullName)).Trim()
            if ($active.Contains($full)) { continue }
            if ($KeepPaths -contains $full) { continue }
            $age = $now - $cand.LastWriteTime
            if ($age.TotalHours -ge $MaxAgeHours) {
                Write-LoopLog ("removing abandoned worktree $full (age $([int]$age.TotalHours)h)") 'WARN'
                try {
                    [void](Invoke-Captured $git @('-C', $RepoRoot, 'worktree', 'remove', '--force', $full))
                } catch { }
                try { Remove-Item -LiteralPath $full -Recurse -Force -ErrorAction SilentlyContinue } catch { }
            }
        }
    }
    [void](Invoke-Captured $git @('-C', $RepoRoot, 'worktree', 'prune'))
}