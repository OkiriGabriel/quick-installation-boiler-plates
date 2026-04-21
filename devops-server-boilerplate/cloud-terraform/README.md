# Terraform

Adds HashiCorp’s **apt** repository and installs **Terraform** (latest version in that repo).

## Prerequisites

- Ubuntu or Debian (`lsb_release` / `software-properties-common`)
- `curl`, `gnupg`, `sudo`

## Usage

```bash
chmod +x install.sh
./install.sh
terraform version
```

## References

- https://developer.hashicorp.com/terraform/install
