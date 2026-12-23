<#
.SYNOPSIS
Pulls new official VODKA releases and rebases the custom branch (opt/265k-rtx5060)
onto the latest release tag (or -Main / -Tag vX.Y.Z).

.EXAMPLE
.\scripts\sync-upstream.ps1

.EXAMPLE
.\scripts\sync-upstream.ps1 -Tag v0.9.2 -BuildInstaller
#>
[CmdletBinding()]
param(
    [string]$Tag = '',
    [switch]$Main,
    [string]$Remote = '',
    [string]$Branch = 'opt/265k-rtx5060',
    [switch]$BuildInstaller
)

$ErrorActionPreference = 'Stop'
$repo = (Get-Item -LiteralPath (Join-Path $PSScriptRoot '..')).FullName
Push-Location -LiteralPath $repo
try {
    if (-not $Remote) {
        $remotes = & git remote
        $Remote = if ($remotes -contains 'upstream') { 'upstream' } else { 'origin' }
    }

    $dirty = & git status --porcelain
    if ($dirty) {
        throw 'Working tree has uncommitted changes. Commit or stash them first.'
    }

    Write-Host "==> Fetching latest commits and tags from '$Remote'..."
    & git fetch $Remote --tags --prune
    if ($LASTEXITCODE -ne 0) { throw "git fetch failed ($LASTEXITCODE)." }

    $targetRef = if ($Tag) {
        $Tag
    } elseif ($Main) {
        "$Remote/main"
    } else {
        $stableTags = @(& git tag -l 'v*' | Where-Object { $_ -match '^v\d+\.\d+\.\d+$' } |
            Sort-Object { [version]($_.Substring(1)) } -Descending)
        if ($stableTags.Count -gt 0) { $stableTags[0] } else { "$Remote/main" }
    }

    & git checkout $Branch
    if ($LASTEXITCODE -ne 0) { throw "Could not checkout '$Branch'." }

    $oldHead = (& git rev-parse --short HEAD).Trim()
    $targetCommit = (& git rev-parse --short "$targetRef^{commit}").Trim()

    $ErrorActionPreference = 'Continue'
    & git merge-base --is-ancestor "$targetRef^{commit}" HEAD
    $alreadyUpToDate = ($LASTEXITCODE -eq 0)
    $ErrorActionPreference = 'Stop'

    if ($alreadyUpToDate) {
        Write-Host "==> Branch '$Branch' ($oldHead) already includes $targetRef ($targetCommit)."
    } else {
        $stamp = (Get-Date).ToString('yyyyMMdd-HHmmss')
        $backup = "backup/$($Branch.Replace('/', '-'))-$stamp"
        & git branch $backup HEAD
        Write-Host "==> Created safety backup branch: $backup ($oldHead)"
        Write-Host "==> Rebasing '$Branch' onto $targetRef ($targetCommit)..."

        $ErrorActionPreference = 'Continue'
        & git rebase $targetRef
        $rebaseExit = $LASTEXITCODE
        $ErrorActionPreference = 'Stop'
        if ($rebaseExit -ne 0) {
            Write-Warning 'Rebase paused on conflict. Resolve conflicts, then run: git add <files> && git rebase --continue'
            Write-Warning 'Or abort with: git rebase --abort'
            exit 1
        }
        $newHead = (& git rev-parse --short HEAD).Trim()
        Write-Host "Success! '$Branch' is now based on $targetRef ($targetCommit) -> HEAD $newHead"
    }

    if ($BuildInstaller) {
        & (Join-Path $PSScriptRoot 'build-my-pc.ps1') -Installer
    } else {
        Write-Host 'Next step: .\scripts\build-my-pc.ps1 -Installer'
    }
} finally {
    Pop-Location
}
