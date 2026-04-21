# Python 3 (Windows)

Installs **Python 3** via **winget** (default id in script: `Python.Python.3.12`).

## Configuration (`install.ps1`)

| Variable | Default | Description |
|----------|---------|-------------|
| `$PythonWingetId` | `Python.Python.3.12` | Change after `winget search Python.Python` |

Use **venv** per project: `python -m venv .venv`

## Prerequisites

- winget

## Usage

```powershell
cd runtime-python
.\install.ps1
py -3 --version
```

## References

- https://docs.python.org/3/using/windows.html
