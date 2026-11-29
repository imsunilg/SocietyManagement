<#
.SYNOPSIS
    Sets up and runs SocietyConnect from start to finish.
.DESCRIPTION
    Checks Python, Node.js and PostgreSQL, creates the configuration, installs dependencies, creates the
    database and schema, applies the SQL scripts, loads demo data on the first run, then starts the API and
    the web application and opens the browser. Press Ctrl+C to stop.
.PARAMETER Prod         Build the web app and serve everything from one production server (waitress).
.PARAMETER SetupOnly    Prepare everything but do not start the servers.
.PARAMETER Test         Run the API test suite (uses a separate "<database>_Test" database) and exit.
.PARAMETER NoBrowser    Do not open the browser.
.PARAMETER AutoCommit   Also run scripts\auto-commit.ps1 while the application is running.
#>
[CmdletBinding()]
param(
    [switch]$Prod,
    [switch]$SetupOnly,
    [switch]$Test,
    [switch]$NoBrowser,
    [switch]$AutoCommit
)

$ErrorActionPreference = "Stop"
$Root = $PSScriptRoot
$Api = Join-Path $Root "SocietyConnect_API"
$Web = Join-Path $Root "SocietyConnect_WEB"
$Run = Join-Path $Root ".run"
New-Item -ItemType Directory -Force $Run | Out-Null

function Write-Step($text) { Write-Host "`n==> $text" -ForegroundColor Cyan }
function Stop-Setup($text) { Write-Host "ERROR: $text" -ForegroundColor Red; exit 1 }

function Invoke-Checked([string]$file, [string[]]$arguments, [string]$folder) {
    Push-Location $folder
    try {
        & $file @arguments
        if ($LASTEXITCODE -ne 0) { Stop-Setup "'$file $($arguments -join ' ')' failed (exit code $LASTEXITCODE)." }
    } finally { Pop-Location }
}

function Find-Python {
    $candidates = @()
    $candidates += Get-ChildItem "$env:LOCALAPPDATA\Programs\Python\Python3*\python.exe", "$env:ProgramFiles\Python3*\python.exe" -ErrorAction SilentlyContinue |
        Sort-Object FullName -Descending | ForEach-Object FullName
    $onPath = Get-Command python -ErrorAction SilentlyContinue
    # the WindowsApps "python.exe" is only a shortcut to the Microsoft Store
    if ($onPath -and $onPath.Source -notlike "*WindowsApps*") { $candidates += $onPath.Source }
    foreach ($candidate in $candidates) {
        $version = & $candidate -c "import sys; print('%d%02d' % sys.version_info[:2])"
        if ($LASTEXITCODE -eq 0 -and [int]$version -ge 311 -and [int]$version -lt 314) { return $candidate }
    }
    return $null
}

function Install-WithWinget($id, $name) {
    if (-not (Get-Command winget -ErrorAction SilentlyContinue)) { Stop-Setup "$name is required. Install it and run this script again." }
    Write-Host "$name was not found. Installing it for the current user with winget..." -ForegroundColor Yellow
    & winget install --id $id --exact --scope user --silent --accept-source-agreements --accept-package-agreements
}

function Get-FileStamp([string[]]$paths) { ($paths | ForEach-Object { (Get-FileHash $_ -Algorithm SHA256).Hash }) -join "-" }

function Test-Changed($marker, $stamp) { -not (Test-Path $marker) -or ((Get-Content $marker -Raw).Trim() -ne $stamp) }

function New-Secret {
    $bytes = New-Object byte[] 48
    [System.Security.Cryptography.RandomNumberGenerator]::Create().GetBytes($bytes)
    return ([Convert]::ToBase64String($bytes) -replace '[^A-Za-z0-9]', '')
}

function Test-PortBusy($port) { [bool](Get-NetTCPConnection -State Listen -LocalPort $port -ErrorAction SilentlyContinue) }

# ------------------------------------------------------------------ tools
Write-Step "Checking required tools"
$python = Find-Python
if (-not $python) { Install-WithWinget "Python.Python.3.12" "Python 3.12"; $python = Find-Python }
if (-not $python) { Stop-Setup "Python 3.11 - 3.13 is required." }
Write-Host "Python : $python"

if (-not (Get-Command node -ErrorAction SilentlyContinue)) { Install-WithWinget "OpenJS.NodeJS.LTS" "Node.js LTS" }
if (-not (Get-Command node -ErrorAction SilentlyContinue)) { Stop-Setup "Node.js 20+ is required. Open a new terminal after installing it." }
Write-Host "Node   : $(node --version)"

$services = Get-Service "postgresql*" -ErrorAction SilentlyContinue
if ($services -and -not ($services | Where-Object Status -eq "Running")) {
    try { $services | Select-Object -Last 1 | Start-Service } catch { Write-Host "Start the PostgreSQL service (it is stopped)." -ForegroundColor Yellow }
}

# ------------------------------------------------------------------ configuration
$envFile = Join-Path $Api ".env"
if (-not (Test-Path $envFile)) {
    Write-Step "Creating SocietyConnect_API\.env"
    $secure = Read-Host "PostgreSQL password for user 'postgres' on localhost:5432" -AsSecureString
    $password = [Runtime.InteropServices.Marshal]::PtrToStringAuto([Runtime.InteropServices.Marshal]::SecureStringToBSTR($secure))
    $content = Get-Content (Join-Path $Api ".env.example") -Raw
    $content = $content.Replace("Password=CHANGE_ME", "Password=$password")
    $content = $content -replace '(?m)^SECRET_KEY=.*$', "SECRET_KEY=$(New-Secret)"
    $content = $content -replace '(?m)^FIELD_ENCRYPTION_KEY=.*$', "FIELD_ENCRYPTION_KEY=$(New-Secret)"
    [IO.File]::WriteAllText($envFile, $content, (New-Object Text.UTF8Encoding $false))
}

# ------------------------------------------------------------------ backend
$venvPython = Join-Path $Api ".venv\Scripts\python.exe"
if (-not (Test-Path $venvPython)) {
    Write-Step "Creating the Python virtual environment"
    Invoke-Checked $python @("-m", "venv", ".venv") $Api
}
$pyMarker = Join-Path $Run "python.stamp"
$pyStamp = Get-FileStamp @((Join-Path $Api "requirements.txt"))
if ((Test-Changed $pyMarker $pyStamp)) {
    Write-Step "Installing Python packages"
    Invoke-Checked $venvPython @("-m", "pip", "install", "--disable-pip-version-check", "-q", "-r", "requirements.txt") $Api
    Set-Content $pyMarker $pyStamp -Encoding ascii
}

if ($Test) {
    Write-Step "Running API tests"
    Invoke-Checked $venvPython @("-m", "unittest", "tests.test_api") $Api
    exit 0
}

Write-Step "Preparing the database (create database and schema, apply SQL scripts, first-run data)"
Invoke-Checked $venvPython @("manage.py", "init_db") $Api

# ------------------------------------------------------------------ frontend
$npmMarker = Join-Path $Run "npm.stamp"
$npmStamp = Get-FileStamp @((Join-Path $Web "package.json"), (Join-Path $Web "package-lock.json"))
if (-not (Test-Path (Join-Path $Web "node_modules")) -or (Test-Changed $npmMarker $npmStamp)) {
    Write-Step "Installing web packages"
    Invoke-Checked "npm.cmd" @("install", "--no-audit", "--no-fund") $Web
    Set-Content $npmMarker (Get-FileStamp @((Join-Path $Web "package.json"), (Join-Path $Web "package-lock.json"))) -Encoding ascii
}
if ($Prod) {
    Write-Step "Building the web application"
    Invoke-Checked "npm.cmd" @("run", "build") $Web
}

if ($SetupOnly) { Write-Host "`nSetup complete." -ForegroundColor Green; exit 0 }

# ------------------------------------------------------------------ run
$ports = if ($Prod) { @(8000) } else { @(8000, 5173) }
foreach ($port in $ports) { if (Test-PortBusy $port) { Stop-Setup "Port $port is already in use. Close the other program (or an earlier SocietyConnect window) first." } }

$processes = @()
try {
    Write-Step "Starting the API on http://127.0.0.1:8000"
    $apiArgs = if ($Prod) { @("-m", "waitress", "--listen=127.0.0.1:8000", "--threads=8", "config.wsgi:application") }
               else { @("manage.py", "runserver", "127.0.0.1:8000") }
    $processes += Start-Process -FilePath $venvPython -ArgumentList $apiArgs -WorkingDirectory $Api -NoNewWindow -PassThru

    if (-not $Prod) {
        Write-Step "Starting the web application on http://localhost:5173"
        $processes += Start-Process -FilePath (Get-Command node).Source -ArgumentList @("node_modules/vite/bin/vite.js") -WorkingDirectory $Web -NoNewWindow -PassThru
    }
    if ($AutoCommit) {
        $script = Join-Path $Root "scripts\auto-commit.ps1"
        $processes += Start-Process -FilePath "powershell.exe" -ArgumentList @("-NoProfile", "-ExecutionPolicy", "RemoteSigned", "-File", "`"$script`"") -NoNewWindow -PassThru
    }

    $url = if ($Prod) { "http://localhost:8000" } else { "http://localhost:5173" }
    $ready = $false
    for ($i = 0; $i -lt 60 -and -not $ready; $i++) {
        Start-Sleep -Seconds 1
        try { $ready = (Invoke-WebRequest "$url/api/health/" -UseBasicParsing -TimeoutSec 5).StatusCode -eq 200 } catch { $ready = $false }
    }
    if (-not $ready) { Stop-Setup "The application did not become ready. See the messages above." }

    Write-Host "`nSocietyConnect is running at $url" -ForegroundColor Green
    Write-Host "Demo sign-in (development data): admin@omkar.local / resident@omkar.local / guard@omkar.local / committee@omkar.local"
    Write-Host "Demo password: see DEMO_PASSWORD in SocietyConnect_API\.env"
    Write-Host "Press Ctrl+C to stop.`n"
    if (-not $NoBrowser) { Start-Process $url }

    while ($true) {
        Start-Sleep -Seconds 2
        if ($processes[0].HasExited) { Stop-Setup "The API stopped unexpectedly." }
        if (-not $Prod -and $processes[1].HasExited) { Stop-Setup "The web server stopped unexpectedly." }
    }
}
finally {
    foreach ($process in $processes) {
        if ($process -and -not $process.HasExited) { & taskkill.exe /PID $process.Id /T /F | Out-Null }
    }
}
