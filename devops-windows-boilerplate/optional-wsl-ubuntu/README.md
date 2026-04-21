# WSL2 + Ubuntu (optional)

Enables **WSL** and installs **Ubuntu** so you can run the same **bash** tooling as `devops-server-boilerplate` (Nginx, systemd-style workflows via service commands, Docker CLI in Linux, etc.).

## Configuration (`install.ps1`)

| Variable | Default | Description |
|----------|---------|-------------|
| `$Distro` | `Ubuntu` | `wsl --install -d` distro name |

List: `wsl --list --online`

## Prerequisites

- **Run PowerShell as Administrator**
- Windows 10 (supported build) or Windows 11
- Virtualization enabled in BIOS

## Usage

```powershell
cd optional-wsl-ubuntu
.\install.ps1
```

Often **one reboot** is required after enabling features; then run `wsl --install` again if needed.

## After Ubuntu boots

```bash
# inside WSL
cd /path/to/repo/devops-server-boilerplate
chmod +x docker/install.sh
./docker/install.sh
```

## References

- https://learn.microsoft.com/en-us/windows/wsl/install
