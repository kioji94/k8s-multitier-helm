#!/usr/bin/env bash
# Build the images, load them into kind and install/upgrade the Helm release.
# Extra arguments are passed straight to `helm upgrade --install`.
#   ./scripts/deploy.sh --set secrets.dbPassword="$DB_PASSWORD"
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CLUSTER="${CLUSTER:-multitier}"
NAMESPACE="${NAMESPACE:-multitier}"
RELEASE="${RELEASE:-shop}"
TAG="${TAG:-1.0.0}"

echo ">> building images (tag $TAG)"
docker build -t "multitier-backend:$TAG"  "$ROOT/app/backend"
docker build -t "multitier-frontend:$TAG" "$ROOT/app/frontend"

echo ">> loading images into kind cluster '$CLUSTER'"
kind load docker-image "multitier-backend:$TAG" "multitier-frontend:$TAG" --name "$CLUSTER"

echo ">> helm lint"
helm lint "$ROOT/charts/multitier"

echo ">> helm upgrade --install $RELEASE"
helm upgrade --install "$RELEASE" "$ROOT/charts/multitier" \
  --namespace "$NAMESPACE" --create-namespace \
  --set backend.image.tag="$TAG" --set frontend.image.tag="$TAG" \
  --wait --timeout 180s "$@"

kubectl -n "$NAMESPACE" get pods,svc,ingress,pvc
