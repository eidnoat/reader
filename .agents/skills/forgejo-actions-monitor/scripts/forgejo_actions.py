#!/usr/bin/env python3
"""Forgejo Actions CI/CD monitor & control CLI (stdlib-only)."""

from __future__ import annotations

import argparse
import json
import os
import subprocess
import sys
import time
import urllib.error
import urllib.parse
import urllib.request
import zipfile
from dataclasses import dataclass
from pathlib import Path
from typing import Any

DEFAULT_BASE_URL = "https://code.eidnoat.com"
DEFAULT_OWNER = "eidnoat"
DEFAULT_REPO = "reader"

TERMINAL_STATUSES = {"success", "failure", "cancelled", "skipped"}
IN_PROGRESS_STATUSES = {"waiting", "running", "blocked", "unknown"}


class ForgejoApiError(RuntimeError):
    """Raised on HTTP or transport errors without leaking secrets."""

    def __init__(self, message: str, status: int | None = None, body: str = "") -> None:
        super().__init__(message)
        self.status = status
        self.body = body


@dataclass(frozen=True)
class Config:
    base_url: str
    owner: str
    repo: str
    token: str


def _parse_env_file(path: Path) -> dict[str, str]:
    values: dict[str, str] = {}
    if not path.is_file():
        return values
    try:
        for raw_line in path.read_text(encoding="utf-8").splitlines():
            line = raw_line.strip()
            if not line or line.startswith("#") or "=" not in line:
                continue
            key, val = line.split("=", 1)
            key = key.strip()
            val = val.strip()
            if len(val) >= 2 and val[0] == val[-1] and val[0] in ("'", '"'):
                val = val[1:-1]
            if key:
                values[key] = val
    except OSError:
        return {}
    return values


def _resolve_config(args: argparse.Namespace) -> Config:
    skill_root = Path(__file__).resolve().parent.parent
    skill_env = _parse_env_file(skill_root / ".env")
    repo_env: dict[str, str] = {}
    parents = Path(__file__).resolve().parents
    if len(parents) > 4:
        repo_env = _parse_env_file(parents[4] / ".env")

    def pick(arg_val: str | None, env_key: str, default: str = "") -> str:
        if arg_val:
            return arg_val.strip()
        if os.environ.get(env_key):
            return os.environ[env_key].strip()
        if skill_env.get(env_key):
            return skill_env[env_key].strip()
        if repo_env.get(env_key):
            return repo_env[env_key].strip()
        return default

    base_url = pick(getattr(args, "base_url", None), "FORGEJO_BASE_URL", DEFAULT_BASE_URL).rstrip("/")
    owner = pick(getattr(args, "owner", None), "FORGEJO_OWNER", DEFAULT_OWNER)
    repo = pick(getattr(args, "repo", None), "FORGEJO_REPO", DEFAULT_REPO)
    token = pick(getattr(args, "token", None), "FORGEJO_TOKEN", "")

    if not token:
        example_path = skill_root / ".env.example"
        print(
            "Error: Forgejo API token not configured. "
            f"Set FORGEJO_TOKEN or copy {example_path} to {skill_root / '.env'}.",
            file=sys.stderr,
        )
        sys.exit(2)

    return Config(base_url=base_url, owner=owner, repo=repo, token=token)


class ForgejoClient:
    def __init__(self, cfg: Config, timeout: float = 30.0) -> None:
        self.cfg = cfg
        self.timeout = timeout

    def _build_url(self, path: str, query: dict[str, Any] | None = None) -> str:
        base = f"{self.cfg.base_url}/api/v1{path}"
        if not query:
            return base
        pairs: list[tuple[str, str]] = []
        for k, v in query.items():
            if v is None:
                continue
            if isinstance(v, (list, tuple)):
                for item in v:
                    if item is not None:
                        pairs.append((k, str(item)))
            elif isinstance(v, bool):
                pairs.append((k, "true" if v else "false"))
            else:
                pairs.append((k, str(v)))
        if not pairs:
            return base
        return f"{base}?{urllib.parse.urlencode(pairs)}"

    def request_bytes(
        self,
        method: str,
        path: str,
        *,
        query: dict[str, Any] | None = None,
        json_body: dict[str, Any] | None = None,
        auth: bool = True,
        accept: str = "application/json",
    ) -> tuple[int, bytes, dict[str, str]]:
        url = self._build_url(path, query)
        upper_method = method.upper()
        headers = {"Accept": accept, "User-Agent": "forgejo-actions-monitor/1.0"}
        if auth:
            headers["Authorization"] = f"token {self.cfg.token}"
        data: bytes | None = None
        if json_body is not None:
            data = json.dumps(json_body).encode("utf-8")
            headers["Content-Type"] = "application/json"

        retryable = upper_method in ("GET", "HEAD")
        retry_delays = (2, 4, 8, 16)
        max_attempts = (len(retry_delays) + 1) if retryable else 1

        for attempt in range(max_attempts):
            req = urllib.request.Request(url, data=data, headers=headers, method=upper_method)
            try:
                with urllib.request.urlopen(req, timeout=self.timeout) as resp:
                    return resp.status, resp.read(), dict(resp.headers.items())
            except urllib.error.HTTPError as err:
                raw = b""
                try:
                    raw = err.read()
                except OSError:
                    pass
                detail = raw.decode("utf-8", errors="replace").strip()
                if retryable and err.code in (429, 502, 503, 504) and attempt < len(retry_delays):
                    time.sleep(retry_delays[attempt])
                    continue
                msg = f"HTTP {err.code} {upper_method} {path}"
                if detail:
                    msg = f"{msg}: {detail[:500]}"
                raise ForgejoApiError(msg, status=err.code, body=detail) from None
            except urllib.error.URLError as err:
                if retryable and attempt < len(retry_delays):
                    time.sleep(retry_delays[attempt])
                    continue
                raise ForgejoApiError(f"Network error calling {path}: {err.reason}") from None

        raise ForgejoApiError(f"Exhausted retries calling {path}")

    def request_json(
        self,
        method: str,
        path: str,
        *,
        query: dict[str, Any] | None = None,
        json_body: dict[str, Any] | None = None,
        auth: bool = True,
    ) -> Any:
        status, raw, _ = self.request_bytes(
            method, path, query=query, json_body=json_body, auth=auth, accept="application/json"
        )
        if status == 204 or not raw.strip():
            return {"status": status, "ok": True}
        try:
            return json.loads(raw.decode("utf-8"))
        except json.JSONDecodeError as exc:
            raise ForgejoApiError(f"Invalid JSON from {path}: {exc}") from None

    def request_text(
        self,
        path: str,
        *,
        query: dict[str, Any] | None = None,
        accept: str = "text/plain, application/x-ndjson, */*",
    ) -> str:
        _, raw, _ = self.request_bytes("GET", path, query=query, auth=True, accept=accept)
        return raw.decode("utf-8", errors="replace")

    def repo_prefix(self) -> str:
        o = urllib.parse.quote(self.cfg.owner, safe="")
        r = urllib.parse.quote(self.cfg.repo, safe="")
        return f"/repos/{o}/{r}"

    def get_version(self) -> dict[str, Any]:
        res = self.request_json("GET", "/version", auth=False)
        return res if isinstance(res, dict) else {"raw": res}

    def get_repo(self) -> dict[str, Any]:
        res = self.request_json("GET", self.repo_prefix())
        return res if isinstance(res, dict) else {"raw": res}

    def list_runs(
        self,
        *,
        limit: int = 10,
        page: int = 1,
        status: list[str] | None = None,
        event: list[str] | None = None,
        ref: str | None = None,
        sha: str | None = None,
        workflow: str | None = None,
        run_number: int | None = None,
    ) -> tuple[int, list[dict[str, Any]]]:
        query = {
            "page": page,
            "limit": limit,
            "status": status,
            "event": event,
            "ref": ref,
            "head_sha": sha,
            "workflow_id": workflow,
            "run_number": run_number,
        }
        data = self.request_json("GET", f"{self.repo_prefix()}/actions/runs", query=query)
        if isinstance(data, list):
            return len(data), [x for x in data if isinstance(x, dict)]
        if isinstance(data, dict):
            runs = data.get("workflow_runs") or data.get("runs") or []
            total = int(data.get("total_count", len(runs)))
            return total, [x for x in runs if isinstance(x, dict)]
        return 0, []

    def get_run(self, run_id: int) -> dict[str, Any]:
        data = self.request_json("GET", f"{self.repo_prefix()}/actions/runs/{run_id}")
        return data if isinstance(data, dict) else {}

    def list_run_jobs(self, run_id: int) -> list[dict[str, Any]]:
        data = self.request_json("GET", f"{self.repo_prefix()}/actions/runs/{run_id}/jobs")
        return _extract_list(data, ("jobs", "workflow_jobs"))

    def get_job(self, job_id: int) -> dict[str, Any]:
        data = self.request_json("GET", f"{self.repo_prefix()}/actions/jobs/{job_id}")
        return data if isinstance(data, dict) else {}

    def get_job_logs(
        self,
        job_id: int,
        *,
        step: int | None = None,
        attempt: int | None = None,
        query_str: str | None = None,
        ignore_case: bool = False,
        ndjson: bool = False,
    ) -> str:
        q = {
            "step": step,
            "attempt": attempt,
            "q": query_str,
            "qi": True if (query_str and ignore_case) else None,
            "format": "ndjson" if ndjson else None,
        }
        return self.request_text(f"{self.repo_prefix()}/actions/jobs/{job_id}/logs", query=q)

    def list_artifacts(
        self, *, run_id: int | None = None, name: str | None = None, page: int = 1, limit: int = 50
    ) -> list[dict[str, Any]]:
        path = (
            f"{self.repo_prefix()}/actions/runs/{run_id}/artifacts"
            if run_id is not None
            else f"{self.repo_prefix()}/actions/artifacts"
        )
        data = self.request_json("GET", path, query={"name": name, "page": page, "limit": limit})
        return _extract_list(data, ("artifacts",))

    def download_artifact_zip(self, artifact_id: int) -> bytes:
        _, raw, _ = self.request_bytes(
            "GET",
            f"{self.repo_prefix()}/actions/artifacts/{artifact_id}/zip",
            accept="application/zip, application/octet-stream, */*",
        )
        return raw

    def rerun_run(self, run_id: int) -> Any:
        return self.request_json("POST", f"{self.repo_prefix()}/actions/runs/{run_id}/rerun")

    def rerun_job(self, job_id: int) -> Any:
        return self.request_json("POST", f"{self.repo_prefix()}/actions/jobs/{job_id}/rerun")

    def cancel_run(self, run_id: int) -> Any:
        return self.request_json("POST", f"{self.repo_prefix()}/actions/runs/{run_id}/cancel")

    def dispatch_workflow(
        self, workflow_filename: str, ref: str, inputs: dict[str, str] | None = None
    ) -> Any:
        wf = urllib.parse.quote(workflow_filename, safe="")
        body: dict[str, Any] = {"ref": ref}
        if inputs:
            body["inputs"] = inputs
        return self.request_json(
            "POST", f"{self.repo_prefix()}/actions/workflows/{wf}/dispatches", json_body=body
        )


def _extract_list(data: Any, candidate_keys: tuple[str, ...]) -> list[dict[str, Any]]:
    if isinstance(data, list):
        return [x for x in data if isinstance(x, dict)]
    if isinstance(data, dict):
        for k in candidate_keys:
            val = data.get(k)
            if isinstance(val, list):
                return [x for x in val if isinstance(x, dict)]
    return []


def _format_duration(ns_or_sec: Any) -> str:
    if ns_or_sec is None:
        return "-"
    try:
        val = int(ns_or_sec)
    except (TypeError, ValueError):
        return str(ns_or_sec)
    if val <= 0:
        return "0s"
    # Forgejo ActionRun.duration is time.Duration (nanoseconds) when large, or seconds if small.
    secs = val // 1_000_000_000 if val > 100_000_000 else val
    mins, rem = divmod(secs, 60)
    hrs, mins = divmod(mins, 60)
    if hrs:
        return f"{hrs}h{mins}m{rem}s"
    if mins:
        return f"{mins}m{rem}s"
    return f"{rem}s"


def _print_table(headers: list[str], rows: list[list[str]]) -> None:
    if not rows:
        return
    widths = [len(h) for h in headers]
    for row in rows:
        for i, cell in enumerate(row):
            widths[i] = max(widths[i], len(cell))
    fmt = "  ".join(f"{{:<{w}}}" for w in widths)
    print(fmt.format(*headers))
    print(fmt.format(*("-" * w for w in widths)))
    for row in rows:
        print(fmt.format(*row))


def _tail_lines(text: str, tail: int | None) -> str:
    if tail is None or tail <= 0:
        return text
    lines = text.splitlines()
    if len(lines) <= tail:
        return text
    omitted = len(lines) - tail
    return f"... ({omitted} earlier lines omitted) ...\n" + "\n".join(lines[-tail:])


def _git_head_sha() -> str:
    try:
        out = subprocess.check_output(
            ["git", "rev-parse", "HEAD"], stderr=subprocess.DEVNULL, text=True
        ).strip()
        if out:
            return out
    except (OSError, subprocess.CalledProcessError):
        pass
    raise ForgejoApiError("Could not resolve `git rev-parse HEAD` in current directory.")


def _collect_failed_logs(
    client: ForgejoClient, run_id: int, tail: int = 120
) -> list[dict[str, Any]]:
    jobs = client.list_run_jobs(run_id)
    target_jobs = [j for j in jobs if j.get("status") == "failure"]
    if not target_jobs:
        target_jobs = [j for j in jobs if j.get("status") not in ("success", "skipped")]
    if not target_jobs:
        target_jobs = jobs

    collected: list[dict[str, Any]] = []
    for summary in target_jobs:
        job_id = summary.get("id")
        if not isinstance(job_id, int):
            continue
        detail = client.get_job(job_id)
        steps = detail.get("steps") if isinstance(detail.get("steps"), list) else []
        failed_steps = [
            s for s in steps if isinstance(s, dict) and s.get("status") == "failure"
        ]
        entries: list[dict[str, Any]] = []
        for step in failed_steps:
            step_num = step.get("number")
            log_text = ""
            if isinstance(step_num, int):
                try:
                    log_text = client.get_job_logs(job_id, step=step_num)
                except ForgejoApiError:
                    log_text = ""
            if log_text.strip():
                entries.append(
                    {
                        "step_number": step_num,
                        "step_name": step.get("name", ""),
                        "status": step.get("status", ""),
                        "log": _tail_lines(log_text, tail),
                    }
                )
        if not entries:
            try:
                full_log = client.get_job_logs(job_id)
            except ForgejoApiError as err:
                full_log = f"<failed to fetch job log: {err}>"
            entries.append(
                {
                    "step_number": None,
                    "step_name": "(full job log)",
                    "status": detail.get("status", summary.get("status", "")),
                    "log": _tail_lines(full_log, tail),
                }
            )
        collected.append(
            {
                "job_id": job_id,
                "job_name": detail.get("name") or summary.get("name") or f"job-{job_id}",
                "status": detail.get("status") or summary.get("status") or "unknown",
                "entries": entries,
            }
        )
    return collected


def _print_failed_logs(collected: list[dict[str, Any]]) -> None:
    if not collected:
        print("No jobs found for failed log inspection.")
        return
    for job in collected:
        print(f"\n=== Job #{job['job_id']} {job['job_name']} [{job['status']}] ===")
        for entry in job["entries"]:
            step_label = (
                f"step {entry['step_number']}: {entry['step_name']}"
                if entry["step_number"] is not None
                else entry["step_name"]
            )
            print(f"--- {step_label} [{entry['status']}] ---")
            print(entry["log"].rstrip())


def cmd_check(client: ForgejoClient, args: argparse.Namespace) -> int:
    version = client.get_version()
    repo = client.get_repo()
    total_runs, runs = client.list_runs(limit=1)
    payload = {
        "base_url": client.cfg.base_url,
        "forgejo_version": version.get("version"),
        "repository": repo.get("full_name"),
        "default_branch": repo.get("default_branch"),
        "empty": repo.get("empty"),
        "private": repo.get("private"),
        "total_workflow_runs": total_runs,
        "latest_run_id": runs[0].get("id") if runs else None,
        "latest_run_status": runs[0].get("status") if runs else None,
    }
    if args.json:
        print(json.dumps(payload, indent=2, ensure_ascii=False))
        return 0
    print(f"Forgejo Version : {payload['forgejo_version']}")
    print(f"Repository      : {payload['repository']} (default_branch={payload['default_branch']}, empty={payload['empty']})")
    print(f"Workflow Runs   : {payload['total_workflow_runs']}")
    if runs:
        print(f"Latest Run      : #{payload['latest_run_id']} [{payload['latest_run_status']}]")
    return 0


def cmd_runs(client: ForgejoClient, args: argparse.Namespace) -> int:
    total, runs = client.list_runs(
        limit=args.limit,
        page=args.page,
        status=args.status,
        event=args.event,
        ref=args.ref,
        sha=args.sha,
        workflow=args.workflow,
        run_number=args.run_number,
    )
    if args.json:
        print(json.dumps({"total_count": total, "workflow_runs": runs}, indent=2, ensure_ascii=False))
        return 0
    if not runs:
        print(f"No workflow runs found for {client.cfg.owner}/{client.cfg.repo} (total_count={total}).")
        return 0
    rows: list[list[str]] = []
    for r in runs:
        sha = str(r.get("commit_sha") or "")[:7]
        title = str(r.get("title") or "").replace("\n", " ")[:48]
        rows.append(
            [
                str(r.get("id", "")),
                str(r.get("index_in_repo", "")),
                str(r.get("status", "")),
                str(r.get("workflow_id", "")),
                str(r.get("prettyref", "")),
                sha,
                str(r.get("event", "")),
                _format_duration(r.get("duration")),
                title,
            ]
        )
    print(f"Showing {len(runs)} of {total} workflow runs for {client.cfg.owner}/{client.cfg.repo}:")
    _print_table(["ID", "RUN#", "STATUS", "WORKFLOW", "REF", "SHA", "EVENT", "DURATION", "TITLE"], rows)
    return 0


def cmd_run(client: ForgejoClient, args: argparse.Namespace) -> int:
    run = client.get_run(args.run_id)
    jobs = client.list_run_jobs(args.run_id)
    detailed_jobs: list[dict[str, Any]] = []
    if args.steps:
        for j in jobs:
            jid = j.get("id")
            detailed_jobs.append(client.get_job(jid) if isinstance(jid, int) else j)
    else:
        detailed_jobs = jobs

    if args.json:
        print(json.dumps({"run": run, "jobs": detailed_jobs}, indent=2, ensure_ascii=False))
        return 0

    print(
        f"Run #{run.get('id')} (repo run #{run.get('index_in_repo')}) "
        f"[{run.get('status')}] workflow={run.get('workflow_id')} "
        f"ref={run.get('prettyref')} sha={str(run.get('commit_sha') or '')[:12]}"
    )
    print(f"Title   : {run.get('title')}")
    print(f"Event   : {run.get('event')}  Duration: {_format_duration(run.get('duration'))}")
    if run.get("html_url"):
        print(f"URL     : {run.get('html_url')}")
    if not detailed_jobs:
        print("Jobs    : (none)")
        return 0
    for j in detailed_jobs:
        runs_on = ",".join(j.get("runs_on") or [])
        print(f"\nJob #{j.get('id')}: {j.get('name')} [{j.get('status')}] runs_on=[{runs_on}] attempt={j.get('attempt')}")
        steps = j.get("steps") or []
        for s in steps:
            print(f"  [{s.get('number'):>2}] {s.get('status', ''):<10} {s.get('name', '')}")
    return 0


def cmd_jobs(client: ForgejoClient, args: argparse.Namespace) -> int:
    jobs = client.list_run_jobs(args.run_id)
    if args.steps:
        jobs = [
            client.get_job(j["id"]) if isinstance(j.get("id"), int) else j for j in jobs
        ]
    if args.json:
        print(json.dumps(jobs, indent=2, ensure_ascii=False))
        return 0
    if not jobs:
        print(f"No jobs found for run #{args.run_id}.")
        return 0
    rows = [
        [
            str(j.get("id", "")),
            str(j.get("name", "")),
            str(j.get("status", "")),
            ",".join(j.get("runs_on") or []),
            str(j.get("attempt", "")),
            str(j.get("task_id", "")),
        ]
        for j in jobs
    ]
    _print_table(["JOB_ID", "NAME", "STATUS", "RUNS_ON", "ATTEMPT", "TASK_ID"], rows)
    if args.steps:
        for j in jobs:
            print(f"\nSteps for Job #{j.get('id')} ({j.get('name')}):")
            for s in j.get("steps") or []:
                print(f"  [{s.get('number'):>2}] {s.get('status', ''):<10} {s.get('name', '')}")
    return 0


def cmd_logs(client: ForgejoClient, args: argparse.Namespace) -> int:
    text = client.get_job_logs(
        args.job_id,
        step=args.step,
        attempt=args.attempt,
        query_str=args.query,
        ignore_case=args.ignore_case,
        ndjson=args.ndjson,
    )
    if args.output:
        out_path = Path(args.output)
        out_path.parent.mkdir(parents=True, exist_ok=True)
        out_path.write_text(text, encoding="utf-8")
        if args.json:
            print(json.dumps({"job_id": args.job_id, "saved_to": str(out_path), "bytes": len(text.encode("utf-8"))}))
        else:
            print(f"Saved job #{args.job_id} logs to {out_path}")
        return 0

    rendered = _tail_lines(text, args.tail)
    if args.json:
        print(json.dumps({"job_id": args.job_id, "step": args.step, "log": rendered}, indent=2, ensure_ascii=False))
    else:
        print(rendered, end="" if rendered.endswith("\n") else "\n")
    return 0


def cmd_failed_logs(client: ForgejoClient, args: argparse.Namespace) -> int:
    collected = _collect_failed_logs(client, args.run_id, tail=args.tail)
    if args.json:
        print(json.dumps({"run_id": args.run_id, "jobs": collected}, indent=2, ensure_ascii=False))
    else:
        _print_failed_logs(collected)
    return 0


def _resolve_watch_run(client: ForgejoClient, args: argparse.Namespace) -> dict[str, Any]:
    if args.run_id is not None:
        return client.get_run(args.run_id)

    target_sha = _git_head_sha() if args.head else args.sha
    deadline = time.monotonic() + max(0, args.wait_appear)
    while True:
        _, runs = client.list_runs(limit=10, ref=args.ref, workflow=args.workflow, sha=target_sha)
        if runs:
            return runs[0]
        if time.monotonic() >= deadline:
            desc = f"sha={target_sha}" if target_sha else "matching filter"
            raise ForgejoApiError(
                f"No workflow run ({desc}) appeared within {args.wait_appear}s."
            )
        time.sleep(min(args.interval, 3))


def cmd_watch(client: ForgejoClient, args: argparse.Namespace) -> int:
    run = _resolve_watch_run(client, args)
    run_id = int(run["id"])
    deadline = time.monotonic() + args.timeout
    last_snapshot: tuple[str, tuple[tuple[Any, Any], ...]] | None = None
    consecutive_errors = 0
    max_consecutive_errors = 5

    while True:
        try:
            run = client.get_run(run_id)
            jobs = client.list_run_jobs(run_id)
            consecutive_errors = 0
        except ForgejoApiError as err:
            transient = err.status is None or err.status >= 500 or err.status == 429
            consecutive_errors += 1
            if (
                not transient
                or consecutive_errors > max_consecutive_errors
                or time.monotonic() >= deadline
            ):
                raise
            if not args.json:
                ts = time.strftime("%H:%M:%S")
                print(
                    f"[{ts}] transient error polling run #{run_id} ({consecutive_errors}/{max_consecutive_errors}): {err}",
                    file=sys.stderr,
                    flush=True,
                )
            time.sleep(args.interval)
            continue

        status = str(run.get("status") or "unknown")
        job_sig = tuple((j.get("id"), j.get("status")) for j in jobs)
        snapshot = (status, job_sig)

        if not args.json and snapshot != last_snapshot:
            ts = time.strftime("%H:%M:%S")
            jobs_desc = ", ".join(f"{j.get('name')}={j.get('status')}" for j in jobs) or "no-jobs-yet"
            print(f"[{ts}] run #{run_id} ({run.get('workflow_id')}): {status} | {jobs_desc}", flush=True)
            last_snapshot = snapshot

        if status in TERMINAL_STATUSES:
            failed_logs: list[dict[str, Any]] = []
            if status == "failure" and not args.no_failed_logs:
                failed_logs = _collect_failed_logs(client, run_id, tail=args.tail)
            artifacts = client.list_artifacts(run_id=run_id) if status == "success" else []

            if args.json:
                print(
                    json.dumps(
                        {
                            "run": run,
                            "jobs": jobs,
                            "artifacts": artifacts,
                            "failed_logs": failed_logs,
                        },
                        indent=2,
                        ensure_ascii=False,
                    )
                )
            else:
                print(
                    f"Finished run #{run_id}: status={status}, duration={_format_duration(run.get('duration'))}, url={run.get('html_url', '')}"
                )
                if artifacts:
                    print("Artifacts:")
                    for a in artifacts:
                        print(f"  - id={a.get('id')} name={a.get('name')} size={a.get('size_in_bytes')} bytes")
                if failed_logs:
                    _print_failed_logs(failed_logs)

            if status == "success":
                return 0
            if status in ("failure", "cancelled"):
                return 1
            return 2

        if time.monotonic() >= deadline:
            msg = f"Timed out after {args.timeout}s waiting for run #{run_id} (last status: {status})."
            if args.json:
                print(json.dumps({"error": msg, "run": run, "jobs": jobs}, indent=2, ensure_ascii=False))
            else:
                print(msg, file=sys.stderr)
            return 124

        time.sleep(args.interval)


def cmd_artifacts(client: ForgejoClient, args: argparse.Namespace) -> int:
    artifacts = client.list_artifacts(
        run_id=args.run_id, name=args.name, page=args.page, limit=args.limit
    )
    if args.json:
        print(json.dumps(artifacts, indent=2, ensure_ascii=False))
        return 0
    if not artifacts:
        scope = f"run #{args.run_id}" if args.run_id is not None else f"{client.cfg.owner}/{client.cfg.repo}"
        print(f"No artifacts found for {scope}.")
        return 0
    rows = [
        [
            str(a.get("id", "")),
            str(a.get("run_id", "")),
            str(a.get("name", "")),
            str(a.get("size_in_bytes", "")),
            str(a.get("expired", False)),
            str(a.get("created_at", "")),
        ]
        for a in artifacts
    ]
    _print_table(["ID", "RUN_ID", "NAME", "BYTES", "EXPIRED", "CREATED_AT"], rows)
    return 0


def cmd_download_artifact(client: ForgejoClient, args: argparse.Namespace) -> int:
    data = client.download_artifact_zip(args.artifact_id)
    out_zip = Path(args.output or f"artifact-{args.artifact_id}.zip")
    out_zip.parent.mkdir(parents=True, exist_ok=True)
    out_zip.write_bytes(data)

    extracted_files: list[str] = []
    if args.extract:
        extract_dir = Path(args.extract)
        extract_dir.mkdir(parents=True, exist_ok=True)
        with zipfile.ZipFile(out_zip, "r") as zf:
            for member in zf.infolist():
                target = (extract_dir / member.filename).resolve()
                if not str(target).startswith(str(extract_dir.resolve())):
                    raise ForgejoApiError(f"Unsafe path in artifact zip: {member.filename}")
                zf.extract(member, extract_dir)
                if not member.is_dir():
                    extracted_files.append(str(target))

    if args.json:
        print(
            json.dumps(
                {
                    "artifact_id": args.artifact_id,
                    "zip_path": str(out_zip),
                    "bytes": len(data),
                    "extracted_files": extracted_files,
                },
                indent=2,
                ensure_ascii=False,
            )
        )
    else:
        print(f"Downloaded artifact #{args.artifact_id} ({len(data)} bytes) -> {out_zip}")
        for f in extracted_files:
            print(f"  extracted: {f}")
    return 0


def cmd_rerun(client: ForgejoClient, args: argparse.Namespace) -> int:
    if args.run_id is not None:
        res = client.rerun_run(args.run_id)
        label = f"run #{args.run_id}"
    else:
        res = client.rerun_job(args.job_id)
        label = f"job #{args.job_id}"
    if args.json:
        print(json.dumps(res, indent=2, ensure_ascii=False))
    else:
        print(f"Requested rerun for {label}.")
    return 0


def cmd_cancel(client: ForgejoClient, args: argparse.Namespace) -> int:
    res = client.cancel_run(args.run_id)
    if args.json:
        print(json.dumps(res, indent=2, ensure_ascii=False))
    else:
        print(f"Requested cancellation for run #{args.run_id}.")
    return 0


def cmd_dispatch(client: ForgejoClient, args: argparse.Namespace) -> int:
    inputs: dict[str, str] = {}
    for item in args.input or []:
        if "=" not in item:
            raise ForgejoApiError(f"Invalid --input '{item}', expected key=value.")
        k, v = item.split("=", 1)
        inputs[k] = v
    res = client.dispatch_workflow(args.workflow_file, args.ref, inputs or None)
    if args.json:
        print(json.dumps(res, indent=2, ensure_ascii=False))
    else:
        print(f"Dispatched workflow '{args.workflow_file}' on ref '{args.ref}'.")
    return 0


def build_parser() -> argparse.ArgumentParser:
    common = argparse.ArgumentParser(add_help=False)
    common.add_argument("--base-url", help=f"Forgejo base URL (default: {DEFAULT_BASE_URL})")
    common.add_argument("--owner", help=f"Repository owner (default: {DEFAULT_OWNER})")
    common.add_argument("--repo", help=f"Repository name (default: {DEFAULT_REPO})")
    common.add_argument("--token", help="Forgejo API token (overrides .env / env var)")
    common.add_argument("--json", action="store_true", help="Output structured JSON")

    parser = argparse.ArgumentParser(
        description="Monitor and operate Forgejo Actions CI/CD runs for eidnoat/reader.",
        parents=[common],
    )
    sub = parser.add_subparsers(dest="command", required=True)

    p_check = sub.add_parser("check", parents=[common], help="Verify Forgejo API access and repo Actions status")
    p_check.set_defaults(func=cmd_check)

    p_runs = sub.add_parser("runs", parents=[common], help="List workflow runs")
    p_runs.add_argument("--limit", type=int, default=10)
    p_runs.add_argument("--page", type=int, default=1)
    p_runs.add_argument("--status", action="append", choices=sorted(TERMINAL_STATUSES | IN_PROGRESS_STATUSES))
    p_runs.add_argument("--event", action="append")
    p_runs.add_argument("--ref")
    p_runs.add_argument("--sha")
    p_runs.add_argument("--workflow")
    p_runs.add_argument("--run-number", type=int)
    p_runs.set_defaults(func=cmd_runs)

    p_run = sub.add_parser("run", parents=[common], help="Inspect a workflow run, its jobs and steps")
    p_run.add_argument("run_id", type=int)
    p_run.add_argument("--no-steps", dest="steps", action="store_false", default=True)
    p_run.set_defaults(func=cmd_run)

    p_jobs = sub.add_parser("jobs", parents=[common], help="List jobs of a workflow run")
    p_jobs.add_argument("run_id", type=int)
    p_jobs.add_argument("--steps", action="store_true", help="Fetch step list for each job")
    p_jobs.set_defaults(func=cmd_jobs)

    p_logs = sub.add_parser("logs", parents=[common], help="Fetch job logs (plaintext or NDJSON)")
    p_logs.add_argument("job_id", type=int)
    p_logs.add_argument("--step", type=int, help="Filter by step number (0=Setup, 1..N=steps)")
    p_logs.add_argument("--attempt", type=int, help="Job attempt number")
    p_logs.add_argument("--query", "-q", help="Substring filter")
    p_logs.add_argument("--ignore-case", "-i", action="store_true")
    p_logs.add_argument("--ndjson", action="store_true")
    p_logs.add_argument("--tail", type=int, help="Print only last N lines")
    p_logs.add_argument("--output", "-o", help="Save logs to file")
    p_logs.set_defaults(func=cmd_logs)

    p_failed = sub.add_parser("failed-logs", parents=[common], help="Print failed job/step logs for a run")
    p_failed.add_argument("run_id", type=int)
    p_failed.add_argument("--tail", type=int, default=150)
    p_failed.set_defaults(func=cmd_failed_logs)

    p_watch = sub.add_parser("watch", parents=[common], help="Poll a workflow run until completion")
    target = p_watch.add_mutually_exclusive_group()
    target.add_argument("--run-id", type=int, help="Explicit workflow run ID")
    target.add_argument("--sha", help="Watch newest run matching commit SHA")
    target.add_argument("--head", action="store_true", help="Watch newest run matching `git rev-parse HEAD`")
    p_watch.add_argument("--ref", help="Filter runs by git ref when --run-id is omitted")
    p_watch.add_argument("--workflow", help="Filter runs by workflow filename when --run-id is omitted")
    p_watch.add_argument("--interval", type=int, default=5, help="Poll interval seconds (default: 5)")
    p_watch.add_argument("--timeout", type=int, default=1800, help="Max wait seconds (default: 1800)")
    p_watch.add_argument("--wait-appear", type=int, default=30, help="Seconds to wait for run creation (default: 30)")
    p_watch.add_argument("--tail", type=int, default=120, help="Lines of failed step logs to show (default: 120)")
    p_watch.add_argument("--no-failed-logs", action="store_true")
    p_watch.set_defaults(func=cmd_watch)

    p_art = sub.add_parser("artifacts", parents=[common], help="List repository or run artifacts")
    p_art.add_argument("--run-id", type=int)
    p_art.add_argument("--name")
    p_art.add_argument("--page", type=int, default=1)
    p_art.add_argument("--limit", type=int, default=50)
    p_art.set_defaults(func=cmd_artifacts)

    p_dl = sub.add_parser("download-artifact", parents=[common], help="Download an artifact zip by ID")
    p_dl.add_argument("artifact_id", type=int)
    p_dl.add_argument("--output", "-o", help="Output zip path")
    p_dl.add_argument("--extract", "-x", help="Directory to extract zip contents into")
    p_dl.set_defaults(func=cmd_download_artifact)

    p_rerun = sub.add_parser("rerun", parents=[common], help="Rerun a completed workflow run or job")
    rg = p_rerun.add_mutually_exclusive_group(required=True)
    rg.add_argument("--run-id", type=int)
    rg.add_argument("--job-id", type=int)
    p_rerun.set_defaults(func=cmd_rerun)

    p_cancel = sub.add_parser("cancel", parents=[common], help="Cancel a running or pending workflow run")
    p_cancel.add_argument("run_id", type=int)
    p_cancel.set_defaults(func=cmd_cancel)

    p_disp = sub.add_parser("dispatch", parents=[common], help="Trigger a workflow_dispatch workflow")
    p_disp.add_argument("workflow_file", help="Workflow filename, e.g. ci.yml")
    p_disp.add_argument("--ref", default="main")
    p_disp.add_argument("--input", action="append", help="Workflow input in key=value form")
    p_disp.set_defaults(func=cmd_dispatch)

    return parser


def main() -> int:
    parser = build_parser()
    args = parser.parse_args()
    cfg = _resolve_config(args)
    client = ForgejoClient(cfg)
    try:
        return int(args.func(client, args))
    except ForgejoApiError as err:
        print(f"Error: {err}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
