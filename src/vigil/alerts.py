"""Webhook alerting on state changes — generic: POSTs JSON to any endpoint.

Optionally signs the body (hex HMAC-SHA256 in x-vigil-signature) when
ALERT_WEBHOOK_SECRET is set, so receivers can verify authenticity.
"""

import hashlib
import hmac
import json
import os

import httpx

WEBHOOK_URL = os.environ.get("ALERT_WEBHOOK_URL", "")
WEBHOOK_SECRET = os.environ.get("ALERT_WEBHOOK_SECRET", "")


async def send(http: httpx.AsyncClient, check: str, from_state: str, to_state: str, at: str) -> None:
    """Best-effort: an alerting outage must never stop the probe loops."""
    if not WEBHOOK_URL:
        return
    body = json.dumps({"check": check, "from": from_state, "to": to_state, "at": at}).encode()
    headers = {"content-type": "application/json"}
    if WEBHOOK_SECRET:
        headers["x-vigil-signature"] = hmac.new(WEBHOOK_SECRET.encode(), body, hashlib.sha256).hexdigest()
    try:
        await http.post(WEBHOOK_URL, content=body, headers=headers, timeout=5)
    except httpx.HTTPError as exc:
        print(json.dumps({"event": "alert_failed", "check": check, "error": str(exc)}))
