# AWS CLI v2

Installs the **current** AWS CLI v2 zip bundle for your CPU architecture.

## Configuration (after install)

The installer does not store secrets. Configure the CLI using one of:

| Method | What to do |
|--------|------------|
| Interactive | `aws configure` — access key, secret, default region, output format |
| Files | `~/.aws/credentials` and `~/.aws/config` |
| Environment | `AWS_ACCESS_KEY_ID`, `AWS_SECRET_ACCESS_KEY`, `AWS_DEFAULT_REGION`, `AWS_PROFILE` |
| IAM role | On EC2/ECS/EKS, use instance/task roles (no static keys) |

### Minimal `~/.aws/credentials` (example)

```ini
[default]
aws_access_key_id = AKIA...
aws_secret_access_key = ...
```

### Minimal `~/.aws/config` (example)

```ini
[default]
region = eu-west-1
output = json
```

## Prerequisites

- `sudo`, `unzip`

## Usage

```bash
chmod +x install.sh
./install.sh
aws configure
```

## References

- https://docs.aws.amazon.com/cli/latest/userguide/getting-started-install.html
