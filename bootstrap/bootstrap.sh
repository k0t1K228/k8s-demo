#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")/.."

CLUSTER=demo
GATEWAY_API_VERSION=v1.6.1
SEALED_SECRETS_VERSION=v0.39.1
KEY_BACKUP="${SEALED_SECRETS_KEY_BACKUP:-$HOME/sealed-secrets-key-backup.yaml}"

if [ ! -f "$KEY_BACKUP" ]; then
  echo "Sealed Secrets key backup not found: $KEY_BACKUP" >&2
  exit 1
fi

if kind get clusters | grep -qx "$CLUSTER"; then
  echo "Cluster '$CLUSTER' already exists. Delete it first: kind delete cluster --name $CLUSTER" >&2
  exit 1
fi

echo "==> kind cluster"
kind create cluster --name "$CLUSTER" --config kind-config.yaml

echo "==> Gateway API CRDs"
kubectl apply --server-side -f "https://github.com/kubernetes-sigs/gateway-api/releases/download/${GATEWAY_API_VERSION}/standard-install.yaml"

echo "==> Traefik"
helm repo add traefik https://traefik.github.io/charts >/dev/null
helm repo update >/dev/null
helm upgrade --install traefik traefik/traefik -n traefik --create-namespace --version 43.1.0 -f platform/traefik-values.yaml --wait

echo "==> Sealed Secrets (restore key first, then controller)"
grep -vE '^\s*(resourceVersion|uid|creationTimestamp):' "$KEY_BACKUP" | kubectl apply -f -
kubectl apply -f "https://github.com/bitnami/sealed-secrets/releases/download/${SEALED_SECRETS_VERSION}/controller.yaml"
kubectl rollout status deployment/sealed-secrets-controller -n kube-system --timeout=180s

echo "==> Argo CD"
kubectl create namespace argocd --dry-run=client -o yaml | kubectl apply -f -
kubectl apply -n argocd --server-side --force-conflicts -f https://raw.githubusercontent.com/argoproj/argo-cd/v3.6.4/manifests/install.yaml
kubectl wait --for=condition=Established crd/applications.argoproj.io --timeout=60s
kubectl rollout status deployment/argocd-repo-server -n argocd --timeout=600s
kubectl rollout status deployment/argocd-server -n argocd --timeout=600s
kubectl rollout status statefulset/argocd-application-controller -n argocd --timeout=600s

echo "==> Argo CD pull policy"
./bootstrap/argocd-pull-policy.sh "kind-$CLUSTER"

echo "==> Applications"
kubectl create namespace demo --dry-run=client -o yaml | kubectl apply -f -
kubectl apply -f argocd/
for app in ci-demo-secrets monitoring loki tempo alloy ci-demo ci-demo-canary kyverno supply-chain-policy supply-chain-demo cnpg shortlink; do
  kubectl wait --for=jsonpath='{.status.health.status}'=Healthy "application/$app" -n argocd --timeout=600s
done

echo "==> Done"
curl -s localhost:8080/version || true
echo
