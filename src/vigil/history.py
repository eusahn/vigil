"""Probe history in Postgres. Best-effort by design: if the database is down
or VIGIL_DB_DSN is unset, monitoring continues — only history/uptime suffer.
"""

import asyncio
import os

import asyncpg

_pool: asyncpg.Pool | None = None

SCHEMA = """
CREATE TABLE IF NOT EXISTS results (
    check_name text NOT NULL,
    ts timestamptz NOT NULL DEFAULT now(),
    state text NOT NULL,
    code int,
    latency_ms int
);
CREATE INDEX IF NOT EXISTS results_check_ts ON results (check_name, ts);
CREATE TABLE IF NOT EXISTS transitions (
    check_name text NOT NULL,
    ts timestamptz NOT NULL DEFAULT now(),
    from_state text NOT NULL,
    to_state text NOT NULL
);
"""


async def connect(retries: int = 30) -> None:
    """Background connect-with-retry; Postgres may start after we do."""
    global _pool
    dsn = os.environ.get("VIGIL_DB_DSN", "")
    if not dsn:
        return
    for _ in range(retries):
        try:
            _pool = await asyncpg.create_pool(dsn, min_size=1, max_size=4)
            async with _pool.acquire() as conn:
                await conn.execute(SCHEMA)
            return
        except Exception:
            await asyncio.sleep(2)


async def record(check: str, state: str, code: int, latency_ms: int) -> None:
    if _pool is None:
        return
    try:
        await _pool.execute(
            "INSERT INTO results (check_name, state, code, latency_ms) VALUES ($1, $2, $3, $4)",
            check, state, code, latency_ms,
        )
    except Exception:
        pass  # history is best-effort; never break the probe loop


async def record_transition(check: str, from_state: str, to_state: str) -> None:
    if _pool is None:
        return
    try:
        await _pool.execute(
            "INSERT INTO transitions (check_name, from_state, to_state) VALUES ($1, $2, $3)",
            check, from_state, to_state,
        )
    except Exception:
        pass


async def uptime_by_check(hours: int = 24) -> dict[str, float]:
    """check_name -> percentage of 'up' probes over the window."""
    if _pool is None:
        return {}
    try:
        rows = await _pool.fetch(
            """SELECT check_name, round(avg((state = 'up')::int) * 100, 2) AS pct
               FROM results WHERE ts > now() - make_interval(hours => $1)
               GROUP BY check_name""",
            hours,
        )
        return {row["check_name"]: float(row["pct"]) for row in rows}
    except Exception:
        return {}


async def recent_transitions(limit: int = 20) -> list[dict]:
    if _pool is None:
        return []
    try:
        rows = await _pool.fetch(
            """SELECT check_name, ts, from_state, to_state
               FROM transitions ORDER BY ts DESC LIMIT $1""",
            limit,
        )
        return [
            {
                "check": row["check_name"],
                "at": row["ts"].isoformat(timespec="seconds"),
                "from": row["from_state"],
                "to": row["to_state"],
            }
            for row in rows
        ]
    except Exception:
        return []
