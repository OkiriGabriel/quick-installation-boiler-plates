# UFW

Installs **ufw**, allows **OpenSSH** and **Nginx Full**, optional extra ports, and optionally enables the firewall.

## Configuration

| Variable | Default | Description |
|----------|---------|-------------|
| `UFW_AUTO_ENABLE` | `false` | Set to `true` to run `ufw --force enable` at end (risk of lockout if SSH wrong) |
| `EXTRA_UFW_ALLOW` | *(empty)* | Space-separated rules passed to `ufw allow`, e.g. `8080/tcp 8443/tcp` |

### Safe workflow

1. Run with defaults (`UFW_AUTO_ENABLE=false`): rules are added but firewall may stay inactive depending on prior state.
2. **From a second SSH session**, verify you can still connect.
3. Enable manually: `sudo ufw --force enable`  
   Or re-run: `UFW_AUTO_ENABLE=true ./install.sh`

### Example (app port + enable)

```bash
export EXTRA_UFW_ALLOW='8080/tcp'
export UFW_AUTO_ENABLE='true'
./install.sh
```

## Prerequisites

- Ubuntu/Debian, `sudo`

## Usage

```bash
chmod +x install.sh
./install.sh
```

## References

- https://help.ubuntu.com/community/UFW
