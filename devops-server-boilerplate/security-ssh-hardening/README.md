# SSH hardening (notes)

Does **not** change the server automatically. Review and apply settings manually.

## Configuration

| Variable | Default | Description |
|----------|---------|-------------|
| `SSH_ALLOW_USERS` | `yourdeployuser` | Printed in the suggested snippet as `AllowUsers` |

Export before running: `SSH_ALLOW_USERS='alice bob' ./install.sh`

## Recommended configuration

Typical additions under `/etc/ssh/sshd_config.d/99-hardening.conf`:

| Setting | Suggested value | Notes |
|---------|-----------------|--------|
| `PermitRootLogin` | `no` | Use sudo instead |
| `PasswordAuthentication` | `no` | Keys only, after keys work |
| `PubkeyAuthentication` | `yes` | Default on most systems |
| `AllowUsers` | `youruser` | Limit who may SSH in |

### Apply safely

1. Keep **two** SSH sessions open.
2. Edit config, then: `sudo sshd -t` and `sudo systemctl reload ssh` (or `ssh` service name on your distro).
3. Test a **new** login before closing old sessions.

## Optional: match install script pattern

You can copy the snippet printed by `install.sh` into a file under `/etc/ssh/sshd_config.d/` and reload `sshd`.

## Usage

```bash
chmod +x install.sh
./install.sh
```

## References

- https://www.openssh.com/manual/sshd_config.html
