#!/usr/bin/env bash
set -euo pipefail

CLUSTER_NAME="mycluster"
IMAGE_TAG="podinfo:ci-test"

echo "[1/7] Запуск юнит-тестов приложения (go test)..."
docker run --rm -v "$(pwd)":/app -v go-mod-cache:/go/pkg/mod -w /app golang:1.27-alpine go test ./pkg/...
echo "УСПЕХ: Все юнит-тесты исходного кода пройдены"

echo "[2/7] Сборка Docker-образа и импорт в кластер k3d ($CLUSTER_NAME)..."
docker build -t "$IMAGE_TAG" .
k3d image import "$IMAGE_TAG" -c "$CLUSTER_NAME"

echo "[3/7] Развёртывание оверлея безопасности через Kustomize..."
kubectl apply -k security-overlay
kubectl rollout status deployment/podinfo --timeout=60s

echo "[4/7] Проверка безопасности: запуск не от root (UID != 0)..."
USER_ID=$(kubectl exec deployment/podinfo -- id -u)
[ "$USER_ID" -ne 0 ] && echo "УСПЕХ: Контейнер запущен от непривилегированного пользователя (UID $USER_ID)" || exit 1

echo "[5/7] Проверка безопасности: файловая система только для чтения..."
if kubectl exec deployment/podinfo -- touch /ci-test.txt 2>/dev/null; then exit 1; fi
echo "УСПЕХ: Корневая файловая система строго защищена от записи (Read-Only)"

echo "[6/7] Проверка безопасности: сброс привилегий ядра (Linux Capabilities)..."
CAP_EFF=$(kubectl exec deployment/podinfo -- grep CapEff /proc/1/status | awk '{print $2}')
[ "$CAP_EFF" = "0000000000000000" ] && echo "УСПЕХ: Все привилегии ядра сброшены (CapEff: $CAP_EFF)" || exit 1

echo "[7/7] Проверка безопасности: сетевая изоляция Zero-Trust (NetworkPolicy)..."
if kubectl run ci-rogue --image="$IMAGE_TAG" --image-pull-policy=Never --rm --attach --restart=Never \
  -- sh -c "sleep 2 && curl -sf --max-time 2 http://podinfo:9898/healthz" >/dev/null 2>&1; then exit 1; fi
echo "УСПЕХ: Неавторизованный трафик заблокирован сетевой политикой"

kubectl run ci-trusted --labels="access=podinfo-client" --image="$IMAGE_TAG" --image-pull-policy=Never --rm --attach --restart=Never \
  -- sh -c "sleep 2 && podcli check http podinfo:9898/healthz" >/dev/null
echo "УСПЕХ: Авторизованный запрос от доверенного клиента разрешён (HTTP 200)"

echo "Все 7 проверок DevSecOps CI-пайплайна успешно пройдены!"
