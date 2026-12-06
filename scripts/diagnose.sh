#!/usr/bin/env bash
# Runs the investigation sequence for "backend cannot reach the database" in order,
# and prints what each command is telling you. Read-only: changes nothing.
set -uo pipefail

NS="${NAMESPACE:-multitier}"
REL="${RELEASE:-shop}"
BACKEND_LABEL="app.kubernetes.io/component=backend,app.kubernetes.io/instance=$REL"
PG_SVC="$REL-multitier-postgres"

section() { printf '\n\033[1m=== %s ===\033[0m\n' "$*"; }

section "1. Pod status (look for CrashLoopBackOff / Error / 0/1 Ready / RESTARTS)"
kubectl get pods -A | grep -Ev 'kube-system|local-path' | head -30

# newest backend Pod = the one from the broken rollout (older Pods may still be healthy)
POD="$(kubectl -n "$NS" get pods -l "$BACKEND_LABEL" --sort-by=.metadata.creationTimestamp -o jsonpath='{.items[-1:].metadata.name}' 2>/dev/null)"
[ -z "$POD" ] && { echo "no backend pod found in namespace $NS"; exit 1; }
echo "-> investigating pod: $POD"

section "2. describe pod (Last State, Exit Code, Events, probe failures)"
kubectl -n "$NS" describe pod "$POD" | sed -n '/State:/,/Ready:/p;/Events:/,$p' | head -50

section "3. logs - current and previous container (the real error message)"
kubectl -n "$NS" logs "$POD" --tail=20 2>&1 || true
echo "--- previous crash ---"
kubectl -n "$NS" logs "$POD" --previous --tail=20 2>&1 || true

section "4. Services (does the DB Service exist? right name and port?)"
kubectl -n "$NS" get svc

section "5. Endpoints (empty ENDPOINTS = no Ready Pod behind the Service)"
kubectl -n "$NS" get endpoints

section "6. What DB host/user does the backend actually use? (ConfigMap)"
kubectl -n "$NS" get configmap "$REL-multitier-config" -o jsonpath='{.data}' ; echo

section "7. Secret keys present (describe shows key names + sizes, never values)"
kubectl -n "$NS" describe secret "$REL-multitier-secret" 2>&1 | sed -n '/Data/,$p'

section "8. Database Pod health"
kubectl -n "$NS" get pods -l app.kubernetes.io/component=postgres
kubectl -n "$NS" logs -l app.kubernetes.io/component=postgres --tail=10 2>&1 | tail -10

section "9. NetworkPolicies"
kubectl -n "$NS" get networkpolicy 2>&1

section "10. Live connectivity test from inside the cluster"
kubectl -n "$NS" run dbcheck --rm -i --restart=Never --image=postgres:16-alpine --command -- \
  sh -c "pg_isready -h $PG_SVC -p 5432" 2>&1 | tail -3
