# Forgejo Actions API Reference (`code.eidnoat.com`)

Verified against Forgejo `17.0.2+gitea-1.22.0` on `https://code.eidnoat.com`.

## Authentication

- Header: `Authorization: token <FORGEJO_TOKEN>`
- Repository prefix: `/api/v1/repos/{owner}/{repo}`

## Status Lifecycle

- **In-progress (non-terminal)**: `waiting`, `running`, `blocked`, `unknown`
- **Terminal**: `success`, `failure`, `cancelled`, `skipped`

## Verified Endpoints

| Operation | Method & Path | Notes / Key Query Params |
| :--- | :--- | :--- |
| Server version | `GET /api/v1/version` | Returns `{"version": "..."}` (no auth required) |
| Repo metadata | `GET /api/v1/repos/{owner}/{repo}` | Confirms access, `default_branch`, `empty` |
| List runs | `GET .../actions/runs` | `page`, `limit`, `event`, `status`, `run_number`, `head_sha`, `ref`, `workflow_id`; returns `{"total_count", "workflow_runs": [...]}` |
| Get run | `GET .../actions/runs/{run_id}` | Returns `ActionRun` (`id`, `index_in_repo`, `status`, `workflow_id`, `commit_sha`, `prettyref`, `duration`, `html_url`) |
| List jobs in run | `GET .../actions/runs/{run_id}/jobs` | Returns `[ActionRunJob]`; **does NOT populate `steps`** |
| Get single job | `GET .../actions/jobs/{job_id}` | Populates `steps`: `number=0` is `Set up job`, `1..N` are YAML steps, last is `Complete job` |
| Job logs | `GET .../actions/jobs/{job_id}/logs` | Plaintext by default; params: `attempt`, `step`, `q`, `qi`, `format=ndjson` |
| Run logs zip | `GET .../actions/runs/{run_id}/logs` | Downloads zip containing plaintext logs for all jobs |
| Run artifacts | `GET .../actions/runs/{run_id}/artifacts` | Optional `name`, `page`, `limit`; returns `[ActionArtifact]` |
| Repo artifacts | `GET .../actions/artifacts` | Optional `name`, `page`, `limit` |
| Download artifact | `GET .../actions/artifacts/{artifact_id}/zip` | Returns zip binary |
| Rerun run / job | `POST .../actions/runs/{run_id}/rerun` / `.../jobs/{job_id}/rerun` | Reruns completed run or job |
| Cancel run | `POST .../actions/runs/{run_id}/cancel` | Cancels `waiting`/`running` run |
| Dispatch workflow | `POST .../actions/workflows/{workflowfilename}/dispatches` | Body: `{"ref": "main", "inputs": {...}}` |

## Known Endpoint Caveats on This Instance

- `GET .../actions/workflows` returns `404` on Forgejo `17.0.2`. Discover workflow IDs from `workflow_id` on `runs` or from `.forgejo/workflows/` / `.github/workflows/`.
- `GET /api/v1/user/actions/runners` and `GET /api/v1/admin/actions/runners` return `403` for the repository-scoped token (`read:user` / `read:admin` not granted). Do not depend on runner-listing endpoints in automated checks.
