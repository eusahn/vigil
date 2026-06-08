"""Vigil operator: reconciles UptimeCheck resources into running probe loops.

One asyncio task per UptimeCheck — created on create/resume, replaced on spec
change, cancelled on delete. Probe results are patched into the resource's
status subresource, so `kubectl get uptimechecks` is the source of truth.
"""

import asyncio
import contextlib
import datetime
import json

import httpx
import kopf
from kubernetes import client, config

from vigil import alerts, history

GROUP, VERSION, PLURAL = "vigil.dev", "v1", "uptimechecks"

_tasks: dict[str, asyncio.Task] = {}
_custom_api: client.CustomObjectsApi | None = None


def _now() -> str:
    return datetime.datetime.now(datetime.timezone.utc).isoformat(timespec="seconds")


@kopf.on.startup()
async def startup(settings: kopf.OperatorSettings, **_):
    global _custom_api
    config.load_incluster_config()
    _custom_api = client.CustomObjectsApi()
    settings.posting.enabled = True
    asyncio.create_task(history.connect())  # retries in background; probes don't wait


@kopf.on.create(GROUP, VERSION, PLURAL)
@kopf.on.update(GROUP, VERSION, PLURAL, field="spec")  # spec only — status patches must not retrigger
@kopf.on.resume(GROUP, VERSION, PLURAL)
async def reconcile(namespace: str, name: str, spec: kopf.Spec, status: kopf.Status, **_):
    await _cancel(namespace, name)
    # Seed from the last known state so transitions survive spec edits and
    # operator restarts (a down→up flip after a URL fix still alerts).
    initial = status.get("state") if status.get("state") in ("up", "down") else None
    _tasks[f"{namespace}/{name}"] = asyncio.create_task(probe_loop(namespace, name, dict(spec), initial))


# optional=True → no finalizer: our cleanup is just cancelling an in-memory
# task (it dies with the operator anyway), so deletions must never block on us.
@kopf.on.delete(GROUP, VERSION, PLURAL, optional=True)
async def remove(namespace: str, name: str, **_):
    await _cancel(namespace, name)


async def _cancel(namespace: str, name: str) -> None:
    task = _tasks.pop(f"{namespace}/{name}", None)
    if task:
        task.cancel()
        with contextlib.suppress(asyncio.CancelledError):
            await task


async def probe_loop(namespace: str, name: str, spec: dict, previous: str | None = None) -> None:
    url = spec["url"]
    interval = spec.get("intervalSeconds", 30)
    timeout = spec.get("timeoutSeconds", 5)
    since = _now()

    async with httpx.AsyncClient(follow_redirects=True) as http:
        while True:
            started = asyncio.get_event_loop().time()
            try:
                response = await http.get(url, timeout=timeout)
                status_code = response.status_code
                state = "up" if response.is_success else "down"
            except httpx.HTTPError:
                status_code = 0
                state = "down"
            latency_ms = round((asyncio.get_event_loop().time() - started) * 1000)
            checked_at = _now()

            await history.record(name, state, status_code, latency_ms)
            if previous is not None and state != previous:
                print(json.dumps({"event": "state_change", "check": name, "from": previous, "to": state, "at": checked_at}))
                await history.record_transition(name, previous, state)
                await alerts.send(http, name, previous, state, checked_at)
            if state != previous:
                since = checked_at

            await asyncio.to_thread(
                _custom_api.patch_namespaced_custom_object_status,
                GROUP, VERSION, namespace, PLURAL, name,
                {"status": {"state": state, "lastCode": status_code, "latencyMs": latency_ms, "checkedAt": checked_at, "since": since}},
            )
            previous = state
            await asyncio.sleep(interval)
