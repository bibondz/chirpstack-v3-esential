# ChirpStack v3 (RAK-style) installer for Windows + Docker Desktop
# Run as Administrator in PowerShell:
#   powershell -ExecutionPolicy Bypass -File install.ps1
# Or right-click install.ps1 -> Run with PowerShell (as Admin)
#
# Override with env vars:
#   $env:INSTALL_DIR = "C:\chirpstack"
#   $env:WEB_PORT = "8888"

$ErrorActionPreference = "Stop"

# ---- Color helpers ----
function Info($m)  { Write-Host "[+] $m" -ForegroundColor Green }
function Warn($m)  { Write-Host "[!] $m" -ForegroundColor Yellow }
function Err($m)   { Write-Host "[-] $m" -ForegroundColor Red }
function Hdr($m)   { Write-Host "`n== $m ==" -ForegroundColor Green }

# ---- Pre-flight ----
Hdr "Pre-flight"
$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole(
    [Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $isAdmin) {
    Err "Please run as Administrator. Right-click PowerShell -> Run as Administrator."
    exit 1
}
Info "Running as Administrator"

# ---- Docker check ----
Hdr "Docker"
if (-not (Get-Command docker -ErrorAction SilentlyContinue)) {
    Err "Docker not found. Install Docker Desktop for Windows:"
    Err "  https://www.docker.com/products/docker-desktop/"
    Err "After install, ensure 'Use WSL 2 backend' is enabled in Docker Desktop settings."
    exit 1
}
try {
    $null = docker info 2>&1
    if ($LASTEXITCODE -ne 0) { throw "docker info failed" }
} catch {
    Err "Docker daemon not running. Start Docker Desktop and wait for it to be ready, then re-run."
    exit 1
}
Info "Docker: $(docker --version)"
$composeVer = (docker compose version --short 2>$null)
if (-not $composeVer) {
    Err "docker compose plugin missing. Update Docker Desktop to latest."
    exit 1
}
Info "Compose: $composeVer"

# ---- Install dir ----
$InstallDir = if ($env:INSTALL_DIR) { $env:INSTALL_DIR } else { "C:\chirpstack" }
Hdr "Install directory: $InstallDir"
if (-not (Test-Path $InstallDir)) {
    New-Item -ItemType Directory -Path $InstallDir -Force | Out-Null
}

# Copy files (skip install.ps1 / install.sh / uninstall.sh / README from this script's own dir)
$SourceDir = Split-Path -Parent $MyInvocation.MyCommand.Path
Info "Copying files from $SourceDir"
Get-ChildItem -Path $SourceDir -Force | Where-Object {
    $_.Name -notin @('install.ps1','install.sh','uninstall.sh','README.md','.git','.gitignore')
} | ForEach-Object {
    $dest = Join-Path $InstallDir $_.Name
    if ($_.PSIsContainer) {
        if (-not (Test-Path $dest)) { New-Item -ItemType Directory -Path $dest -Force | Out-Null }
        Copy-Item -Path "$($_.FullName)\*" -Destination $dest -Recurse -Force
    } else {
        Copy-Item -Path $_.FullName -Destination $dest -Force
    }
}

# ---- Firewall ----
Hdr "Windows Firewall"
$WEB_PORT = if ($env:WEB_PORT) { [int]$env:WEB_PORT } else { 8080 }
$GW_PORT  = if ($env:GW_PORT)  { [int]$env:GW_PORT  } else { 1700 }
$MQTT_PORT = if ($env:MQTT_PORT) { [int]$env:MQTT_PORT } else { 1883 }

function Add-Rule($name, $proto, $port) {
    $existing = Get-NetFirewallRule -DisplayName $name -ErrorAction SilentlyContinue
    if ($existing) {
        Info "Firewall rule '$name' already exists"
    } else {
        New-NetFirewallRule -DisplayName $name -Direction Inbound -Protocol $proto -LocalPort $port -Action Allow | Out-Null
        Info "Opened $name ($proto $port)"
    }
}
Add-Rule "ChirpStack Web UI"        TCP  $WEB_PORT
Add-Rule "ChirpStack Gateway Bridge" UDP $GW_PORT
Add-Rule "ChirpStack MQTT"          TCP  $MQTT_PORT

# ---- Build & start ----
Hdr "Build (this takes 2-3 minutes the first time)"
Set-Location $InstallDir
docker compose build

Hdr "Start"
docker compose up -d

# ---- Wait & verify ----
Hdr "Health check"
$ok = $false
for ($i = 0; $i -lt 30; $i++) {
    try {
        $null = Invoke-WebRequest -Uri "http://localhost:$WEB_PORT/" -UseBasicParsing -TimeoutSec 3
        $ok = $true
        break
    } catch {
        Start-Sleep -Seconds 2
    }
}
if ($ok) {
    Info "ChirpStack UI is responding on port $WEB_PORT"
} else {
    Warn "UI not responding yet. Check: docker compose logs -f"
}

# ---- Summary ----
Hdr "Access info"
# Get the main LAN IP (skip loopback, APIPA, v6)
$HostIP = Get-NetIPAddress -AddressFamily IPv4 -ErrorAction SilentlyContinue |
    Where-Object {
        $_.IPAddress -ne '127.0.0.1' -and
        $_.IPAddress -notlike '169.254.*'
    } |
    Sort-Object InterfaceMetric |
    Select-Object -First 1 -ExpandProperty IPAddress
if (-not $HostIP) { $HostIP = "<your-server-ip>" }

Write-Host ""
Write-Host "============================================================" -ForegroundColor Green
Write-Host " ChirpStack v3 installed and running!                      " -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host ""
Write-Host "  Web UI:   http://${HostIP}:$WEB_PORT"
Write-Host "  Login:    admin / admin  (CHANGE IMMEDIATELY!)"
Write-Host ""
Write-Host "  Ports:"
Write-Host "    $WEB_PORT/tcp   Web UI"
Write-Host "    $GW_PORT/udp    Gateway Bridge (Semtech UDP)"
Write-Host "    $MQTT_PORT/tcp   MQTT broker"
Write-Host ""
Write-Host "  Install dir:  $InstallDir"
Write-Host "  Data volume:  chirpstack-v3-postgres"
Write-Host ""
Write-Host "  Useful commands (PowerShell):"
Write-Host "    cd $InstallDir"
Write-Host "    docker compose logs -f chirpstack    # follow logs"
Write-Host "    docker compose restart               # restart"
Write-Host "    docker compose down                  # stop"
Write-Host "    docker compose down -v               # stop + WIPE DATA"
Write-Host ""
Write-Host "  Next steps:"
Write-Host "    1. Open http://${HostIP}:$WEB_PORT in a browser"
Write-Host "    2. Login admin/admin and CHANGE PASSWORD"
Write-Host "    3. Configure your LoRaWAN gateway to forward to:"
Write-Host "         Server: $HostIP"
Write-Host "         Port:   $GW_PORT (UDP)"
Write-Host "    4. Register the gateway in ChirpStack UI (Gateways -> + Add)"
Write-Host ""
Write-Host "  Note: If your gateway is on a different machine, replace '$HostIP'"
Write-Host "  above with the IP reachable from the gateway (often your LAN IP)."
Write-Host ""
