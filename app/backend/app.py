"""Backend API for the multi-tier Kubernetes practice project.

Endpoints
---------
GET  /healthz     liveness  - process is up (does NOT touch the database)
GET  /readyz      readiness - process is up AND the database answers
GET  /api/info    hostname / version (shows load-balancing across replicas)
GET  /api/items   list items stored in PostgreSQL
POST /api/items   create an item  {"name": "..."}

Design note: the app fails fast at start-up if the database is unreachable
(after DB_CONNECT_RETRIES attempts). That is deliberate - it produces the
CrashLoopBackOff scenario used in docs/TROUBLESHOOTING.md.
"""
import logging
import os
import socket
import sys
import time

import psycopg2
from flask import Flask, jsonify, request

logging.basicConfig(
    level=os.getenv("LOG_LEVEL", "INFO"),
    format="%(asctime)s %(levelname)s %(message)s",
)
log = logging.getLogger("backend")

app = Flask(__name__)

DB_HOST = os.getenv("DB_HOST", "localhost")
DB_PORT = int(os.getenv("DB_PORT", "5432"))
DB_NAME = os.getenv("DB_NAME", "appdb")
DB_USER = os.getenv("DB_USER", "appuser")
DB_PASSWORD = os.getenv("DB_PASSWORD", "")
APP_VERSION = os.getenv("APP_VERSION", "1.0.0")
DB_CONNECT_RETRIES = int(os.getenv("DB_CONNECT_RETRIES", "5"))
DB_CONNECT_DELAY = float(os.getenv("DB_CONNECT_DELAY", "2"))


def get_conn():
    return psycopg2.connect(
        host=DB_HOST,
        port=DB_PORT,
        dbname=DB_NAME,
        user=DB_USER,
        password=DB_PASSWORD,
        connect_timeout=3,
    )


def init_db():
    """Connect (with retries) and make sure the schema exists."""
    last_err = None
    for attempt in range(1, DB_CONNECT_RETRIES + 1):
        try:
            with get_conn() as conn, conn.cursor() as cur:
                cur.execute(
                    """
                    CREATE TABLE IF NOT EXISTS items (
                        id SERIAL PRIMARY KEY,
                        name TEXT NOT NULL,
                        created_at TIMESTAMPTZ NOT NULL DEFAULT now()
                    )
                    """
                )
            log.info("database ready at %s:%s/%s", DB_HOST, DB_PORT, DB_NAME)
            return
        except psycopg2.Error as err:
            last_err = err
            log.warning(
                "database not reachable (attempt %d/%d): %s",
                attempt,
                DB_CONNECT_RETRIES,
                str(err).strip(),
            )
            time.sleep(DB_CONNECT_DELAY)
    log.error("giving up - cannot reach database %s:%s: %s", DB_HOST, DB_PORT, last_err)
    sys.exit(1)  # fail fast -> Kubernetes restarts the Pod (CrashLoopBackOff)


@app.get("/healthz")
def healthz():
    return jsonify(status="alive")


@app.get("/readyz")
def readyz():
    try:
        with get_conn() as conn, conn.cursor() as cur:
            cur.execute("SELECT 1")
        return jsonify(status="ready")
    except psycopg2.Error as err:
        log.warning("readiness failed: %s", str(err).strip())
        return jsonify(status="database unavailable"), 503


@app.get("/api/info")
def info():
    return jsonify(pod=socket.gethostname(), version=APP_VERSION, db_host=DB_HOST)


@app.get("/api/items")
def list_items():
    with get_conn() as conn, conn.cursor() as cur:
        cur.execute("SELECT id, name, created_at FROM items ORDER BY id DESC LIMIT 50")
        rows = [
            {"id": r[0], "name": r[1], "created_at": r[2].isoformat()}
            for r in cur.fetchall()
        ]
    return jsonify(rows)


@app.post("/api/items")
def create_item():
    payload = request.get_json(silent=True) or {}
    name = (payload.get("name") or "").strip()
    if not name:
        return jsonify(error="name is required"), 400
    with get_conn() as conn, conn.cursor() as cur:
        cur.execute("INSERT INTO items (name) VALUES (%s) RETURNING id", (name[:200],))
        new_id = cur.fetchone()[0]
    return jsonify(id=new_id, name=name), 201


# Runs once per gunicorn worker import; gunicorn is started with --preload
# so a failing DB aborts the master process and the container exits non-zero.
init_db()

if __name__ == "__main__":
    app.run(host="0.0.0.0", port=int(os.getenv("PORT", "8000")))
