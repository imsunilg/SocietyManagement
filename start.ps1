<#
.SYNOPSIS
    Sets up and runs SocietyConnect from start to finish.
.DESCRIPTION
    Checks Python, Node.js and PostgreSQL (installing what is missing), creates the configuration, installs
    dependencies, creates the database - from the packaged copy in SocietyConnect_DB\snapshot when there is
    one, otherwise a new one with demo data - applies the SQL scripts, then starts the API and the web
    application and opens the browser. Press Ctrl+C to stop.
.PARAMETER Prod             Build the web app and serve everything from one production server (waitress).
.PARAMETER SetupOnly        Prepare everything but do not start the servers.
.PARAMETER DatabaseOnly     Create or update the database, then exit (Node.js is not needed).
.PARAMETER ReplaceDatabase  Load the packaged copy over a database that already holds data (the old one is kept
                            under another name).
.PARAMETER Package          Create a ZIP with the project and the current database for another computer.
.PARAMETER Test             Run the API test suite (uses a separate "<database>_Test" database) and exit.
.PARAMETER NoBrowser        Do not open the browser.
.PARAMETER AutoCommit       Also run scripts\auto-commit.ps1 while the application is running.
#>
[CmdletBinding()]
param(
    [switch]$Prod,
    [switch]$SetupOnly,
    [switch]$DatabaseOnly,
    [switch]$ReplaceDatabase,
    [switch]$Package,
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
$needsNode = -not ($DatabaseOnly -or $Package -or $Test)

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

# A program installed a moment ago is on the machine's PATH but not yet on this window's PATH.
function Update-SessionPath {
    $env:Path = (@([Environment]::GetEnvironmentVariable("Path", "Machine"),
                   [Environment]::GetEnvironmentVariable("Path", "User"), $env:Path) | Where-Object { $_ }) -join ";"
}

function Install-WithWinget($id, $name, [string[]]$extra) {
    if (-not (Get-Command winget -ErrorAction SilentlyContinue)) { Stop-Setup "$name is required. Install it and run this script again." }
    Write-Host "$name was not found. Installing it with winget..." -ForegroundColor Yellow
    $arguments = @("install", "--id", $id, "--exact", "--accept-source-agreements", "--accept-package-agreements") + $extra
    & winget @arguments
    Update-SessionPath
}

function Test-Node {
    if (-not (Get-Command node -ErrorAction SilentlyContinue)) { return $false }
    $version = [version]((& node --version).TrimStart("v") -replace '-.*$', '')
    return ($version.Major -eq 20 -and $version.Minor -ge 19) -or ($version.Major -eq 22 -and $version.Minor -ge 12) -or ($version.Major -gt 22)
}

function Read-Secret($prompt) {
    $secure = Read-Host $prompt -AsSecureString
    return [Runtime.InteropServices.Marshal]::PtrToStringAuto([Runtime.InteropServices.Marshal]::SecureStringToBSTR($secure))
}

function Test-PostgresInstalled {
    if ($env:PG_BIN) { return $true }
    if (Test-Path "$env:ProgramFiles\PostgreSQL\*\bin\libpq.dll") { return $true }
    $config = Join-Path $Api ".env"
    return (Test-Path $config) -and [bool](Select-String -Path $config -Pattern '^PG_BIN=.+' -Quiet)
}

function Install-Postgres {
    Write-Host "PostgreSQL was not found on this computer." -ForegroundColor Yellow
    if ((Read-Host "Install PostgreSQL 18 now? Windows will ask for administrator permission [y/N]") -notmatch '^[Yy]') {
        Stop-Setup "Install PostgreSQL 18 or newer, then run this again."
    }
    do {
        $first = Read-Secret "Choose a password for the database user 'postgres' (8 or more letters and digits)"
        $valid = $first -match '^[A-Za-z0-9]{8,}$' -and $first -ceq (Read-Secret "Type it again")
        if (-not $valid) { Write-Host "The passwords must match and contain at least 8 letters or digits." -ForegroundColor Yellow }
    } until ($valid)
    Install-WithWinget "PostgreSQL.PostgreSQL.18" "PostgreSQL 18" @(
        "--override", "--mode unattended --unattendedmodeui minimal --superpassword $first --serverport 5432")
    if (-not (Test-PostgresInstalled)) { Stop-Setup "PostgreSQL was not installed. Install it manually, then run this again." }
    $script:NewDatabasePassword = $first
}

function Get-FileStamp([string[]]$paths) { ($paths | ForEach-Object { (Get-FileHash $_ -Algorithm SHA256).Hash }) -join "-" }

function Test-Changed($marker, $stamp) { -not (Test-Path $marker) -or ((Get-Content $marker -Raw).Trim() -ne $stamp) }

function New-Secret {
    $bytes = New-Object byte[] 48
    [System.Security.Cryptography.RandomNumberGenerator]::Create().GetBytes($bytes)
    return ([Convert]::ToBase64String($bytes) -replace '[^A-Za-z0-9]', '')
}

function Save-Text($path, $text) { [IO.File]::WriteAllText($path, $text, (New-Object Text.UTF8Encoding $false)) }

# Writes the server port and password into the DB_CONNECTION line of .env.
function Set-DatabaseLogin($path, [string]$port, [string]$password) {
    $content = [IO.File]::ReadAllText($path)
    $current = [regex]::Match($content, '(?m)^DB_CONNECTION=([^\r\n]*)').Groups[1].Value
    if ($current -match "^'(.*)'$") { $current = $Matches[1].Replace("\'", "'").Replace("\\", "\") }
    $parts = @($current -split ';' | Where-Object { $_ -and $_ -notmatch '^\s*(Port|Password)\s*=' })
    $value = (@($parts) + "Port=$port" + "Password=$password") -join ';'
    if ($value -match "[\s#'`"]") { $value = "'" + $value.Replace("\", "\\").Replace("'", "\'") + "'" }
    $line = "DB_CONNECTION=$value"
    $evaluator = [Text.RegularExpressions.MatchEvaluator] { param($m) $line }
    Save-Text $path ([regex]::Replace($content, '(?m)^DB_CONNECTION=[^\r\n]*', $evaluator))
}

function Read-DatabaseLogin($path) {
    $port = Read-Host "PostgreSQL port [5432]"
    if (-not $port) { $port = "5432" }
    if ($port -notmatch '^\d{2,5}$') { Stop-Setup "The port must be a number." }
    $password = Read-Secret "PostgreSQL password for user 'postgres'"
    if ($password.Contains(";")) { Stop-Setup "A password containing ';' cannot be used in the connection string." }
    Set-DatabaseLogin $path $port $password
}

function Test-PortBusy($port) { [bool](Get-NetTCPConnection -State Listen -LocalPort $port -ErrorAction SilentlyContinue) }

# ------------------------------------------------------------------ tools
Write-Step "Checking required tools"
$python = Find-Python
if (-not $python) { Install-WithWinget "Python.Python.3.12" "Python 3.12" @("--scope", "user", "--silent"); $python = Find-Python }
if (-not $python) { Stop-Setup "Python 3.11 - 3.13 is required." }
Write-Host "Python : $python"

if ($needsNode) {
    if (-not (Test-Node)) { Install-WithWinget "OpenJS.NodeJS.LTS" "Node.js 22 or newer" @("--silent") }
    if (-not (Test-Node)) { Stop-Setup "Node.js 20.19+ or 22.12+ is required. Install the current LTS version and run this again." }
    Write-Host "Node   : $(node --version)"
}

$NewDatabasePassword = $null
if (-not (Test-PostgresInstalled)) { Install-Postgres }
$services = Get-Service "postgresql*" -ErrorAction SilentlyContinue
if ($services -and -not ($services | Where-Object Status -eq "Running")) {
    try { $services | Select-Object -Last 1 | Start-Service } catch { Write-Host "Start the PostgreSQL service (it is stopped)." -ForegroundColor Yellow }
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

# ------------------------------------------------------------------ configuration
$envFile = Join-Path $Api ".env"
if (-not (Test-Path $envFile)) {
    Write-Step "Creating SocietyConnect_API\.env"
    $content = Get-Content (Join-Path $Api ".env.example") -Raw
    $content = $content -replace '(?m)^SECRET_KEY=[^\r\n]*', "SECRET_KEY=$(New-Secret)"
    $content = $content -replace '(?m)^FIELD_ENCRYPTION_KEY=[^\r\n]*', "FIELD_ENCRYPTION_KEY=$(New-Secret)"
    Save-Text $envFile $content
}
# a DB_CONNECTION environment variable takes priority over .env, so nothing is asked then
if (-not $env:DB_CONNECTION) {
    if ($NewDatabasePassword) { Set-DatabaseLogin $envFile "5432" $NewDatabasePassword }
    elseif (Select-String -Path $envFile -Pattern 'Password=CHANGE_ME' -Quiet) { Read-DatabaseLogin $envFile }
}

Write-Step "Connecting to PostgreSQL"
for ($attempt = 1; ; $attempt++) {
    Push-Location $Api
    try { & $venvPython manage.py db_check } finally { Pop-Location }
    if ($LASTEXITCODE -eq 0) { break }
    if ($env:DB_CONNECTION -or $attempt -ge 3) { Stop-Setup "Could not connect to PostgreSQL. Check DB_CONNECTION in SocietyConnect_API\.env and that the service is running." }
    Write-Host "Enter the connection details again." -ForegroundColor Yellow
    Read-DatabaseLogin $envFile
}

if ($Test) {
    Write-Step "Running API tests"
    Invoke-Checked $venvPython @("-m", "unittest", "tests.test_api") $Api
    exit 0
}

if ($Package) {
    Write-Step "Creating the setup package (project and current database)"
    Invoke-Checked $venvPython @("manage.py", "make_package") $Api
    exit 0
}

# ------------------------------------------------------------------ database
Write-Step "Preparing the database"
$restore = @("manage.py", "db_restore")
if ($ReplaceDatabase) { $restore += "--replace" }
Invoke-Checked $venvPython $restore $Api
Invoke-Checked $venvPython @("manage.py", "init_db") $Api

if ($DatabaseOnly) { Write-Host "`nThe database is ready." -ForegroundColor Green; exit 0 }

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
