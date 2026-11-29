<#
.SYNOPSIS
    Commits changes in this project to the LOCAL git repository automatically.
.DESCRIPTION
    Every few seconds it checks for changes and, once the files have been quiet for one interval, commits them.
    Files listed in .gitignore (such as .env with passwords) are never committed. Nothing is pushed unless
    -Push is given and a remote named "origin" exists.
.PARAMETER IntervalSeconds  How often to check (default 60).
.PARAMETER Once             Commit the current changes now and exit.
.PARAMETER Push             Also push the commits to "origin" (for example a GitHub repository you added).
#>
[CmdletBinding()]
param(
    [ValidateRange(10, 3600)][int]$IntervalSeconds = 60,
    [switch]$Once,
    [switch]$Push
)

$Root = Split-Path $PSScriptRoot -Parent
Set-Location $Root
if (-not (Test-Path (Join-Path $Root ".git"))) { Write-Host "No git repository in $Root. Run 'git init' first." -ForegroundColor Red; exit 1 }

function Get-Changes { @(git status --porcelain --untracked-files=all) }

function Invoke-Commit {
    if (Test-Path (Join-Path $Root ".git\MERGE_HEAD")) { Write-Host "A merge is in progress; waiting."; return }
    git add -A | Out-Null
    $files = @(git diff --cached --name-only)
    if (-not $files.Count) { return }

    # second safety net on top of .gitignore
    $secrets = @($files | Where-Object { $_ -match '(^|/)\.env(\.local)?$|\.pem$|firebase-credentials' })
    if ($secrets.Count) {
        git reset -q -- $secrets
        Write-Host "Skipped files that may contain secrets: $($secrets -join ', ')" -ForegroundColor Yellow
        $files = @(git diff --cached --name-only)
        if (-not $files.Count) { return }
    }

    $areas = @($files | ForEach-Object { ($_ -split '/')[0] } | Sort-Object -Unique)
    $subject = "auto: update $($files.Count) file(s) in $($areas -join ', ')"
    $details = ($files | Select-Object -First 30) -join "`n"
    git commit -q -m $subject -m $details
    if ($LASTEXITCODE -eq 0) { Write-Host "$(Get-Date -Format 'HH:mm:ss')  $subject" -ForegroundColor Green }

    if ($Push -and (git remote) -contains "origin") {
        git push -q origin HEAD
        if ($LASTEXITCODE -ne 0) { Write-Host "Push failed; will try again after the next commit." -ForegroundColor Yellow }
    }
}

if ($Once) { Invoke-Commit; exit 0 }

Write-Host "Auto-commit is watching $Root every $IntervalSeconds seconds. Press Ctrl+C to stop."
$previous = ""
while ($true) {
    $changes = Get-Changes
    # wait until the change list is stable so half-saved work is not committed
    $current = ($changes | ForEach-Object {
        $path = $_.Substring(3).Trim('"')
        "$_|$((Get-Item -LiteralPath $path -ErrorAction SilentlyContinue).LastWriteTimeUtc.Ticks)"
    }) -join ";"
    if ($changes.Count -and $current -eq $previous) { Invoke-Commit; $current = "" }
    $previous = $current
    Start-Sleep -Seconds $IntervalSeconds
}
