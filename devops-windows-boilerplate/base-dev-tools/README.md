# Base dev tools (Windows)

Installs **Git**, optional **Git LFS**, optional **Windows Terminal**, optional **GitHub CLI** via **winget**.

## Configuration (`install.ps1`)

| Variable | Default | Description |
|----------|---------|-------------|
| `$InstallGitLfs` | `$true` | Install Git LFS |
| `$InstallWindowsTerminal` | `$true` | Windows Terminal |
| `$InstallGhCli` | `$false` | `gh` GitHub CLI |

Edit the `#region CONFIG` block or duplicate the script for your team.

## Prerequisites

- Windows 10 1809+ or Windows 11 with **winget** ([App Installer](https://apps.microsoft.com/detail/9nblggh4nns1))
- PowerShell: allow scripts for your user if needed:

```powershell
Set-ExecutionPolicy -Scope CurrentUser RemoteSigned
```

## Usage

```powershell
cd base-dev-tools
.\install.ps1
```

## References

- https://learn.microsoft.com/en-us/windows/package-manager/winget/
