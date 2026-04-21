#Requires -Version 5.1
$ErrorActionPreference = 'Stop'

#region CONFIG
# Pin version: some teams use Chocolatey or download a fixed kubectl.exe — winget tracks current package
#endregion

if (-not (Get-Command winget -ErrorAction SilentlyContinue)) { throw "winget not found." }

winget install -e --id Kubernetes.kubectl --accept-package-agreements --accept-source-agreements

Write-Host "Set KUBECONFIG or copy kubeconfig to $env:USERPROFILE\.kube\config" -ForegroundColor Green
