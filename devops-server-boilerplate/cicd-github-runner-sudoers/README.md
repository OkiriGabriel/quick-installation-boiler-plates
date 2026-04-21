# GitHub Actions runner — sudo permissions

Creates `/etc/sudoers.d/github-runner-<user>` so a deploy/CI user can run **Docker** and **Nginx-related systemctl** without a password. Paths are resolved with `command -v` at install time.

## Configuration

| Variable | Default | Description |
|----------|---------|-------------|
| `CI_USER` | current user / `SUDO_USER` | Linux user receiving sudo rules |
| `DOCKER_BIN` | `$(command -v docker)` | Override if `docker` is not on `PATH` during install |
| `SYSTEMCTL_BIN` | `$(command -v systemctl)` | Override if needed |

If `docker-compose` exists on `PATH`, a rule is added for that binary too.

### Example (deploy user)

```bash
sudo -u deploy CI_USER=deploy ./install.sh
# or: login as deploy, then ./install.sh
```

Tighten rules in production (limit to specific `docker` subcommands only if your sudo version supports it).

## Prerequisites

- `sudo`, `visudo`

## Usage

```bash
chmod +x install.sh
./install.sh
sudo visudo -cf /etc/sudoers.d/github-runner-$(whoami)
```

## References

- https://docs.github.com/en/actions/hosting-your-own-runners
