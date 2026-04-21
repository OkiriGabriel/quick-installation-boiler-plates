# kubectl

Installs **kubectl** for Linux **amd64** or **arm64** from `dl.k8s.io`.

## Configuration

| Variable | Default | Description |
|----------|---------|-------------|
| `KUBECTL_VERSION` | `stable` | `stable` or an exact version tag, e.g. `v1.31.0` |

### Example (pin client version)

```bash
export KUBECTL_VERSION='v1.31.0'
./install.sh
```

### Cluster access

After install, point kubectl at a cluster:

```bash
# Example: copy kubeconfig from control plane or cloud provider
export KUBECONFIG=~/.kube/config
kubectl cluster-info
```

## Prerequisites

- `curl`, `sudo`

## Usage

```bash
chmod +x install.sh
./install.sh
```

## References

- https://kubernetes.io/docs/tasks/tools/install-kubectl-linux/
