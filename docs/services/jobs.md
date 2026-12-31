# Periodic Jobs (`homelab::jobs` / `homelab::job`)

Schedules custom periodic scripts and internal repo-backed runners as systemd `.service` + `.timer` units using a single shared timer template ([`generic.timer.epp`](../../site-modules/homelab/templates/generic.timer.epp)). Every enabled job is automatically monitored by `HomelabSystemdUnitFailed`, checked by `homelab test`, and accessible via the `homelab jobs` CLI.

## Quick Reference

- **Puppet class / defined type:** [`homelab::jobs`](../../site-modules/homelab/manifests/jobs.pp) · [`homelab::job`](../../site-modules/homelab/manifests/job.pp)
- **Default Hiera file(s):** [`data/services/jobs.yaml`](../../data/services/jobs.yaml)
- **Enabled by default:** `true` (with `jobs: {}` empty by default)
- **CLI commands:**
  - `homelab jobs` — list all configured jobs and timer status
  - `homelab jobs <name>` — run a job immediately
  - `homelab jobs <name> --status` — inspect service and timer status
  - `homelab jobs <name> --logs [lines]` — view recent journald output

## Source Types

| `source.type` | Required Fields | Optional Fields | Behavior |
| :--- | :--- | :--- | :--- |
| `'local'` | `path` | — | Executes an existing script on disk in place. |
| `'git'` | `repo_url`, `entrypoint` | `branch` (`'main'`), `install_dir`, `auto_pull` (`true`), `deploy_key_content`, `deploy_key_path`, `ssh_known_hosts` | Clones the repository into `/opt/homelab/jobs/<name>/repo` and runs `git pull --ff-only` before execution when `auto_pull: true`. |
| `'existing_repo'` | `repo_dir`, `entrypoint` | `auto_pull` (`false`) | Executes an entrypoint relative to an already-cloned repository checkout (e.g. `/opt/puppet-homelab-config`). |

### Example Site Override

```yaml
homelab::jobs::jobs:
  nightly_report:
    description: 'Generate custom nightly report'
    source:
      type: 'existing_repo'
      repo_dir: '/opt/puppet-homelab-config'
      entrypoint: 'scripts/report.py'
    schedule: '*-*-* 05:15:00'
    timeout_sec: 300

  custom_git_check:
    description: 'Run private health check from Git'
    source:
      type: 'git'
      repo_url: 'git@github.com:youruser/homelab-checks.git'
      branch: 'main'
      entrypoint: 'check.sh'
      auto_pull: true
    interval: '6h'
    args: ['--strict']
```

## All Configuration Options

| Hiera Key | Puppet Type | Default | Description |
| :--- | :--- | :--- | :--- |
| `homelab::jobs::enabled` | `Boolean` | `true` | Master toggle for custom periodic jobs. |
| `homelab::jobs::jobs` | `Hash[String[1], Hash]` | `{}` | Deep-merged map of job names to job configs (`source`, `schedule` or `interval`, `description`, `enabled`, `args`, `env`, `user`, `working_dir`, `timeout_sec`, `on_boot_sec`, `randomized_delay_sec`, `persistent`, `nice`, `io_scheduling_class`, `protect_home`, `protect_system_strict`, `read_write_paths`, `after_units`, `wants_units`). |

## Notes

- Specify **exactly one** of `schedule` (systemd `OnCalendar=`) or `interval` (systemd `OnUnitActiveSec=` + `OnBootSec=`).
- `homelab::hubitat_diagnostics` delegates its systemd service/timer lifecycle to `homelab::job` (preserving the unit name `homelab-hubitat-diagnostics`).
- All Puppet-managed systemd timers across `homelab::*` share [`generic.timer.epp`](../../site-modules/homelab/templates/generic.timer.epp).

## Related Documentation

[`hubitat.md`](hubitat.md) · [`../RUNBOOK.md`](../RUNBOOK.md)
