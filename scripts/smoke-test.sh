#!/usr/bin/env bash
# End-to-end check through the Ingress: UI -> /api (backend) -> PostgreSQL.
set -euo pipefail

HOST="${HOST:-multitier.local}"
URL="${URL:-http://127.0.0.1}"
fail() { echo "FAIL: $*" >&2; exit 1; }

echo ">> frontend through Ingress"
curl -fsS --retry 10 --retry-delay 3 --retry-connrefused -H "Host: $HOST" "$URL/" | grep -q "Multi-Tier" \
  || fail "frontend HTML not served"

echo ">> backend info through Ingress -> frontend -> backend"
curl -fsS -H "Host: $HOST" "$URL/api/info" | tee /dev/stderr | grep -q '"pod"' \
  || fail "backend /api/info failed"

echo ">> write + read through all three tiers (database)"
NAME="smoke-$(date +%s)"
curl -fsS -X POST -H "Host: $HOST" -H 'Content-Type: application/json' \
  -d "{\"name\":\"$NAME\"}" "$URL/api/items" >/dev/null || fail "POST /api/items failed"
curl -fsS -H "Host: $HOST" "$URL/api/items" | grep -q "$NAME" || fail "item not found in database"

echo "PASS: all tiers healthy"
