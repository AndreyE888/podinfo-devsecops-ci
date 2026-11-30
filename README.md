# DevSecOps CI Pipeline for Kubernetes (`podinfo` + `k3d`)

Автоматизированный CI-пайплайн для сборки, аудита безопасности и интеграционного тестирования микросервиса в эфемерном кластере Kubernetes (`k3d`).

> **Источник приложения:** В качестве тестируемого сервиса использован open-source проект [stefanprodan/podinfo](https://github.com/stefanprodan/podinfo) (лицензия Apache 2.0). Вся инфраструктура тестирования, политики безопасности (`securityContext`, `NetworkPolicy`) и скрипты CI-пайплайна разработаны в рамках данного проекта.

## Содержание

- [Цель](#цель)
- [Архитектура стенда](#архитектура-стенда)
- [Этапы работы](#этапы-работы)

## Цель

Построить воспроизводимый **DevSecOps CI-пайплайн** на базе легковесного мультинодового кластера **k3d** для автоматической сборки микросервиса `podinfo` из исходного кода, контроля безопасности (`non-root`, `readOnlyRootFilesystem`, `NetworkPolicy`, сканирование уязвимостей) и интеграционного тестирования перед выкатом в продакшн.


**Примечание:** все команды ниже выполняются в терминале WSL2 (Ubuntu) в корневой директории проекта `~/podinfo-devsecops-ci`.


## Архитектура стенда

| Компонент | Роль | Конфигурация / Назначение |
|---|---|---|
| **WSL2 (Ubuntu)** | Хост-окружение | Среда разработки, сборки Docker-образов и запуска CI-скриптов |
| **k3d-mycluster-server-0** | Control Plane | Управляющий узел Kubernetes (`v1.35.5+k3s1`) |
| **k3d-mycluster-agent-0** | Worker Node 1 | Рабочий узел для размещения подов приложения и тестовых клиентов |
| **k3d-mycluster-agent-1** | Worker Node 2 | Второй рабочий узел для проверки межсетевого взаимодействия и `NetworkPolicy` |
| **k3d-mycluster-serverlb** | LoadBalancer | Встроенный прокси-балансировщик (проброс порта `8080:80`) |

## Этапы работы

### Этап 1: Развёртывание мультинодового кластера k3d

**Зачем:** создать изолированный локальный кластер Kubernetes внутри Docker-контейнеров с двумя рабочими узлами (для проверки межсетевого взаимодействия и политик `NetworkPolicy`) и пробросом порта `8080` для доступа к веб-интерфейсу сервиса.

**Команды:**

```bash
k3d cluster create mycluster --agents 2 -p "8080:80@loadbalancer"
k3d cluster list
kubectl get nodes
```

<img width="2374" height="1305" alt="image" src="https://github.com/user-attachments/assets/f5f33575-72a6-458f-a433-a911b8b56834" />


Кластер `mycluster` успешно развёрнут за 20 секунд. Вывод `k3d cluster list` подтверждает запуск 1 управляющего узла (`SERVERS: 1/1`), 2 рабочих узлов (`AGENTS: 2/2`) и встроенного балансировщика нагрузки (`LOADBALANCER: true`). Все три ноды в кластере перешли в статус `Ready` (версия Kubernetes `v1.35.5+k3s1`).


### Этап 2: Клонирование исходного кода тестируемого приложения

**Зачем:** получить исходный код эталонного микросервиса `podinfo` (включая `Dockerfile` и манифесты `kustomize`) без загрузки многолетней истории коммитов (`--depth 1`) для экономии времени и дискового пространства.

**Команды:**

```bash
git clone --depth 1 https://github.com/stefanprodan/podinfo ~/podinfo-devsecops-ci
cd ~/podinfo-devsecops-ci/
```

<img width="1719" height="227" alt="image" src="https://github.com/user-attachments/assets/692fb329-cce0-4ecc-8cac-7a5575a25ae5" />

Репозиторий успешно склонирован в директорию `/home/andrey/podinfo-devsecops-ci` (скачано 658 объектов, общий объём 1.32 МБ). Оригинальный файл `LICENSE` (Apache 2.0) сохранён в корне проекта в соответствии с требованиями open-source лицензирования.

### Этап 3: Сборка Docker-образа приложения

**Зачем:** скомпилировать исходный код микросервиса `podinfo` (на языке Go) и упаковать его в минималистичный, безопасный контейнерный образ `podinfo:ci-test` на базе Alpine Linux (многоэтапная сборка multi-stage build с запуском от непривилегированного пользователя `app`).

**Команда:**

```bash
docker build -t podinfo:ci-test .
```

<img width="1731" height="1160" alt="image" src="https://github.com/user-attachments/assets/228412af-1a1a-40d2-90df-960db9d2242a" />

Сборка образа `podinfo:ci-test` успешно завершена (`FINISHED`). При первом запуске основное время ушло на скачивание базового слоя компилятора `golang:1.27-alpine` (`71.22 МБ`), тогда как загрузка зависимостей (`go mod download`) и компиляция бинарников `podinfo` и `podcli` заняли менее минуты. В дальнейшем за счёт локального кэширования слоёв Docker пересборка будет занимать несколько секунд.


### Этап 4: Импорт локального образа в кластер k3d

**Зачем:** передать свежесобранный Docker-образ `podinfo:ci-test` во внутреннее хранилище образов (`containerd`) всех узлов кластера `mycluster`, чтобы Kubernetes мог запускать поды локально без публикации в публичный Docker Hub.

**Команды:**

```bash
k3d image import podinfo:ci-test -c mycluster
docker exec k3d-mycluster-server-0 crictl images
```

<img width="1759" height="492" alt="image" src="https://github.com/user-attachments/assets/8cc710a0-a9f3-4265-a9e2-de0986925af0" />

Образ `podinfo:ci-test` (размер `37.1 МБ`) успешно импортирован во все три узла кластера (`server-0`, `agent-0`, `agent-1`) за 10 секунд. Проверка через `crictl images` внутри управляющей ноды подтверждает, что образ зарегистрирован в локальном runtime кластера и готов к развёртыванию.

### Этап 5: Создание DevSecOps-оверлея (Kustomize) с усиленной безопасностью

**Зачем:** усилить конфигурацию развёртывания `podinfo` в соответствии со строгим стандартом безопасности Kubernetes (Pod Security Standards — профиль `Restricted`), не изменяя при этом оригинальные манифесты upstream-репозитория.

**Команды:**

```bash
mkdir security-overlay
nano security-overlay/security-patch.yaml
nano security-overlay/kustomization.yaml
```
**Содержимое `security-overlay/security-patch.yaml`:**

```yaml
apiVersion: apps/v1
kind: Deployment
metadata:
  name: podinfo
spec:
  template:
    spec:
      securityContext:
        runAsNonRoot: true
        runAsUser: 100
        runAsGroup: 101
        fsGroup: 101
        seccompProfile:
          type: RuntimeDefault
      containers:
      - name: podinfod
        image: podinfo:ci-test
        imagePullPolicy: Never
        securityContext:
          allowPrivilegeEscalation: false
          readOnlyRootFilesystem: true
          capabilities:
            drop:
              - ALL
```

**Содержимое `security-overlay/kustomization.yaml`:**

```yaml
apiVersion: kustomize.config.k8s.io/v1beta1
kind: Kustomization
resources:
  - ../kustomize
patches:
  - path: security-patch.yaml
```

<img width="1198" height="921" alt="image" src="https://github.com/user-attachments/assets/c8ea1e7c-1f0f-4f85-9c21-53d44f71a2d9" />

Создана директория `security-overlay`, объединяющая базовые манифесты `../kustomize` с кастомным патчем безопасности `security-patch.yaml`:
*   **Использование локального образа:** заданы `image: podinfo:ci-test` и `imagePullPolicy: Never` для работы с образом из внутреннего хранилища `k3d`.
*   **Защита на уровне пода:** включены обязательный запуск от непривилегированного пользователя (`runAsNonRoot: true`, UID `100`, GID `101`) и стандартный профиль фильтрации системных вызовов ядра (`seccompProfile: RuntimeDefault`).
*   **Защита на уровне контейнера:** запрещено повышение привилегий (`allowPrivilegeEscalation: false`), корневая файловая система переведена в режим «только для чтения» (`readOnlyRootFilesystem: true`) и сброшены все Linux capabilities (`drop: ["ALL"]`).


### Этап 6: Развёртывание защищённого приложения и проверка в Runtime

**Зачем:** применить усиленный `Kustomize`-оверлей к кластеру `k3d`, дождаться успешного запуска реплик и на живом контейнере убедиться, что приложение функционирует под жёсткими ограничениями безопасности (`non-root`, `readOnlyRootFilesystem`).

**Команды:**

```bash
kubectl apply -k security-overlay
kubectl rollout status deployment/podinfo --timeout=60s
kubectl get pods -o wide
kubectl exec deployment/podinfo -- id
```

<img width="1746" height="364" alt="image" src="https://github.com/user-attachments/assets/7bbc330e-56d9-4a0d-bcf4-8b568e3e1c79" />

Конфигурация успешно развёрнута (`deployment "podinfo" successfully rolled out`):
*   Kubernetes автоматически распределил две реплики приложения по обоим рабочим узлам кластера (`k3d-mycluster-agent-0` и `k3d-mycluster-agent-1`), обеспечивая отказоустойчивость.
*   Вывод `kubectl exec deployment/podinfo -- id` подтверждает, что процесс внутри контейнера запущен от непривилегированного пользователя **`uid=100(app) gid=101(app)`**, а корневая файловая система закрыта на запись без ущерба для работоспособности сервиса.


### Этап 7: Настройка сетевой изоляции (`NetworkPolicy`)

**Зачем:** реализовать модель сетевой безопасности **Zero Trust** внутри кластера — заблокировать весь несанкционированный входящий трафик к подам `podinfo` и разрешить подключения только от доверенных клиентов с меткой `access: podinfo-client` на порт `9898`.

**Команды:**

```bash
nano security-overlay/network-policy.yaml
nano security-overlay/kustomization.yaml
kubectl apply -k security-overlay
kubectl get networkpolicy
```

**Содержимое `security-overlay/network-policy.yaml`:**

```yaml
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: podinfo-allow-authorized-only
spec:
  podSelector:
    matchLabels:
      app: podinfo
  policyTypes:
    - Ingress
  ingress:
    - from:
        - podSelector:
            matchLabels:
              access: podinfo-client
      ports:
        - protocol: TCP
          port: 9898
```

**Содержимое обновлённого `security-overlay/kustomization.yaml`:**

```yaml
apiVersion: kustomize.config.k8s.io/v1beta1
kind: Kustomization
resources:
  - ../kustomize
  - network-policy.yaml
patches:
  - path: security-patch.yaml
```

<img width="1184" height="968" alt="image" src="https://github.com/user-attachments/assets/38dad13e-9cc5-46bc-bcb9-3dfe9ad7a715" />

Сетевая политика `podinfo-allow-authorized-only` успешно создана и привязана к подам с меткой `app=podinfo` (`POD-SELECTOR: app=podinfo`). Все остальные ресурсы (`Service`, `HPA`) остались без изменений.


### Этап 8: Тестирование сетевой изоляции и защиты файловой системы

**Зачем:** на практике убедиться, что все внедрённые барьеры безопасности реально работают: доверенный клиент получает доступ к сервису, неавторизованный под жёстко блокируется политикой `NetworkPolicy`, а запись в корневую файловую систему контейнера запрещена.

**Команды:**

```bash
# 1. Позитивный тест: запрос от доверенного клиента с меткой access=podinfo-client
kubectl run ok-client --labels="access=podinfo-client" --image=podinfo:ci-test --image-pull-policy=Never --rm --attach --restart=Never -- sh -c "sleep 2 && podcli check http podinfo:9898/healthz"

# 2. Негативный тест: запрос от неавторизованного клиента без метки
kubectl run bad-client --image=podinfo:ci-test --image-pull-policy=Never --rm --attach --restart=Never -- sh -c "sleep 2 && curl -sS --max-time 2 http://podinfo:9898/healthz"

# 3. Тест неизменяемости файловой системы (readOnlyRootFilesystem: true)
kubectl exec deployment/podinfo -- touch /hacked.txt
```

<img width="2525" height="450" alt="image" src="https://github.com/user-attachments/assets/5ee67687-09c1-4392-b767-51dd8056360c" />

**Разбор результата и ключевых параметров:**
*   **Зачем нужны флаги `kubectl run`:** `--image-pull-policy=Never` запрещает скачивание образа из интернета (используется локальный `podinfo:ci-test`), `--restart=Never` запускает одноразовый тестовый контейнер вместо бесконечного цикла перезапусков, а `--rm --attach` выводит логи в терминал и сразу удаляет под после завершения проверки.
*   **Зачем нужна пауза `sleep 2`:** встроенный в `k3s` сетевой контроллер (`kube-router`) обновляет правила `iptables` на узлах кластера асинхронно при появлении нового IP-адреса пода. Задержка в 2 секунды гарантирует, что правила сетевой политики успели примениться до отправки запроса.
*   **Итоги всех трёх проверок:**
    1. **`ok-client` (PASS):** клиент с меткой `access=podinfo-client` успешно прошёл фильтрацию `NetworkPolicy`, а встроенная утилита `podcli` подтвердила ответ **`status code: 200`**.
    2. **`bad-client` (BLOCKED):** неавторизованный запрос без метки был заблокирован сетевой политикой (**`Could not connect to server`**).
    3. **`Read-only file system` (BLOCKED):** попытка создать файл `/hacked.txt` внутри контейнера завершилась ошибкой, подтверждая защиту от модификации файлов при компрометации приложения.



### Этап 9: Создание единого DevSecOps CI-скрипта

**Зачем:** объединить все этапы тестирования кода, сборки образа, харденинга манифестов и проверки безопасности в живом кластере `k3d` в один воспроизводимый Bash-скрипт (`scripts/ci-pipeline.sh`). При провале любой из 7 проверок скрипт немедленно прерывает выполнение с кодом ошибки (`set -euo pipefail`), блокируя выпуск небезопасной сборки.

**Команды:**

```bash
mkdir -p scripts
nano scripts/ci-pipeline.sh
chmod +x scripts/ci-pipeline.sh
```
<img width="1775" height="1077" alt="image" src="https://github.com/user-attachments/assets/7faf2eda-9682-4bbd-aec5-6037a7f2fa0b" />

Скрипт `scripts/ci-pipeline.sh` создан и наделён правами на исполнение (`chmod +x`). В него заложены 7 последовательных контрольных точек:
1. **`[1/7]` Unit-тесты приложения (`go test ./pkg/...`):** прогон встроенных тестов исходного кода с кэшированием зависимостей через том `go-mod-cache`.
2. **`[2/7]` Сборка и импорт образа:** сборка `podinfo:ci-test` и импорт во внутреннее хранилище нод кластера `mycluster`.
3. **`[3/7]` Деплой усиленной конфигурации:** применение манифестов через `Kustomize` (`security-overlay`) и ожидание готовности подов.
4. **`[4/7]` Проверка непривилегированного запуска:** контроль того, что процесс запущен от пользователя с `UID != 0` (`UID 100`).
5. **`[5/7]` Проверка защиты файловой системы:** контроль запрета на создание файлов в корневой директории (`Read-only file system`).
6. **`[6/7]` Проверка сброса привилегий ядра:** проверка параметра `CapEff` (`0000000000000000` — все Linux capabilities сброшены).
7. **`[7/7]` Проверка сетевой изоляции (`NetworkPolicy`):** негативный тест блокировки неавторизованного пода (`ci-rogue`) и позитивный тест доступа от доверенного клиента (`ci-trusted`).


### Этап 10: Запуск и верификация DevSecOps CI-пайплайна

**Зачем:** провести сквозное тестирование всего автоматизированного конвейера одной командой и убедиться, что все 7 этапов (от компиляции и юнит-тестов Go до проверки сетевой изоляции в работающем кластере) завершаются без ошибок.

**Команда:**

```bash
./scripts/ci-pipeline.sh
```

<img width="2520" height="1272" alt="image" src="https://github.com/user-attachments/assets/55e68fe5-b4dd-436d-ba19-0ad0cbf235a3" />

<img width="2485" height="825" alt="image" src="https://github.com/user-attachments/assets/e3fefef8-af7b-4e9a-a33d-8a93ce3b6154" />

Пайплайн отработал полностью в автоматическом режиме за ~1 минуту:
*   **Уровень приложения (`[1/7]`–`[2/7]`):** пройдено более 45 встроенных модульных тестов приложения в 11 пакетах (`api/grpc`, `api/http`, `environ`, `fscache`, `keypair`, `signals`, `spiffe`, `store`, `telemetry`, `token`, `tracker`). В CI-скрипте команда `go test ./pkg/...` намеренно запущена без флага `-v` (verbose), чтобы не перегружать лог пайплайна — в консоль выводится сводный статус `ok` по каждому пакету, а подробности печатаются только при падении теста. После тестирования образ `podinfo:ci-test` пересобран и импортирован в ноды кластера.
*   **Уровень инфраструктуры и безопасности (`[3/7]`–`[7/7]`):** подтверждён запуск от непривилегированного пользователя (`UID 100`), защита файловой системы от записи (`Read-Only`), полный сброс привилегий ядра (`CapEff: 0000000000000000`) и корректная работа `NetworkPolicy` (блокировка неавторизованного пода и пропуск доверенного клиента со статусом `200 OK`).



### Этап 11: Подключение облачного CI через GitHub Actions

**Зачем:** перевести разработанный конвейер в полностью автономный режим (Continuous Integration) — чтобы при каждом `push` или `pull_request` в ветку `main` серверы GitHub самостоятельно разворачивали эфемерный кластер `k3d`, запускали скрипт `scripts/ci-pipeline.sh` и блокировали слияние кода при провале любой из 7 проверок безопасности.

**Команды:**

```bash
mkdir -p .github/workflows
nano .github/workflows/ci.yml
cat .github/workflows/ci.yml
```

<img width="1124" height="1399" alt="image" src="https://github.com/user-attachments/assets/0808718e-a627-4c5c-a626-1d175eb10782" />

Создан конфигурационный файл `.github/workflows/ci.yml`:
*   **Триггеры (`on: push / pull_request`):** пайплайн запускается автоматически при изменении кода в основной ветке `main`.
*   **Эфемерная среда (`AbsaOSS/k3d-action@v2`):** на облачном раннере `ubuntu-latest` разворачивается идентичный мультинодовый кластер `mycluster` (`--agents 2`), после чего вызывается единый скрипт проверки `./scripts/ci-pipeline.sh`.
*   **Гарантированная очистка (`if: always()`):** по завершении тестов временный кластер удаляется в любом случае, независимо от результата прогона.


### Этап 12: Проверка автоматического запуска в облаке GitHub Actions

**Зачем:** убедиться, что при отправке изменений (`git push`) в ветку `main` облачный раннер GitHub самостоятельно клонирует `podinfo`, разворачивает временный кластер `k3d`, успешно прогоняет все 7 проверок безопасности и удаляет кластер после завершения.

<img width="2017" height="1280" alt="image" src="https://github.com/user-attachments/assets/55002173-0112-4819-beb0-3800052c9d57" />

Облачный пайплайн успешно завершился за 4 минуты 10 секунд (`build-and-test succeeded`):
*   **Автономная сборка и тестирование:** виртуальная машина `ubuntu-latest` на стороне GitHub автоматически развернула мультинодовый кластер `mycluster`, прогнала юнит-тесты Go, собрала образ и подтвердила выполнение всех политик безопасности (`UID 100`, `Read-Only`, `CapEff: 0000000000000000`, `NetworkPolicy`).
*   **Очистка ресурсов:** по завершении проверок временный кластер был автоматически удалён (`Successfully deleted cluster mycluster!`).

---

## Итоги и результаты

В результате работы построен воспроизводимый **DevSecOps CI-конвейер** для тестирования микросервисных приложений в Kubernetes:
*   **Усилена безопасность контейнера (`security-overlay/`):** конфигурация развёртывания приведена к профилю Kubernetes Pod Security Standards `Restricted` (`non-root` UID `100`, `readOnlyRootFilesystem: true`, сброс всех Linux capabilities, `seccompProfile: RuntimeDefault`).
*   **Реализована сетевая изоляция Zero Trust (`network-policy.yaml`):** закрыт весь несанкционированный входящий трафик к сервису, доступ разрешён только доверенным клиентам с меткой `access: podinfo-client`.
*   **Автоматизирован контроль качества и безопасности (`scripts/ci-pipeline.sh`, `.github/workflows/ci.yml`):** объединены модульные тесты исходного кода (`go test`) и 5 runtime-проверок безопасности в живом мультинодовом кластере `k3d` с автоматическим запуском в облаке GitHub Actions при каждом изменении кода.





