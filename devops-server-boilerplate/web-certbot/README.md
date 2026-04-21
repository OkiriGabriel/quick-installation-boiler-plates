# Certbot (Nginx)

Installs **Certbot** and the **python3-certbot-nginx** plugin. The script **does not** obtain a certificate automatically; it prints the recommended command using your CONFIG.

## Configuration

Edit **`install.sh`** (CONFIG block) or export:

| Variable | Default | Description |
|----------|---------|-------------|
| `CERTBOT_EMAIL` | `you@example.com` | ACME account / expiry email |
| `CERTBOT_DOMAINS` | `example.com www.example.com` | Space-separated FQDNs (DNS must point to this server) |

### After install

1. Ensure Nginx serves those hostnames (server_name) on port 80.
2. Run the printed command, for example:

```bash
sudo certbot --nginx --non-interactive --agree-tos -m 'you@example.com' -d example.com -d www.example.com
```

Or omit `--non-interactive` the first time to answer prompts.

### Renewal

Certbot usually installs a systemd timer or cron entry. Test with:

```bash
sudo certbot renew --dry-run
```

## Prerequisites

- Ubuntu/Debian, `sudo`
- DNS A/AAAA records for your domains

## Usage

```bash
chmod +x install.sh
./install.sh
```

## References

- https://certbot.eff.org/instructions
