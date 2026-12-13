#!/usr/bin/env bash
# Argo CD из манифеста ставится с imagePullPolicy: Always. Переключаем на IfNotPresent,
# чтобы после перезапуска Docker/хоста он поднимался без доступа к registry.
set -euo pipefail
CTX=${1:-kind-demo}
for r in statefulset/argocd-application-controller \
         deployment/argocd-applicationset-controller deployment/argocd-dex-server \
         deployment/argocd-notifications-controller deployment/argocd-redis \
         deployment/argocd-repo-server deployment/argocd-server; do
  kubectl --context "$CTX" -n argocd get "$r" -o json \
  | jq '.spec.template.spec |= (.containers |= map(.imagePullPolicy = "IfNotPresent")
        | if .initContainers then .initContainers |= map(.imagePullPolicy = "IfNotPresent") else . end)' \
  | kubectl --context "$CTX" replace -f -
  kubectl --context "$CTX" -n argocd rollout status "$r" --timeout=300s
done
