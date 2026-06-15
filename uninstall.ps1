# ChirpStack v3 uninstaller for Windows
# Run as Administrator in PowerShell
#   powershell -ExecutionPolicy Bypass -File uninstall.ps1

$ErrorActionPreference = "Stop"

$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole(
    [Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $isAdmin) {
    Write-Host "[-] Please run as Administrator." -ForegroundColor Red
    exit 1
}

$InstallDir = if ($env:INSTALL_DIR) { $env:INSTALL_DIR } else { "C:\chirpstack" }

if (-not (Test-Path $InstallDir)) {
    Write-Host "Not installed at $InstallDir"
    exit 1
}

Set-Location $InstallDir

Write-Host "Stopping services..."
docker compose down

$ans = Read-Host "`nWipe database (ChirpStack data, devices, gateways)? [y/N]"
if ($ans -eq 'y' -or $ans -eq 'Y') {
    docker compose down -v
    Write-Host "Data volume removed." -ForegroundColor Yellow
}

$ans = Read-Host "`nRemove install directory $InstallDir? [y/N]"
if ($ans -eq 'y' -or $ans -eq 'Y') {
    Remove-Item -Path $InstallDir -Recurse -Force
    Write-Host "Install directory removed." -ForegroundColor Yellow
} else {
    Write-Host "Install directory kept at $InstallDir"
}

# Remove firewall rules
foreach ($name in @("ChirpStack Web UI","ChirpStack Gateway Bridge","ChirpStack MQTT")) {
    $r = Get-NetFirewallRule -DisplayName $name -ErrorAction SilentlyContinue
    if ($r) {
        Remove-NetFirewallRule -DisplayName $name
        Write-Host "Removed firewall rule: $name" -ForegroundColor Yellow
    }
}

Write-Host "`nDone."
