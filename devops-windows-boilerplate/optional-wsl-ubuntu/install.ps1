#Requires -Version 5.1
<#
  WSL2 + Ubuntu — run from an elevated PowerShell if `wsl --install` asks for admin.
  After reboot, complete setup from Start menu → Ubuntu.
#>
$ErrorActionPreference = 'Stop'

#region CONFIG
$Distro = 'Ubuntu'
#endregion

Write-Host "Installing WSL + ${Distro} (Microsoft may prompt for reboot)..." -ForegroundColor Yellow

# Installs WSL and default distro when none configured; safe to re-run on many builds
wsl --install -d $Distro

if ($LASTEXITCODE -ne 0) {
  Write-Host @"

If this failed, try from **Administrator** PowerShell:
  wsl --install

Or enable features manually, reboot, then:
  wsl --install -d $Distro

See README for manual steps.

"@ -ForegroundColor Yellow
  exit $LASTEXITCODE
}

Write-Host @"

When Ubuntu finishes first-launch, use Linux paths and run ../devops-server-boilerplate scripts inside WSL.

"@ -ForegroundColor Green
