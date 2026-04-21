#Requires -Version 5.1
#Requires -RunAsAdministrator
<#
  OpenSSH Server (sshd) — for remote admin; harden sshd_config in production
#>
$ErrorActionPreference = 'Stop'

#region CONFIG
$StartService = $true
#endregion

Add-WindowsCapability -Online -Name OpenSSH.Server~~~~0.0.1.0

$sshd = 'sshd'
Set-Service -Name $sshd -StartupType Automatic
if ($StartService) {
  Start-Service $sshd
}

Write-Host "Firewall: allow TCP 22 if needed —  New-NetFirewallRule -Name 'OpenSSH-Server-In-TCP' -DisplayName 'OpenSSH Server (sshd)' -Enabled True -Direction Inbound -Protocol TCP -Action Allow -LocalPort 22" -ForegroundColor Yellow
Write-Host "Edit C:\ProgramData\ssh\sshd_config then: Restart-Service sshd" -ForegroundColor Yellow
