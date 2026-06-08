"""Vigil API + status page. Reads UptimeCheck resources — the operator owns them."""

import asyncio
import os

from fastapi import FastAPI
from fastapi.responses import HTMLResponse
from kubernetes import client, config

from vigil import history

GROUP, VERSION, PLURAL = "vigil.dev", "v1", "uptimechecks"
NAMESPACE = os.environ.get("VIGIL_NAMESPACE", "vigil")

PAGE = """<!doctype html>
<html>
<head>
  <title>Vigil — status</title>
  <style>
    body { font-family: -apple-system, sans-serif; max-width: 640px; margin: 40px auto; padding: 0 16px; }
    h1 { font-size: 1.4rem; }
    .check { display: flex; align-items: center; gap: 12px; padding: 12px;
             border-bottom: 1px solid #eee; }
    .dot { width: 12px; height: 12px; border-radius: 50%; flex-shrink: 0; }
    .up .dot { background: #22c55e; }
    .down .dot { background: #ef4444; }
    .pending .dot { background: #d1d5db; }
    .name { font-weight: 600; flex: 1; }
    .meta { color: #6b7280; font-size: 0.85rem; }
    #error { color: #ef4444; font-size: 0.85rem; display: none; }
  </style>
</head>
<body>
  <h1>Vigil</h1>
  <div id="checks"></div>
  <p id="error">Cannot reach Vigil — retrying…</p>
  <h2 style="font-size:1.1rem">Recent events</h2>
  <div id="events" class="meta">none yet</div>
  <p class="meta">updated <span id="updated">never</span> · polls every 10s</p>

  <script>
    const esc = (s) => String(s).replace(/[&<>"']/g, (c) =>
      ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[c]));

    function row(c) {
      const uptime = c.uptime_24h == null ? "" : ` · ${c.uptime_24h}% (24h)`;
      const detail = c.status === "pending"
        ? "waiting for first probe"
        : `${c.status_code} · ${c.latency_ms}ms${uptime} · since ${c.since}`;
      return `<div class="check ${esc(c.status)}">
        <div class="dot"></div>
        <span class="name">${esc(c.name)}</span>
        <span class="meta">${esc(detail)}</span>
      </div>`;
    }

    async function refresh() {
      try {
        const [statusRes, eventsRes] = await Promise.all([fetch("/api/status"), fetch("/api/events")]);
        const data = await statusRes.json();
        const events = (await eventsRes.json()).events;
        document.getElementById("checks").innerHTML = data.checks.map(row).join("");
        if (events.length) {
          document.getElementById("events").innerHTML = events.map((e) =>
            `<div>${esc(e.at)} — <b>${esc(e.check)}</b> went ${esc(e.from)} → ${esc(e.to)}</div>`).join("");
        }
        document.getElementById("updated").textContent = new Date().toLocaleTimeString();
        document.getElementById("error").style.display = "none";
      } catch {
        document.getElementById("error").style.display = "block";
      }
    }

    refresh();
    setInterval(refresh, 10000);
  </script>
</body>
</html>"""

app = FastAPI(title="vigil")


@app.on_event("startup")
async def configure() -> None:
    config.load_incluster_config()
    app.state.custom_api = client.CustomObjectsApi()
    asyncio.create_task(history.connect())


def fetch_checks() -> list[dict]:
    items = app.state.custom_api.list_namespaced_custom_object(GROUP, VERSION, NAMESPACE, PLURAL)["items"]
    checks = []
    for item in items:
        status = item.get("status") or {}
        checks.append(
            {
                "name": item["metadata"]["name"],
                "url": item["spec"]["url"],
                "status": status.get("state", "pending"),
                "status_code": status.get("lastCode"),
                "latency_ms": status.get("latencyMs"),
                "checked_at": status.get("checkedAt"),
                "since": status.get("since"),
            }
        )
    return sorted(checks, key=lambda c: c["name"])


@app.get("/healthz")
def healthz():
    return {"ok": True}


@app.get("/api/status")
async def api_status():
    checks = fetch_checks()
    uptime = await history.uptime_by_check(hours=24)
    for check in checks:
        check["uptime_24h"] = uptime.get(check["name"])
    return {"checks": checks}


@app.get("/api/events")
async def api_events():
    return {"events": await history.recent_transitions()}


@app.get("/", response_class=HTMLResponse)
def status_page():
    return PAGE
