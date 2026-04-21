#Requires -Version 5.1
$ErrorActionPreference = 'Stop'

#region CONFIG
# After install: run `aws configure` or set AWS_PROFILE / use SSO / IAM Identity Center
#endregion

if (-not (Get-Command winget -ErrorAction SilentlyContinue)) { throw "winget not found." }

# Package id may update — verify: winget search "AWS Command Line Interface"
winget install -e --id Amazon.AWSCLI --accept-package-agreements --accept-source-agreements

Write-Host "Run: aws configure   (or set profiles under $env:USERPROFILE\.aws\)" -ForegroundColor Green
