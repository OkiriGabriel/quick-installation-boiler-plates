# Docker Desktop

Installs **Docker Desktop** with **winget**.

## Configuration

No secrets in the script. Important **host** settings:

| Requirement | Notes |
|-------------|--------|
| Virtualization | Enabled in BIOS (Intel VT-x/AMD-V) |
| Windows features | WSL 2, Virtual Machine Platform (Docker will prompt) |
| Hyper-V | Optional path; WSL2 backend is common on Win10/11 Pro |

Use **[optional-wsl-ubuntu](../optional-wsl-ubuntu/README.md)** if you need a Linux environment for the same stacks as `devops-server-boilerplate`.

## Prerequisites

- winget
- Admin rights may be required for Hyper-V / WSL features (UAC prompts during Docker setup)

## Usage

```powershell
cd docker-desktop
.\install.ps1
```

## References

- https://docs.docker.com/desktop/install/windows-install/
