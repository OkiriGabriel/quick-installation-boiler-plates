# s3cmd

Installs **s3cmd** from apt. Credentials and endpoints are **not** set by the script.

## Configuration

### Interactive (recommended first time)

```bash
s3cmd --configure
```

This writes `~/.s3cfg`.

### Minimal `~/.s3cfg` fields (S3-compatible providers vary)

| Setting | Example / notes |
|---------|-----------------|
| `access_key` | API access key |
| `secret_key` | API secret key |
| `host_base` | e.g. `s3.amazonaws.com` or your provider endpoint |
| `host_bucket` | Often `%(bucket)s.s3.amazonaws.com` or provider-specific |
| `signature_v2` / `signature_v4` | Match provider requirements |

### Test

```bash
s3cmd ls
```

## Prerequisites

- Ubuntu/Debian, `sudo`

## Usage

```bash
chmod +x install.sh
./install.sh
s3cmd --configure
```

## References

- https://s3tools.org/s3cmd
