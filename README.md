# k8s-demo

Учебный проект по Kubernetes и GitOps. Приложение из репозитория [ci-demo](https://github.com/k0t1K228/ci-demo) (FastAPI, образ `ghcr.io/k0t1k228/ci-demo`) работает в локальном кластере kind, а весь кластер воссоздаётся из git одной командой.

## Как это устроено

```
git push в этот репозиторий
        │
        ▼
Argo CD (в кластере) сравнивает git и кластер и сам применяет разницу
  ├─ ci-demo          Helm-чарт charts/ci-demo + releases/ci-demo.yaml
  ├─ ci-demo-canary   тот же чарт + releases/ci-demo-canary.yaml
  └─ ci-demo-secrets  запечатанный секрет из secrets/

Запрос пользователя:
localhost:8080 → NodePort 30080 → Traefik (Gateway API) → HTTPRoute → Service → поды
                                                         └─ веса: основная версия / canary
```

## Что здесь есть

- **Helm-чарт** приложения: Deployment (проверки готовности и живости, лимиты, плавное обновление без простоя), Service, ConfigMap, HTTPRoute. Хэш конфигурации в аннотации перезапускает поды при изменении ConfigMap.
- **Gateway API и Traefik** вместо ingress-nginx (его поддержка закончилась в марте 2026).
- **Canary-выкладка**: два релиза чарта (0.3.0 и 0.2.0), доля трафика задаётся весами в `releases/ci-demo.yaml` и меняется коммитом.
- **GitOps на Argo CD**: автосинхронизация, `prune` и `selfHeal` (ручные правки кластера откатываются).
- **Секреты в git** через Sealed Secrets: в репозитории только шифртекст, расшифровать его может контроллер с закрытым ключом.
- **Кластер с нуля** одной командой: `bootstrap/bootstrap.sh`.

## Быстрый старт

Нужны: Docker, `kind`, `kubectl`, `helm`, `kubeseal` и резервная копия ключа Sealed Secrets (по умолчанию `~/sealed-secrets-key-backup.yaml`, в git её нет).

```bash
./bootstrap/bootstrap.sh
curl localhost:8080/version
```

Скрипт создаёт кластер, ставит Gateway API CRD, Traefik, восстанавливает ключ и ставит контроллер Sealed Secrets, затем Argo CD и приложения. Дальше приложения подтягиваются из git. Если кластер `demo` уже существует, скрипт остановится: удалите его командой `kind delete cluster --name demo`.

Интерфейс Argo CD:

```bash
kubectl port-forward svc/argocd-server -n argocd 8443:443
kubectl -n argocd get secret argocd-initial-admin-secret -o jsonpath="{.data.password}" | base64 -d; echo
```

Адрес `https://localhost:8443`, логин `admin`.

## Типичные операции

Изменить долю canary-трафика: поправить `weight` в `releases/ci-demo.yaml`, закоммитить и отправить. Argo CD применит изменения (до трёх минут, либо кнопка Refresh).

Откат: `git revert <коммит>` и push. Перед откатом проверяйте состав коммита (`git show --stat`), он удаляет всё, что коммит добавил.

Создать новый секрет:

```bash
kubectl create secret generic NAME -n demo --from-literal=KEY=VALUE --dry-run=client -o yaml \
  | kubeseal --namespace demo --format yaml > secrets/NAME.yaml
```

## Структура

```
kind-config.yaml         конфигурация кластера (порт 8080 на localhost)
bootstrap/bootstrap.sh   кластер с нуля
platform/                значения Traefik
charts/ci-demo/          Helm-чарт приложения
releases/                значения релизов (основная версия и canary)
secrets/                 запечатанный секрет
argocd/                  объекты Application для Argo CD
manifests/               ручные манифесты (первый шаг, для сравнения)
```

## Выкладка в Kubernetes

При постановке тега `vX.Y.Z` задание `update-gitops` в конвейере меняет тег образа в репозитории развёртывания [k8s-demo](https://github.com/k0t1K228/k8s-demo), откуда Argo CD выкатывает новую версию в кластер. Цепочка: `git tag` → тесты → образ → скан Trivy → GHCR → коммит в k8s-demo → Argo CD → поды.

Для записи в k8s-demo используется секрет репозитория `K8S_DEMO_TOKEN` (fine-grained токен только на один репозиторий, срок 90 дней).
