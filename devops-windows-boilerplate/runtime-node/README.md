# Node.js LTS (Windows)

Installs **Node.js LTS** via **winget** (`OpenJS.NodeJS.LTS`).

## Configuration (`install.ps1`)

| Variable | Default | Description |
|----------|---------|-------------|
| `$NodeWingetId` | `OpenJS.NodeJS.LTS` | winget package id |

For **nvm-windows** or **fnm**, install those separately and manage versions per project.

## Prerequisites

- winget

## Usage

```powershell
cd runtime-node
.\install.ps1
node -v
npm -v
```

## References

- https://nodejs.org/
