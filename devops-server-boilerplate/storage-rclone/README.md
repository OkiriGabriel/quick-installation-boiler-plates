# rclone

Installs **rclone** using the official install script (**latest** release).

## Configuration

After install, define remotes interactively or by editing the config file.

| Step | Command / file |
|------|------------------|
| Interactive wizard | `rclone config` |
| Config file | `~/.config/rclone/rclone.conf` (permissions: user-only) |

### Example: S3 remote (outline)

```bash
rclone config
# n) New remote → name → s3 → provider → region → credentials
```

Use [backend docs](https://rclone.org/docs/) for your provider (S3, Google Drive, SFTP, etc.).

## Prerequisites

- `curl`, `sudo`

## Usage

```bash
chmod +x install.sh
./install.sh
rclone config
```

## References

- https://rclone.org/install/
- https://rclone.org/docs/
