# EBS volume reduction

Single source for discovering over-provisioned EBS volumes and swapping them for smaller ones.

Snapshots and the bulk copy run while the instance is live. The only downtime is the final mount or drive-letter swap — minutes, not hours.

Root volumes (`/`) are never reduced by these tools. LVM volumes are detected and skipped.

## Which file to use

| File | Role | When to use |
|------|------|-------------|
| `discovery.sh` | SSM discovery (read-only) | Find running Linux instances and recommended sizes |
| `discovery.yaml` | CloudFormation + Lambda discovery | Same job, scheduled / no laptop required |
| `disk-reporter.yaml` | CloudFormation disk-usage reporter | Attach IAM + collect `df` via SSM into S3 |
| `LINUX.yml` | Ansible SSH audit | Inventory already exists; collect usage + `worth_reducing` |
| `check-ebs.yml` | AWX / Tower audit | Same as `LINUX.yml`, written for job limits and S3 upload |
| `linuxs.sh` | Bash reducer (SSM) | Linux data volumes, instances have SSM |
| `linuxs-ssh.sh` | Bash reducer (SSH) | Linux data volumes, no SSM |
| `ansible-linux-ebs.yml` | Ansible reducer | Linux data volumes from AWX / Tower |
| `rb.sh` | Windows Robocopy reducer | Windows data drives (D:, E:, …) |
| `ebs.sh` | Windows snapshot-swap (legacy) | Do not use — AWS will not create a volume smaller than the snapshot |
| `snapshot-ec2.yaml` | Daily snapshots + 7-day retention | Backup automation, not reduction |

`ebs.sh` and `rb.sh` stay local (gitignored). Copy them from this folder on the machine that runs Windows jobs.

## Pipeline

```
1. Discover          discovery.sh  or  discovery.yaml
2. Audit             LINUX.yml  or  check-ebs.yml
3. Review the CSV    keep only data volumes with worth_reducing = YES
4. Snapshot          automatic in the reducer  (no downtime)
5. Create + format   automatic  (gp3, same AZ)
6. Bulk copy         rsync / Robocopy  (service stays up)
7. Swap + verify     brief downtime  — then detach old volume, do not delete
```

### Do not reduce

| Skip | Why |
|------|-----|
| Root `/` | Needs stop + AMI work, not a data-volume swap |
| Volumes already > 80% used | Need more space, not less |
| `nfs` / `nfs4` / EFS | Not EBS — `df` reports ~8.59e9 GB |
| `/boot`, `/boot/efi` | System partitions |
| LVM (`/dev/mapper/…`) | Breaks the volume group — handle by hand |

Wave order: one pilot host → small volumes → medium → large → LVM last (manual).

## Prerequisites

**Controller:** AWS CLI, Ansible >= 2.12 + `amazon.aws`, Python `boto3` / `botocore`.

**IAM:** `ec2:DescribeInstances`, `ec2:DescribeVolumes`, `ec2:DescribeSnapshots`, `ec2:CreateSnapshot`, `ec2:CreateVolume`, `ec2:AttachVolume`, `ec2:DetachVolume`, `ssm:SendCommand`, `ssm:GetCommandInvocation`, `s3:PutObject`.

**Linux targets:** running, `rsync`, `lsblk` with `SERIAL`, `blkid`, sudo. SSM or SSH, depending on the script.

**Windows targets:** SSM or RDP, Administrator PowerShell, AWS CLI on the controller.

Edit the `CONFIG` block at the top of each script before you run it (`REGION`, `S3_BUCKET`, server map).

## How to run

### 1. Discover (read-only)

```bash
cd ebs-reduction
bash discovery.sh
```

Writes `discovery-<timestamp>/` (`csv`, `json`, `summary.txt`). Needs SSM on every instance.

CloudFormation equivalent:

```bash
aws cloudformation deploy \
  --template-file discovery.yaml \
  --stack-name linux-ebs-discovery \
  --parameter-overrides S3BucketName=your-ebs-reports-bucket \
  --capabilities CAPABILITY_NAMED_IAM
```

### 2. Audit (read-only)

```bash
ansible-playbook LINUX.yml -i inventory/hosts
ansible-playbook LINUX.yml -i inventory/hosts -e "ebs_host_limit=x.x.x.x"
```

AWX: use `check-ebs.yml`. Set **Limit** to one IP, or `ebs_host_limit` / `target_host`.

Reports land under `/tmp/linux_ebs_<job_id>_*.csv` (and S3 if configured).

Act only when **all** of these are true: `worth_reducing = YES`, `volume_role = data`, filesystem is not `nfs4` / `nfs` / `tmpfs` / `vfat`, saving ≥ 1 GB.

### 3. Reduce — Linux

Always dry-run a pilot host first.

```bash
# SSM
bash linuxs.sh --dry-run --wave 1
bash linuxs.sh --wave 1
bash linuxs.sh --server xxxxxx-search12

# SSH (set SSH_USER / SSH_PASS first)
bash linuxs-ssh.sh --dry-run --wave 4
bash linuxs-ssh.sh --server xxxxxx-mongo01

# Ansible / AWX
ansible-playbook ansible-linux-ebs.yml -i inventory/hosts -e "dry_run=true" -e "ebs_host_limit=x.x.x.x"
ansible-playbook ansible-linux-ebs.yml -i inventory/hosts -e "ebs_host_limit=x.x.x.x"
```

Server map format in the bash scripts:

```text
INSTANCE_ID|OLD_VOL_ID|MOUNT|DEVICE|NEW_SIZE_GB|SERVICE|AZ|WAVE|LVM
```

`NEW_SIZE_GB` = `ceil(used_gb * 1.2)` rounded up to the nearest 5 GB. `LVM=1` skips with a printed manual guide.

Phases inside the reducer:

1. Snapshot (reuse if a `CreatedBy=AnsibleEBSReducer` snapshot already exists)
2. Create smaller gp3 volume in the same AZ
3. Attach + format (`xfs`, else `ext4`); wait for NVMe serial
4. Bulk `rsync` in the background — service stays up (8h timeout)
5. Stop service → delta rsync → swap mount → update `/etc/fstab` → start service → detach old volume

`rsync` exit `23` (sockets / pipes skipped) is treated as success. Any other non-zero code aborts the swap.

### 4. Reduce — Windows

AWS will not create a volume **from a snapshot** that is smaller than the snapshot. Shrinking the NTFS partition first does not help — AWS only sees the EBS size. Use Robocopy onto a **new empty** smaller volume (`rb.sh`).

```bash
bash rb.sh --dry-run --server DB1
bash rb.sh --server DB1
bash check.sh --server DB1    # if you keep a local verifier
```

Two Robocopy passes: bulk while the app is up, then delta after the service stop. Swap drive letters (`D:` → `Z:`, new volume → `D:`), start the service, detach the old volume after it has been healthy for at least 30 minutes.

Robocopy exit `0–3` is OK. `4` needs a look. `8+` — do not swap.

Run long jobs in `tmux` so a CloudShell disconnect does not kill them.

## LVM (manual)

The reducers skip `/dev/mapper/*`. Safer path: new volume → rsync → `pvcreate` / `vgcreate` / `lvcreate` → fstab → detach old. In-place `pvmove` + `vgreduce` only with a Linux admin.

## Verify after swap

```bash
df -h
systemctl status docker          # or the service you stopped
cat /etc/fstab
sudo mount -a                    # must be silent
aws ec2 describe-volumes --volume-ids vol-old --query "Volumes[0].State" --output text
# expected: available
```

On Windows: `Get-PSDrive D`, `Get-Service YourAppService`, Application event log.

Always run `mount -a` before you reboot. A bad fstab UUID puts the instance into emergency mode.

## Rollback

Old volumes are detached, never deleted.

```bash
systemctl stop docker
umount /opt/data
aws ec2 detach-volume --volume-id vol-new
aws ec2 attach-volume --volume-id vol-old --instance-id i-xxxx --device /dev/xvdf
mount /dev/xvdf /opt/data
# restore the old fstab UUID
systemctl start docker
```

Delete old volumes only after the new ones have been healthy for several days.

## Known issues

1. **Jinja2 has no `continue`.** Wrap the loop body in `{% if not skip %}…{% endif %}`.
2. **EFS shows as 8.59e9 GB.** Skip `nfs` / `nfs4` in the audit template.
3. **`volume_id = unknown` on NVMe.** Match `lsblk --serial` to the volume id with dashes stripped (first 20 chars). Built into the reducers.
4. **Root flagged YES.** Guard `mountpoint == '/'` → `volume_role = root` → never YES.
5. **Device missing after attach.** Retry `lsblk` 6 × 10s before failing.
6. **LVM swap looks fine, then containers die.** Device path contains `/dev/mapper/` — skip.
7. **rsync 23.** Special files skipped — OK.
8. **Service will not start after swap.** Usually fstab UUID, missing mount, or Docker data on an unmounted path. `blkid` + `mount -a`.
9. **Emergency mode after reboot.** Wrong fstab UUID. Fix via serial console or rescue volume.
10. **Windows app cannot find data.** Hardcoded `D:\` in config or registry — update the path or add a junction.

## Safety

- Dry-run a non-prod host, then one live pilot, then a wave.
- Never point these playbooks at root volumes.
- Never set `lvm: false` on an LVM device.
- Re-runs are idempotent (reuse snapshot / replacement volume).
- A snapshot is taken before any data move.
- Keep old volumes until you have verified production.

## License

[MIT](../LICENSE)
