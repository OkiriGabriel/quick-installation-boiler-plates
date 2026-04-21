#Requires -Version 5.1
<#
  Base CLI tools via winget (Git, Git LFS, Windows Terminal optional)
  Run in PowerShell:  Set-ExecutionPolicy -Scope CurrentUser RemoteSigned -Force
                       .\install.ps1
#>
$ErrorActionPreference = 'Stop'

#region CONFIG
$InstallGitLfs = $true
$InstallWindowsTerminal = $true
$InstallGhCli = $false   # GitHub CLI
#endregion

function Assert-Winget {
  if (-not (Get-Command winget -ErrorAction SilentlyContinue)) {
    throw "winget not found. Install 'App Installer' from Microsoft Store, or Windows 11 ships with winget."
  }
}

Assert-Winget

winget install -e --id Git.Git --accept-package-agreements --accept-source-agreements

if ($InstallGitLfs) {
  winget install -e --id GitHub.GitLFS --accept-package-agreements --accept-source-agreements
}

if ($InstallWindowsTerminal) {
  winget install -e --id Microsoft.WindowsTerminal --accept-package-agreements --accept-source-agreements
}

if ($InstallGhCli) {
  winget install -e --id GitHub.cli --accept-package-agreements --accept-source-agreements
}

Write-Host "Done. Restart terminal so PATH includes git." -ForegroundColor Green
