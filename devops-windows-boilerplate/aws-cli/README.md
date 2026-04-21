# AWS CLI (Windows)

Installs **AWS CLI v2** via **winget** (`Amazon.AWSCLI`).

## Configuration (after install)

| Step | Command / location |
|------|---------------------|
| Keys (dev only) | `aws configure` |
| Files | `%UserProfile%\.aws\credentials`, `config` |
| SSO / IAM Identity Center | `aws configure sso` |

Do **not** commit access keys; use IAM roles on EC2/CI where possible.

## Prerequisites

- winget

## Usage

```powershell
cd aws-cli
.\install.ps1
aws --version
aws configure
```

If `winget` cannot find the package, run `winget search aws` and update the `--id` in `install.ps1`.

## References

- https://docs.aws.amazon.com/cli/latest/userguide/getting-started-install.html
