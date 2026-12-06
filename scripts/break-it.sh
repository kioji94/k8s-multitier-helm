#!/usr/bin/env bash
# Failure-injection lab: reproduces "backend crashes because it cannot reach the database".
#
#   ./scripts/break-it.sh wrong-host       backend points at a Service that does not exist
#   ./scripts/break-it.sh wrong-password   backend gets a password PostgreSQL rejects
#   ./scripts/break-it.sh db-down          PostgreSQL scaled to 0 (Service has no endpoints)
#   ./scripts/break-it.sh fix              restore the healthy release (helm rollback)
#
# After breaking something, DO NOT restart Pods at random - follow docs/TROUBLESHOOTING.md.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
NAMESPACE="${NAMESPACE:-multitier}"
RELEASE="${RELEASE:-shop}"
CHART="$ROOT/charts/multitier"
PG_DEPLOY="$RELEASE-multitier-postgres"
BASELINE_FILE="${BASELINE_FILE:-$ROOT/.break-it-baseline}"

current_revision() {
  # last row of the history table, first column (no python/jq needed: works on Alpine CI images)
  helm history "$RELEASE" -n "$NAMESPACE" --max 1 | awk 'END { print $1 }'
}

# Remember the healthy revision once, before the first break.
save_baseline() {
  [ -f "$BASELINE_FILE" ] || current_revision > "$BASELINE_FILE"
}

# --reuse-values keeps everything else (incl. the DB password) from the current release
upgrade() {
  helm upgrade "$RELEASE" "$CHART" -n "$NAMESPACE" --reuse-values "$@"
}

case "${1:-}" in
  wrong-host)
    save_baseline
    # Typo in the DB host -> DNS lookup fails -> "could not translate host name"
    upgrade --set backend.dbHost=postgres-typo
    ;;
  wrong-password)
    save_baseline
    # Postgres already initialised its data directory with the old password,
    # so a different password in the Secret makes authentication fail.
    upgrade --set secrets.dbPassword=not-the-real-password
    ;;
  db-down)
    save_baseline
    kubectl -n "$NAMESPACE" scale deploy/"$PG_DEPLOY" --replicas=0
    # Existing backend Pods turn NotReady (readiness probe) but are not killed;
    # restart them to see the fail-fast crash:
    kubectl -n "$NAMESPACE" rollout restart deploy/"$RELEASE-multitier-backend"
    ;;
  fix)
    # Scaling was done outside Helm, so undo it explicitly (rollback would not notice).
    kubectl -n "$NAMESPACE" scale deploy/"$PG_DEPLOY" --replicas=1
    if [ -f "$BASELINE_FILE" ]; then
      REV="$(cat "$BASELINE_FILE")"
      echo ">> helm rollback $RELEASE to revision $REV (last known good)"
      helm rollback "$RELEASE" "$REV" -n "$NAMESPACE" --wait --timeout 180s
      rm -f "$BASELINE_FILE"
    else
      echo ">> no baseline recorded; waiting for the current release"
    fi
    kubectl -n "$NAMESPACE" rollout status deploy/"$RELEASE-multitier-backend" --timeout=180s
    kubectl -n "$NAMESPACE" rollout status deploy/"$PG_DEPLOY" --timeout=180s
    ;;
  *)
    sed -n '2,9p' "$0"
    exit 1
    ;;
esac

echo
echo "Now investigate:  kubectl -n $NAMESPACE get pods"
