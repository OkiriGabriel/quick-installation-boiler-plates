# GitLab Runner

Installs **GitLab Runner** from the official package repository (latest runner version available from that repo).

## Configuration

Registration is **not** automated in the script (tokens are secret). Use the GitLab UI: **Settings → CI/CD → Runners**.

### Interactive registration

```bash
sudo gitlab-runner register
```

You will need:

| Input | Where to find it |
|-------|-------------------|
| GitLab URL | e.g. `https://gitlab.com/` or your self-managed URL |
| Registration token | Project or group runner token |
| Executor | Often `docker` or `shell` |

### Non-interactive example (adapt tags and executor)

```bash
sudo gitlab-runner register \
  --non-interactive \
  --url "https://gitlab.com/" \
  --registration-token "YOUR_TOKEN" \
  --executor "docker" \
  --docker-image "alpine:latest" \
  --description "my-runner"
```

Set `GITLAB_URL` in `install.sh` CONFIG as a reminder only; the register command still needs a token from GitLab.

## Prerequisites

- Ubuntu/Debian, `curl`, `sudo`

## Usage

```bash
chmod +x install.sh
./install.sh
sudo gitlab-runner register
```

## References

- https://docs.gitlab.com/runner/register/
