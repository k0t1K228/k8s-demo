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

## Мониторинг

Стек kube-prometheus-stack ставится как приложение Argo CD (`argocd/monitoring.yaml`, значения в `platform/kube-prometheus-stack-values.yaml`): оператор Prometheus, сам Prometheus, Grafana и kube-state-metrics. Alertmanager и node-exporter отключены.

- Приложение отдаёт метрики на `/metrics`, а цели для Prometheus описывает объект ServiceMonitor из чарта (включается значением `serviceMonitor.enabled` в `releases/*.yaml`).
- Дашборд `ci-demo` лежит в `charts/ci-demo/files/dashboard.json` и создаётся ConfigMap с меткой `grafana_dashboard`. На нём версии приложения, число доступных реплик, запросы в секунду по версиям (видно деление трафика между основной версией и canary) и по эндпоинтам, средняя задержка.
- Пароль Grafana хранится в запечатанном секрете `grafana-admin` (`secrets/grafana-admin.yaml`). Раньше чарт генерировал новый пароль при каждой синхронизации, поэтому пароль вынесен в секрет.

Доступ к Grafana:

```bash
kubectl port-forward -n monitoring svc/monitoring-grafana 3001:80
kubectl get secret grafana-admin -n monitoring -o jsonpath='{.data.admin-password}' | base64 -d; echo
```

Адрес http://localhost:3001, логин `admin`.

## Автоматический релиз

В репозитории [ci-demo](https://github.com/k0t1K228/ci-demo) при постановке тега `vX.Y.Z` CI собирает и сканирует образ, публикует его в GHCR, а затем задание `update-gitops` меняет `image.tag` в `releases/ci-demo.yaml` этого репозитория (коммит от `ci-demo-bot`). Argo CD замечает коммит и плавно обновляет приложение.

```
git tag vX.Y.Z → образ в GHCR → коммит в k8s-demo → Argo CD → поды
```

Запись в этот репозиторий идёт через fine-grained токен (доступ только к `k8s-demo`, право `Contents: Read and write`), он хранится как секрет `K8S_DEMO_TOKEN` в репозитории `ci-demo`. Срок действия токена 90 дней: после перевыпуска обновите секрет командой `gh secret set K8S_DEMO_TOKEN --repo k0t1K228/ci-demo`.

## Секреты и ключ шифрования

Секреты хранятся в git в зашифрованном виде (Sealed Secrets): `secrets/ci-demo-secret.yaml` и `secrets/grafana-admin.yaml`. Закрытый ключ есть только в кластере и в резервной копии вне репозитория (`~/sealed-secrets-key-backup.yaml`). Контроллер выпускает новый ключ примерно раз в 30 дней, поэтому копию нужно обновлять:

```bash
kubectl get secret -n kube-system -l sealedsecrets.bitnami.com/sealed-secrets-key -o yaml > ~/sealed-secrets-key-backup.yaml
chmod 600 ~/sealed-secrets-key-backup.yaml
```

Без этой копии `bootstrap.sh` не восстановит секреты в новом кластере, и их придётся запечатать заново.

## Логи

Логи подов собирает Grafana Alloy (`platform/alloy-values.yaml`, `argocd/alloy.yaml`) и отправляет в Loki (`platform/loki-values.yaml`, `argocd/loki.yaml`, режим Monolithic, хранение на диске, один экземпляр). Источник данных Loki добавлен в Grafana через значения kube-prometheus-stack. Логи доступны в Grafana на странице Explore и на дашборде `ci-demo` (панели с числом строк по подам, HTTP-ошибками и потоком логов). Пример запроса: `{namespace="demo", app=~"ci-demo.*"}`.

Логи хранятся на томе внутри кластера и теряются при его пересоздании: это учебная конфигурация без объектного хранилища и политики хранения.

## Проверка подписи образов (supply chain)

Образ [supply-chain-demo](https://github.com/k0t1K228/supply-chain-demo) собирается, сканируется (Trivy) и подписывается без ключей (Cosign, OIDC) в GitHub Actions. В кластере Kyverno пропускает в namespace `supply-chain` только образы, подписанные этим workflow.

## Подпись и допуск ci-demo

Образы [ci-demo](https://github.com/k0t1K228/ci-demo) подписываются в CI (Cosign, keyless), а в `releases/*.yaml` бот записывает `tag@digest`. В Git лежит неизменяемая ссылка на образ, и она совпадает с тем, что подставляет Kyverno, поэтому приложения остаются `Synced`.

В namespace `demo` действует политика `require-signed-ci-demo-images` (режим Deny, исходник в репозитории [supply-chain-demo](https://github.com/k0t1K228/supply-chain-demo)): принимаются только образы `ci-demo`, подписанные workflow `ci.yml` на релизных тегах `v*`. Основной и canary-релиз должны указывать на подписанные версии (0.5.0 и новее): более старые образы Kyverno отклонит.

Ограничения: политика проверяет только образы по имени `ci-demo*`, а `failurePolicy: Ignore` означает, что при недоступности Kyverno pod'ы создаются без проверки.

`bootstrap/argocd-pull-policy.sh` переключает Argo CD на `imagePullPolicy: IfNotPresent`, чтобы после перезапуска хоста он поднимался без сети.

## Сбой DNS после перезагрузки

Симптомы: Argo CD показывает `Unknown` с ошибкой `lookup github.com ... server misbehaving`, новые образы не скачиваются (`ImagePullBackOff`).

Причина: нода kind запоминает внешние DNS-серверы хоста при создании контейнера; если Docker стартовал раньше сети, там остаётся `127.0.0.1`.

Постоянное решение: задать DNS для контейнеров Docker в `/etc/docker/daemon.json` и перезапустить Docker (все контейнеры при этом перезапустятся):

```json
{"dns": ["1.1.1.1", "8.8.8.8"]}
```

Разовая правка без перезапуска Docker (до следующего перезапуска контейнера):

```bash
docker exec demo-control-plane sh -c 'printf "nameserver 1.1.1.1\nnameserver 8.8.8.8\noptions ndots:0\n" > /etc/resolv.conf'
```

В сетях, блокирующих внешний DNS, укажите DNS-сервер текущей сети.

## Трассировка (OpenTelemetry + Tempo)

Приложение ci-demo отправляет трейсы по OTLP/HTTP в Alloy (`alloy.monitoring.svc:4318`), Alloy пересылает их в Tempo (`argocd/tempo.yaml`, чарт grafana-community/tempo, хранение 24 часа, том 5 ГБ). В Grafana добавлен источник Tempo: из спана кнопка `Logs for this span` ведёт в Loki (метка `app` сопоставляется с `service.name`), а у источника Loki настроено поле TraceID, которое открывает трейс по `trace_id=...` из строки лога.

Включение: `tracing.enabled: true` в `releases/*.yaml` (по умолчанию выключено). Имя сервиса в трейсах равно имени релиза (`ci-demo`, `ci-demo-canary`). Запросы `/health` и `/metrics` не трассируются. Трассируются только версии приложения с поддержкой OpenTelemetry (0.6.0 и новее).

Проверка: `curl localhost:8080/hello`, затем Grafana → Explore → Tempo → Search → сервис `ci-demo`.

Ограничения: трейсы хранятся 24 часа на локальном диске; генерация метрик по спанам (RED, граф сервисов) не включена.

## shortlink

Второе приложение, [shortlink](https://github.com/k0t1K228/shortlink): сервис коротких ссылок с базой PostgreSQL. Оператор CloudNativePG ставится приложением `argocd/cnpg.yaml`, чарт `charts/shortlink` создаёт кластер базы, Job с миграциями и два пода приложения. Версия образа задаётся в `releases/shortlink.yaml`.

Адрес http://shortlink.localhost:8080. Данные базы лежат на томе внутри кластера и теряются при его пересоздании, резервное копирование не настроено.

Мониторинг shortlink (`monitoring.enabled` в чарте): ServiceMonitor, дашборд `shortlink` в Grafana и два алерта, `ShortlinkUnavailable` и `ShortlinkHighErrorRate`. Алерты видны в Prometheus; Alertmanager в кластере отключён.