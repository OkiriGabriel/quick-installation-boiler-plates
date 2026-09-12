# DevOps tooling (Windows)

Repo index: [`../README.md`](../README.md). EBS reduction: [`../ebs-reduction/README.md`](../ebs-reduction/README.md).

PowerShell boilerplates for a typical **Windows 10/11** (or Windows Server 2019+) workstation or build agent. Package installs use **[winget](https://learn.microsoft.com/en-us/windows/package-manager/winget/)** (App Installer from Microsoft Store) unless noted.

This is **not** a 1:1 copy of `../devops-server-boilerplate/` (Linux). On Windows you often mix:

| Need | Typical approach |
|------|------------------|
| Same tools as Linux (Nginx, systemd, apt) | **[WSL2](optional-wsl-ubuntu/README.md)** + use the Linux boilerplate inside Ubuntu |
| Containers | **[Docker Desktop](docker-desktop/README.md)** |
| Cloud CLIs, Terraform, kubectl | **Native** winget installs (folders below) |
| IIS / Windows-specific hosting | Separate from this repo (IIS, certificates in Windows store) |

**Requirements:** PowerShell 5.1+ or PowerShell 7+, and usually an elevated shell for some optional components (OpenSSH server, WSL).

| Folder | Purpose |
|--------|---------|
| [base-dev-tools](base-dev-tools/README.md) | Git, Git LFS, common CLI basics |
| [docker-desktop](docker-desktop/README.md) | Docker Desktop (requires reboot/hypervisor) |
| [aws-cli](aws-cli/README.md) | AWS CLI v2 |
| [cloud-azure-cli](cloud-azure-cli/README.md) | Azure CLI |
| [kubernetes-kubectl](kubernetes-kubectl/README.md) | kubectl |
| [cloud-terraform](cloud-terraform/README.md) | Terraform |
| [runtime-node](runtime-node/README.md) | Node.js LTS |
| [runtime-python](runtime-python/README.md) | Python 3 |
| [runtime-git](runtime-git/README.md) | Git for Windows (standalone) |
| [optional-wsl-ubuntu](optional-wsl-ubuntu/README.md) | WSL2 + Ubuntu for Linux parity |
| [optional-openssh-server](optional-openssh-server/README.md) | OpenSSH Server (remote admin) |

**Configuration:** each `install.ps1` has a `# CONFIG` region and the matching **README** documents overrides and winget IDs.

## Is this “everything” for DevOps on Windows?

No single list is complete. Add as needed: **Helm**, **Packer**, **Vagrant**, **Lens**, **Postman**, **1Password CLI**, **Vault**, **gh** (GitHub CLI), **Chrome/Edge** for testing, **Wireshark**, **Windows Terminal**, **PowerShell 7**, **Visual Studio Build Tools** (for native Node modules), **SQL Server** tools, **kubectl** contexts, **company VPN**, **MDM** policies, etc. Treat this folder as a **starter kit**, then extend.
