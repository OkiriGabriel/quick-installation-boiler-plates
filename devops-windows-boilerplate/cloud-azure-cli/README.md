# Azure CLI (Windows)

Installs **Azure CLI** via **winget** (`Microsoft.AzureCLI`).

## Configuration (after install)

```powershell
az login
az account set --subscription "<name-or-id>"
```

Optional: `az configure` for defaults.

## Prerequisites

- winget

## Usage

```powershell
cd cloud-azure-cli
.\install.ps1
az version
```

## References

- https://learn.microsoft.com/en-us/cli/azure/install-azure-cli-windows
