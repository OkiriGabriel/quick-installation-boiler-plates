# Terraform (Windows)

Installs **Terraform** via **winget** (`Hashicorp.Terraform`).

## Configuration

Terraform uses working-directory `.tf` files and backend config — no global secret store. Use:

- Environment: `TF_VAR_*`, `AWS_*`, etc.
- Files: `terraform.tfvars` (gitignored), remote state backend

## Prerequisites

- winget

## Usage

```powershell
cd cloud-terraform
.\install.ps1
terraform version
```

If install fails, run `winget search terraform` and confirm the package id.

## References

- https://developer.hashicorp.com/terraform/install
