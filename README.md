# Multi-Tier Application on Kubernetes (Helm + NGINX Ingress)

[![CI](https://github.com/kioji94/k8s-multitier-helm/actions/workflows/ci.yaml/badge.svg)](https://github.com/kioji94/k8s-multitier-helm/actions/workflows/ci.yaml)

A three-tier application (NGINX frontend → Flask API → PostgreSQL) deployed on Kubernetes,
packaged as a Helm chart and exposed through the NGINX Ingress controller. Includes a
failure-injection lab that reproduces the classic production incident
**"backend crash-loops because it cannot reach the database"** and a step-by-step runbook.

**Stack:** Kubernetes (kind) · Helm 3 · ingress-nginx · PostgreSQL 16 · Flask/gunicorn · NGINX · GitHub Actions + GitLab CI

## Architecture

```
                 http://multitier.local
                          │
                          ▼
              ┌───────────────────────┐
              │ Ingress (ingress-nginx)│   only the frontend is exposed
              └───────────┬───────────┘
                          ▼
              Service  *-frontend :80          ClusterIP
              Deployment (2 replicas, NGINX)   serves UI, proxies /api/*
                          │
                          ▼
              Service  *-backend :8000         ClusterIP
              Deployment (2 replicas, Flask)   /healthz  /readyz  /api/*
                          │
                          ▼
              Service  *-postgres :5432        ClusterIP
              Deployment (1 replica, Recreate) ──▶ PVC ──▶ PV (cluster StorageClass)
```

Config flow: `ConfigMap` (DB host/port/name/user) + `Secret` (DB password) → env vars of the backend
and Postgres. The frontend finds the backend through **Service DNS** (`<release>-multitier-backend`).

## Kubernetes resources used

| Resource | Where | Purpose |
|---|---|---|
| Deployment | `frontend.yaml`, `backend.yaml`, `postgres.yaml` | Keeps the desired number of replicas running, rolling updates (`maxUnavailable: 0`) |
| Service (ClusterIP) | same files | Stable DNS name + load balancing across Pods |
| Ingress | `ingress.yaml` | HTTP routing into the cluster (`ingressClassName: nginx`) |
| ConfigMap | `configmap.yaml` | Non-sensitive config; its checksum annotation rolls Pods on change |
| Secret | `secret.yaml` | DB password (or bring your own via `secrets.existingSecret`) |
| PersistentVolumeClaim | `postgres.yaml` | Postgres requests storage; the cluster's StorageClass provisions the PersistentVolume |
| NetworkPolicy (opt-in) | `networkpolicy.yaml` | Tier isolation: ingress → frontend → backend → postgres |
| Probes | all Deployments | `startup`, `liveness`, `readiness` (backend readiness checks the DB, liveness does not) |
| Requests/limits | all Deployments | Scheduling guarantees + noisy-neighbour protection |

## Repository layout

```
.
├── app/
│   ├── backend/            Flask API + Dockerfile (non-root, gunicorn)
│   └── frontend/           static UI + nginx template + Dockerfile (nginx-unprivileged)
├── charts/multitier/       Helm chart (values.yaml, templates/)
├── lab/kind-config.yaml    kind cluster with host ports 80/443 mapped
├── scripts/
│   ├── setup-cluster.sh    kind cluster + ingress-nginx via Helm
│   ├── deploy.sh           build images, load into kind, helm upgrade --install
│   ├── smoke-test.sh       end-to-end check through the Ingress (UI → API → DB)
│   ├── break-it.sh         failure injection: wrong-host | wrong-password | db-down | fix
│   └── diagnose.sh         the investigation sequence, in order, read-only
├── docs/TROUBLESHOOTING.md runbook for the production scenario
├── .github/workflows/ci.yaml   GitHub Actions
└── .gitlab-ci.yml          GitLab CI
```

## Prerequisites

`docker`, `kind`, `kubectl`, `helm` (v3). Ports 80 and 443 free on the host.

## Quick start

```bash
git clone https://github.com/kioji94/k8s-multitier-helm.git && cd k8s-multitier-helm

./scripts/setup-cluster.sh            # kind cluster + NGINX Ingress controller
./scripts/deploy.sh                   # build, load images, helm install (release "shop", ns "multitier")
echo "127.0.0.1 multitier.local" | sudo tee -a /etc/hosts
./scripts/smoke-test.sh               # PASS: all tiers healthy
```

Open <http://multitier.local>, add some items, then reload: they are stored in PostgreSQL.
The page shows which backend Pod answered - refresh to watch load balancing across replicas.

Use your own database password instead of the demo default:

```bash
./scripts/deploy.sh --set secrets.dbPassword="$(openssl rand -base64 18)"
```

## Verify each requirement

```bash
kubectl -n multitier get deploy,pods,svc,ingress,pvc,pv                 # all resources
kubectl -n multitier get endpoints                                      # Service → Pod IPs
kubectl -n multitier get cm,secret                                      # ConfigMap + Secret
kubectl -n multitier describe pod -l app.kubernetes.io/component=backend | grep -A4 -E 'Liveness|Readiness|Limits|Requests'
kubectl -n multitier exec deploy/shop-multitier-postgres -- psql -U appuser -d appdb -c 'select * from items;'
helm -n multitier list && helm -n multitier history shop
```

Prove persistence - delete the database Pod and the data survives:

```bash
kubectl -n multitier delete pod -l app.kubernetes.io/component=postgres
kubectl -n multitier wait --for=condition=ready pod -l app.kubernetes.io/component=postgres --timeout=90s
curl -s -H 'Host: multitier.local' http://127.0.0.1/api/items
```

## Failure lab: backend cannot reach the database

```bash
./scripts/break-it.sh wrong-host        # or: wrong-password | db-down
kubectl get pods -A                     # backend → CrashLoopBackOff
./scripts/diagnose.sh                   # or run the commands by hand, see docs/TROUBLESHOOTING.md
./scripts/break-it.sh fix
```

The investigation order is: `get pods` → `describe pod` → `logs` / `logs --previous` → `get svc` →
`get endpoints` → ConfigMap/Secret → DB Pod → NetworkPolicy → live connectivity test.
Full decision table in [docs/TROUBLESHOOTING.md](docs/TROUBLESHOOTING.md).

## Design decisions

- **Fail-fast backend.** If the DB is unreachable after 5 retries the process exits non-zero, so the failure is
  loud (`CrashLoopBackOff`) instead of a silently broken Pod.
- **Liveness ≠ readiness.** `/healthz` never touches the DB (no restart storm during a DB outage);
  `/readyz` does (Pod leaves the Service until the DB is back).
- **Only the frontend is exposed.** Backend and database are `ClusterIP`; NetworkPolicies can enforce the tiers.
- **Postgres as a Deployment with `Recreate` + PVC** keeps the exercise focused on Deployment/PV/PVC. For
  production use a StatefulSet or, better, a managed database / operator (CloudNativePG, Zalando) with backups.
- **Secrets.** The chart default password is a demo value. Real deployments should use
  `secrets.existingSecret` (Sealed Secrets, External Secrets, SOPS) and never commit credentials.
- **Config changes roll the Pods** via checksum annotations - no stale configuration.
- **Security context.** Non-root, `allowPrivilegeEscalation: false`, all capabilities dropped.

## Helm cheat-sheet

```bash
helm lint charts/multitier
helm template shop charts/multitier | less                  # render without installing
helm upgrade --install shop charts/multitier -n multitier --create-namespace
helm upgrade shop charts/multitier -n multitier --set backend.replicaCount=3
helm history shop -n multitier && helm rollback shop 1 -n multitier
helm uninstall shop -n multitier
```

## Clean up

```bash
helm -n multitier uninstall shop
kind delete cluster --name multitier
```

## CI

`.github/workflows/ci.yaml` (GitHub Actions) and `.gitlab-ci.yml` (GitLab CI) run the same pipeline:

1. **lint** - `helm lint` (default + hardened values), `helm template` → `kubeconform`, shell/Python syntax.
2. **e2e** - kind cluster → ingress-nginx → build + load images → `helm install` → smoke test through the Ingress →
   inject a wrong DB host → assert the backend crash-loops and `diagnose.sh` surfaces the DNS error →
   `fix` → smoke test again.

Optional secret: `DB_PASSWORD` (GitHub: *Settings → Secrets*; GitLab: *Settings → CI/CD → Variables*, masked).
The GitLab e2e job needs a runner with Docker-in-Docker (privileged) enabled.

## Publish to both GitHub and GitLab

```bash
git init -b main && git add . && git commit -m "feat: multi-tier app on Kubernetes with Helm and NGINX Ingress"
git remote add origin git@github.com:<user>/k8s-multitier-helm.git
git remote add gitlab git@gitlab.com:<user>/k8s-multitier-helm.git
git push -u origin main && git push -u gitlab main
```

Push to both with one command: `git remote set-url --add --push origin git@gitlab.com:<user>/k8s-multitier-helm.git`
(after the first `--add --push` for the GitHub URL).

## What I learned

- How Deployments, Services, Ingress, ConfigMaps, Secrets and PVCs fit together across three tiers.
- Service discovery via cluster DNS, and why an empty `Endpoints` list is the fastest clue.
- Designing probes that report the right thing (and not causing restart storms).
- Packaging everything with Helm: values, helpers, checksum-driven rollouts, rollback.
- A repeatable, evidence-based debugging method instead of restarting Pods at random.
