#Requires -Version 5.1
$ErrorActionPreference = 'Stop'

#region CONFIG
# Python 3.12 winget id — update to 3.13 etc. when you standardize: winget search Python.Python
$PythonWingetId = 'Python.Python.3.12'
#endregion

if (-not (Get-Command winget -ErrorAction SilentlyContinue)) { throw "winget not found." }

winget install -e --id $PythonWingetId --accept-package-agreements --accept-source-agreements

Write-Host "Open a new terminal: py -3 --version  OR  python --version" -ForegroundColor Green
