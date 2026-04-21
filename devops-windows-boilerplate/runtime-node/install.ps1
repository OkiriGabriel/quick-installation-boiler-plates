#Requires -Version 5.1
$ErrorActionPreference = 'Stop'

#region CONFIG
# OpenJS.NodeJS.LTS = current LTS line via winget
$NodeWingetId = 'OpenJS.NodeJS.LTS'
#endregion

if (-not (Get-Command winget -ErrorAction SilentlyContinue)) { throw "winget not found." }

winget install -e --id $NodeWingetId --accept-package-agreements --accept-source-agreements

Write-Host "Open a new terminal: node -v && npm -v" -ForegroundColor Green
