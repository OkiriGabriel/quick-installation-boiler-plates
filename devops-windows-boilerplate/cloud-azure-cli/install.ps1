#Requires -Version 5.1
$ErrorActionPreference = 'Stop'

#region CONFIG
# After install: az login
#endregion

if (-not (Get-Command winget -ErrorAction SilentlyContinue)) { throw "winget not found." }

winget install -e --id Microsoft.AzureCLI --accept-package-agreements --accept-source-agreements

Write-Host "Run: az login" -ForegroundColor Green
