# Docker Compose plugin

Installs the **Docker Compose v2** plugin (`docker compose`) from apt. On most setups this is already installed with [docker](../docker/README.md).

## Prerequisites

- Ubuntu or Debian with Docker’s apt repo configured, or Docker already installed

## Usage

```bash
chmod +x install.sh
./install.sh
docker compose version
```

## References

- https://docs.docker.com/compose/install/linux/
