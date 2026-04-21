# kubectl (Windows)

Installs **kubectl** via **winget** (`Kubernetes.kubectl`).

## Configuration (after install)

| Item | Notes |
|------|--------|
| `KUBECONFIG` env var | Path to kubeconfig file |
| Default file | `%UserProfile%\.kube\config` |

```powershell
kubectl config use-context <context>
kubectl cluster-info
```

## Prerequisites

- winget

## Usage

```powershell
cd kubernetes-kubectl
.\install.ps1
kubectl version --client
```

If the winget id changes, run `winget search kubectl` and edit `install.ps1`.

## References

- https://kubernetes.io/docs/tasks/tools/install-kubectl-windows/
