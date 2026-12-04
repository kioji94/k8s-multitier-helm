# Production scenario: backend crashes because it cannot reach the database

**Rule:** never "just restart the Pod". A restart changes nothing if the cause is a wrong
host, wrong credentials or a missing endpoint - it only resets the `RESTARTS` counter and
destroys evidence. Work down the request path and let each command narrow the problem.

```
Backend Pod  ──DNS──▶  Service (postgres)  ──▶  Endpoints  ──▶  Postgres Pod  ──▶  credentials
   1. is it up?       2. does the name        3. any Ready      4. is the DB       5. does auth
                         resolve?                Pods behind it?    itself healthy?    succeed?
```

Reproduce each failure with `./scripts/break-it.sh <scenario>`; run the whole sequence below
automatically with `./scripts/diagnose.sh`.

## The investigation sequence

| # | Command | What you are looking for |
|---|---------|--------------------------|
| 1 | `kubectl get pods -A` | `CrashLoopBackOff`, `Error`, `0/1 Ready`, a climbing `RESTARTS` count. Which tier is affected? |
| 2 | `kubectl describe pod <backend-pod> -n multitier` | `Last State: Terminated`, **Exit Code** (1 = app error, 137 = OOMKilled/SIGKILL), probe failures and **Events** at the bottom |
| 3 | `kubectl logs <pod> -n multitier` and `kubectl logs <pod> -n multitier --previous` | The *actual* error. `--previous` is essential: the current container may have just restarted and be empty |
| 4 | `kubectl get svc -n multitier` | Does the Service the backend is configured to use exist, with the right name and port? |
| 5 | `kubectl get endpoints -n multitier` | `ENDPOINTS` column **`<none>`** = Service exists but no Ready Pod matches its selector |
| 6 | `kubectl get configmap <rel>-multitier-config -n multitier -o yaml` | The `DB_HOST` / `DB_PORT` / `DB_USER` the backend really receives |
| 7 | `kubectl describe secret <rel>-multitier-secret -n multitier` | Key `DB_PASSWORD` present? (describe never prints values) |
| 8 | `kubectl get pods -l app.kubernetes.io/component=postgres -n multitier` + its logs | Is the database itself up, initialised and accepting connections? |
| 9 | `kubectl get networkpolicy -n multitier` | A policy that does not allow `backend → postgres:5432` |
| 10 | `kubectl run dbcheck --rm -it --restart=Never --image=postgres:16-alpine -n multitier -- pg_isready -h <svc> -p 5432` | Live proof from inside the cluster, independent of the app |

## Decision table: symptom → cause → fix

### A. `could not translate host name "postgres-typo" to address: Name or service not known`
- **Cause:** wrong `DB_HOST` (typo, wrong namespace, Service renamed). Step 4 shows no such Service.
- **Confirm:** compare `DB_HOST` in the ConfigMap (step 6) with `kubectl get svc`.
- **Fix:** correct the value in Helm, not in the live object:
  `helm upgrade shop charts/multitier -n multitier --set backend.dbHost=""` (empty = in-cluster Postgres).
  Cross-namespace form: `<service>.<namespace>.svc.cluster.local`.

### B. `FATAL: password authentication failed for user "appuser"`
- **Cause:** the backend's `DB_PASSWORD` no longer matches the password Postgres was *initialised* with.
  `POSTGRES_PASSWORD` is only read the first time the data directory is created - rotating the Secret
  later does not change the password inside an existing volume.
- **Confirm:** logs show the auth error (so network + DNS are fine); Postgres logs show the matching
  `password authentication failed` line.
- **Fix:** either restore the original secret value, or change the password inside the database
  (`ALTER USER appuser PASSWORD '...'`) and then roll the new Secret to the backend. Do both sides
  in a controlled order.

### C. `connection refused` / `timeout` and `ENDPOINTS <none>` on the Postgres Service
- **Cause:** the database Pod is down, not Ready, or not matched by the Service selector.
- **Confirm:** step 8 (Pod not `1/1 Running`), step 5 (empty endpoints); `describe pod` for the DB shows
  why (Pending PVC, failing probe, OOMKilled, image pull error).
- **Fix:** repair the database Pod. The Service endpoints repopulate automatically as soon as the Pod is Ready.

### D. DNS and endpoints are fine but connections time out (no error, just hangs)
- **Cause:** a NetworkPolicy blocking `backend → postgres`, or a CNI problem.
- **Confirm:** `kubectl get networkpolicy`; step 10 test from a Pod *with* the backend labels fails while
  it works from an unrestricted Pod.
- **Fix:** allow ingress to Postgres from pods labelled `app.kubernetes.io/component=backend`
  (this chart does it when `networkPolicy.enabled=true`).

### E. Backend is `Running` but `0/1 Ready`, never crashes
- **Cause:** that is the readiness probe doing its job: `/readyz` runs `SELECT 1`, fails, and the Pod is
  removed from Service endpoints. Liveness (`/healthz`) deliberately ignores the DB so a database outage
  does not cause a restart storm.
- **Fix:** fix the database path (A-D); readiness recovers on its own.

## Why the site often stays up during a bad rollout
The backend Deployment uses `maxUnavailable: 0`. When a broken config rolls out, new Pods crash while the
old ReplicaSet keeps serving. Confirm with `kubectl rollout status deploy/<rel>-multitier-backend` (it hangs)
and `kubectl get rs`. Roll back instantly with `helm rollback shop -n multitier` (see `helm history shop`).

## Lessons to remember
1. Follow the request path: Pod → logs → DNS/Service → Endpoints → DB Pod → credentials → network policy.
2. `logs --previous` and `describe` Events usually contain the answer in the first two commands.
3. Empty `ENDPOINTS` is the fastest single signal that a Service has nothing behind it.
4. Liveness and readiness have different jobs - never put external dependencies in liveness.
5. Fix the *source of truth* (Helm values / Git), not the live object, or the next deploy reverts it.
