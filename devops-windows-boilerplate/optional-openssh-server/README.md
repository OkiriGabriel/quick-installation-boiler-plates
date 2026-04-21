# OpenSSH Server (optional)

Installs Windows **OpenSSH Server** and starts the **sshd** service. Use only with proper **firewall**, **key-based auth**, and **hardened** `sshd_config` in production.

## Configuration (`install.ps1`)

| Variable | Default | Description |
|----------|---------|-------------|
| `$StartService` | `$true` | Start sshd immediately |

## Firewall (example)

```powershell
New-NetFirewallRule -Name 'OpenSSH-Server-In-TCP' -DisplayName 'OpenSSH Server (sshd)' -Enabled True -Direction Inbound -Protocol TCP -Action Allow -LocalPort 22
```

## Prerequisites

- **Administrator** PowerShell

## Usage

```powershell
cd optional-openssh-server
.\install.ps1
```

Edit **`C:\ProgramData\ssh\sshd_config`**, then:

```powershell
Restart-Service sshd
```

## References

- https://learn.microsoft.com/en-us/windows-server/administration/openssh/openssh_install_firstuse
