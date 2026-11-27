---
name: forgejo-actions-monitor
description: >-
  Monitors, inspects, diagnoses, and controls Forgejo Actions CI/CD workflows
  for eidnoat/reader on https://code.eidnoat.com (ubuntu-latest runner). Use
  after pushing commits, creating CI workflows, checking build/test/APK artifact
  status, fetching failed step logs, or rerunning/cancelling/dispatching runs.
---

# Forgejo Actions CI/CD Monitor

Project-level workflow for monitoring and operating CI/CD pipelines on `https://code.eidnoat.com/eidnoat/reader` (Forgejo `17.0.2`, runner label `ubuntu-latest`).

## Credentials & Security

- The CLI helper [forgejo_actions.py](./scripts/forgejo_actions.py) reads `FORGEJO_BASE_URL`, `FORGEJO_OWNER`, `FORGEJO_REPO`, and `FORGEJO_TOKEN` from:
  1. CLI flags (`--base-url`, `--owner`, `--repo`, `--token`),
  2. environment variables,
  3. local `.env` inside this skill folder (template: [.env.example](./.env.example)),
  4. repository-root `.env`.
- **Never** commit `.env`, print `FORGEJO_TOKEN` in stdout/logs, or hardcode tokens in tracked files.

## Standard CI/CD Monitoring Workflow

Run all commands from the repository root (or pass the path to `./.agents/skills/forgejo-actions-monitor/scripts/forgejo_actions.py`).

### 1. Preflight Connectivity Check

Verify Forgejo API reachability and token permissions before starting CI work:

```bash
.agents/skills/forgejo-actions-monitor/scripts/forgejo_actions.py check
```

### 2. Watch a Pushed Commit Until Completion

Immediately after `git push`, watch the workflow run triggered for `HEAD` (or pass `--sha <commit>` / `--run-id <id>`):

```bash
.agents/skills/forgejo-actions-monitor/scripts/forgejo_actions.py watch --head --interval 5 --timeout 1800
```

- When invoked by an agent via `run_command`, set `WaitMsBeforeAsync` appropriately (e.g. `5000`) and use `NotificationTimeoutSeconds` so long builds run in the background without manual `sleep` polling.
- Exit codes: `0` = `success`, `1` = `failure` or `cancelled`, `2` = `skipped`/other terminal state, `124` = timeout.
- On `failure`, `watch` automatically retrieves the failed job's failed step logs (last 120 lines). Pass `--json` for structured output.

### 3. List Runs, Jobs, and Steps

```bash
# List recent runs (optional: --status failure --limit 20 --ref main)
.agents/skills/forgejo-actions-monitor/scripts/forgejo_actions.py runs

# Inspect a specific run with per-job step breakdown
.agents/skills/forgejo-actions-monitor/scripts/forgejo_actions.py run <run_id>

# List jobs (add --steps to resolve individual step status/numbers)
.agents/skills/forgejo-actions-monitor/scripts/forgejo_actions.py jobs <run_id> --steps
```

### 4. Diagnose Failures & Filter Logs

```bash
# Print failed step logs for all failing jobs in a run
.agents/skills/forgejo-actions-monitor/scripts/forgejo_actions.py failed-logs <run_id> --tail 200

# Inspect a specific job/step or search errors directly
.agents/skills/forgejo-actions-monitor/scripts/forgejo_actions.py logs <job_id> --step 3 --tail 200
.agents/skills/forgejo-actions-monitor/scripts/forgejo_actions.py logs <job_id> --query "error" --ignore-case
```

### 5. Inspect & Download Build Artifacts (e.g. Android APKs)

```bash
.agents/skills/forgejo-actions-monitor/scripts/forgejo_actions.py artifacts --run-id <run_id>
.agents/skills/forgejo-actions-monitor/scripts/forgejo_actions.py download-artifact <artifact_id> --output /tmp/artifact.zip --extract /tmp/artifact
```

### 6. Rerun, Cancel, or Dispatch Workflows

```bash
.agents/skills/forgejo-actions-monitor/scripts/forgejo_actions.py rerun --run-id <run_id>
.agents/skills/forgejo-actions-monitor/scripts/forgejo_actions.py rerun --job-id <job_id>
.agents/skills/forgejo-actions-monitor/scripts/forgejo_actions.py cancel <run_id>
.agents/skills/forgejo-actions-monitor/scripts/forgejo_actions.py dispatch ci.yml --ref main --input build_type=release
```

## Notes for Authoring CI/CD Workflows Here

- Place workflows in `.forgejo/workflows/` (or `.github/workflows/`).
- Target the configured runner label: `runs-on: ubuntu-latest`.
- See [api.md](./references/api.md) for verified Forgejo `17.0.2` endpoint schemas, status enums, and known endpoint caveats.
