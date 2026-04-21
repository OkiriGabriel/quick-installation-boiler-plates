# Ruby (rbenv)

Installs **rbenv** and **ruby-build**, optionally installs and sets a Ruby version.

## Configuration

| Variable | Default | Description |
|----------|---------|-------------|
| `RUBY_VERSION` | *(empty)* | If set (e.g. `3.3.6`), runs `rbenv install -s` and `rbenv global` |

List versions: `rbenv install -l` or [Ruby downloads](https://www.ruby-lang.org/en/downloads/).

### Example

```bash
export RUBY_VERSION='3.3.6'
./install.sh
```

Or install manually after the script:

```bash
rbenv install 3.3.6
rbenv global 3.3.6
```

## Prerequisites

- Non-root user with home directory
- Build dependencies (installed by script)

## Usage

```bash
chmod +x install.sh
./install.sh
```

## References

- https://github.com/rbenv/rbenv
