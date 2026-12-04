#!/usr/bin/env bash
# Failure-injection lab: reproduces "backend crashes because it cannot reach the database".
#
#   ./scripts/break-it.sh wrong-host       backend points at a Service that does not exist
#   ./scripts/break-it.sh wrong-password   backend gets a password PostgreSQL rejects
#   ./scripts/break-it.sh db-down          PostgreSQL scaled to 0 (Service has no endpoints)
#   ./scripts/break-it.sh fix              restore a healthy release
#
# After breaking something, DO NOT restart Pods at random - follow docs/TROUBLESHOOTING.md.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
NAMESPACE="${NAMESPACE:-multitier}"
RELEASE="${RELEASE:-shop}"
TAG="${TAG:-1.0.0}"
CHART="$ROOT/charts/multitier"
PG_DEPLOY="$RELEASE-multitier-postgres"

upgrade() {
  helm upgrade --install "$RELEASE" "$CHART" -n "$NAMESPACE" \
    --set backend.image.tag="$TAG" --set frontend.image.tag="$TAG" "$@"
}

case "${1:-}" in
  wrong-host)
    # Typo in the DB host -> DNS lookup fails -> "could not translate host name"
    upgrade --set backend.dbHost=postgres-typo
    ;;
  wrong-password)
    # PostgreSQL already initialised its data directory with the old password,
    # so a new password in the Secret makes the backend fail authentication.
    upgrade --set secrets.dbPassword=not-the-real-password
    ;;
  db-down)
    kubectl -n "$NAMESPACE" scale deploy/"$PG_DEPLOY" --replicas=0
    # Existing backend Pods turn NotReady (readiness probe) but are not killed;
    # restart them to see the fail-fast crash:
    kubectl -n "$NAMESPACE" rollout restart deploy/"$RELEASE-multitier-backend"
    ;;
  fix)
    kubectl -n "$NAMESPACE" scale deploy/"$PG_DEPLOY" --replicas=1 || true
    helm upgrade --install "$RELEASE" "$CHART" -n "$NAMESPACE" \
      --set backend.image.tag="$TAG" --set frontend.image.tag="$TAG" \
      --set backend.dbHost="" --set secrets.dbPassword=change-me-demo-only \
      --wait --timeout 180s
    ;;
  *)
    sed -n '2,9p' "$0"
    exit 1
    ;;
esac

echo
echo "Now investigate:  kubectl -n $NAMESPACE get pods"
