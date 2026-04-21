#Requires -Version 5.1
<#
  Git for Windows only (if you did not use base-dev-tools)
#>
$ErrorActionPreference = 'Stop'

if (-not (Get-Command winget -ErrorAction SilentlyContinue)) { throw "winget not found." }

winget install -e --id Git.Git --accept-package-agreements --accept-source-agreements

Write-Host "Restart terminal; then: git --version" -ForegroundColor Green
