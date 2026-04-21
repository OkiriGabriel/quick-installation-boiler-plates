# restic

Installs **restic** from the **latest** GitHub release (or a pinned version).

## Configuration

| Variable | Default | Description |
|----------|---------|-------------|
| `RESTIC_VERSION` | *(empty)* | If empty, resolves latest tag via GitHub API; if set, e.g. `0.17.0` |

### Repository initialization (examples)

**Local directory:**

```bash
export RESTIC_PASSWORD='strong-encryption-password'
restic -r /backup/restic-repo init
```

**Environment for backups:**

| Variable | Purpose |
|----------|---------|
| `RESTIC_PASSWORD` or `RESTIC_PASSWORD_FILE` | Encryption password |
| `RESTIC_REPOSITORY` | Default repo URL/path |

**S3 (example):**

```bash
export AWS_ACCESS_KEY_ID='...'
export AWS_SECRET_ACCESS_KEY='...'
restic -r s3:s3.amazonaws.com/my-bucket/restic init
```

See [restic backends](https://restic.readthedocs.io/en/latest/030_preparing_a_new_repo.html).

## Prerequisites

- `sudo`, `curl`, `jq`, `bzip2` (script installs jq/bzip2)

## Usage

```bash
chmod +x install.sh
./install.sh
```

## References

- https://restic.readthedocs.io/
