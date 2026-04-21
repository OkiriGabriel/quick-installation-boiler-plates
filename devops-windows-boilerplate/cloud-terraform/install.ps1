#Requires -Version 5.1
$ErrorActionPreference = 'Stop'

#region CONFIG
# HashiCorp Terraform — winget id may be Hashicorp.Terraform
#endregion

if (-not (Get-Command winget -ErrorAction SilentlyContinue)) { throw "winget not found." }

winget install -e --id Hashicorp.Terraform --accept-package-agreements --accept-source-agreements

Write-Host "terraform version" -ForegroundColor Green
