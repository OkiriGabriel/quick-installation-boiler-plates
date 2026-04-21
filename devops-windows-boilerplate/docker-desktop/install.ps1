#Requires -Version 5.1
<#
  Docker Desktop for Windows (WSL2 backend recommended — install WSL2 + Ubuntu separately)
#>
$ErrorActionPreference = 'Stop'

#region CONFIG
# After install: reboot may be required; enable WSL2 + Virtualization in BIOS/Windows Features
#endregion

if (-not (Get-Command winget -ErrorAction SilentlyContinue)) {
  throw "winget not found. Install App Installer from Microsoft Store."
}

winget install -e --id Docker.DockerDesktop --accept-package-agreements --accept-source-agreements

Write-Host @"

Docker Desktop installed. Next steps:
  1) Reboot if the installer asks.
  2) Enable WSL2: optional-wsl-ubuntu (or: wsl --install) before first run if you use Linux containers.
  3) Start Docker Desktop from Start menu; finish onboarding.

"@ -ForegroundColor Yellow
