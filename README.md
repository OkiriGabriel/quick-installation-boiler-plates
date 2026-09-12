# DevOps boilerplates

[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)

Reusable install scripts and an EBS volume-reduction toolkit for Linux servers and Windows workstations.

Use these on infrastructure you own or are authorized to manage. The EBS reducers snapshot first and leave old volumes in place, but a bad swap can still take an application down.

## What's in here

| Path | What it is |
|------|------------|
| [`devops-server-boilerplate/`](devops-server-boilerplate/README.md) | Ubuntu/Debian `install.sh` modules — Docker, runtimes, databases, monitoring, security |
| [`devops-windows-boilerplate/`](devops-windows-boilerplate/README.md) | Windows `install.ps1` modules via [winget](https://learn.microsoft.com/en-us/windows/package-manager/winget/) |
| [`ebs-reduction/`](ebs-reduction/README.md) | Discover, audit, and shrink over-provisioned EBS data volumes |

The EBS process lives in one place: [`ebs-reduction/README.md`](ebs-reduction/README.md).

## Quick start

### Linux server

```bash
git clone https://github.com/OkiriGabriel/quick-installation-boiler-plates.git
cd quick-installation-boiler-plates/devops-server-boilerplate/docker
chmod +x install.sh
./install.sh
```

Run as a normal user with `sudo`, not as root, unless a module README says otherwise. Secrets and ports live in the `# CONFIG` block at the top of each `install.sh` — prefer `export VAR=value ./install.sh`.

Command cheat sheet: [`devops-server-boilerplate/commands-reference/readme.md`](devops-server-boilerplate/commands-reference/readme.md).

### Windows workstation

```powershell
cd devops-windows-boilerplate\base-dev-tools
.\install.ps1
```

Needs PowerShell 5.1+ (or 7+) and usually an elevated shell for WSL / OpenSSH. For Linux-parity tools, use [WSL2](devops-windows-boilerplate/optional-wsl-ubuntu/README.md) and the server boilerplate inside Ubuntu.

### EBS reduction

```bash
cd ebs-reduction
bash discovery.sh                          # find candidates (read-only)
ansible-playbook LINUX.yml -i inventory    # audit usage (read-only)
bash linuxs.sh --dry-run --wave 1          # Linux reduce (edit CONFIG first)
```

Always dry-run a pilot host. Full pipeline, skip list, rollback, and known issues: [`ebs-reduction/README.md`](ebs-reduction/README.md).

## Requirements

- Linux modules: Ubuntu/Debian, `sudo`, and whatever the module README lists
- Windows modules: winget (App Installer)
- EBS toolkit: AWS CLI, and Ansible 2.12+ with `amazon.aws` / `boto3` for the playbooks

## Contributing

Issues and pull requests are welcome.

1. Fork the repo and work on a branch.
2. Keep module READMEs next to their `install.sh` / `install.ps1`.
3. Do not commit credentials, real account IDs, or host inventories.
4. For EBS changes, document the skip list and rollback if behavior changes.

## License

[MIT](LICENSE) © Gabriel Okiri

## Security

Do not open issues that include live secrets. Rotate anything that may have leaked, then describe the problem without the values.
