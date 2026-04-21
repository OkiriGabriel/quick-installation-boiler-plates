# Docker Engine

Installs **Docker Engine**, CLI, containerd, Buildx, and Compose v2 plugin using Docker’s **current** [Ubuntu apt instructions](https://docs.docker.com/engine/install/ubuntu/): `docker.asc` keyring and `docker.sources` (DEB822).

Installs the **latest** packages from Docker’s `stable` repository (`apt install docker-ce ...`).

## Prerequisites

- Supported Ubuntu x86_64/arm64 (see Docker docs)
- `sudo`

## Usage

```bash
chmod +x install.sh
./install.sh
# Log out and back in, then:
docker run --rm hello-world
```

## References

- https://docs.docker.com/engine/install/ubuntu/
- https://docs.docker.com/engine/install/linux-postinstall/
