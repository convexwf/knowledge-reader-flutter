#!/usr/bin/env bash
set -Eeuo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SUITE_DIR="${KNOWLEDGE_SUITE_DIR:-$(cd "$SCRIPT_DIR/../knowledge-suite" 2>/dev/null && pwd || true)}"
ANDROID_PROJECT_DIR="$SCRIPT_DIR/knowledge_reader"
SERVICE_NAME="knowledge-ingest-server"

fail() {
  printf '错误：%s\n' "$1" >&2
  exit 1
}

if [[ ! -d "$SUITE_DIR" || ! -f "$SUITE_DIR/docker-compose.yml" ]]; then
  fail "找不到 knowledge-suite。可设置 KNOWLEDGE_SUITE_DIR 指向其目录。"
fi

for command_name in docker adb curl python3; do
  command -v "$command_name" >/dev/null 2>&1 || fail "缺少命令：$command_name"
done

FLUTTER_BIN="${FLUTTER_BIN:-$(command -v flutter || true)}"
if [[ -z "$FLUTTER_BIN" ]]; then
  for candidate in \
    "$HOME/flutter/bin/flutter" \
    "$HOME/development/flutter/bin/flutter" \
    "$HOME/work/convexwf/flutter_3.47.7-stable/bin/flutter"; do
    if [[ -x "$candidate" ]]; then
      FLUTTER_BIN="$candidate"
      break
    fi
  done
fi
[[ -n "$FLUTTER_BIN" && -x "$FLUTTER_BIN" ]] || \
  fail "找不到 Flutter。请将 flutter 加入 PATH，或设置 FLUTTER_BIN。"

docker compose version >/dev/null 2>&1 || fail "当前 Docker 不支持 docker compose。"
docker info >/dev/null 2>&1 || fail "Docker 未启动，请先启动 Docker Desktop。"

compose() {
  docker compose --project-directory "$SUITE_DIR" \
    -f "$SUITE_DIR/docker-compose.yml" "$@"
}

printf '启动本地 Suite server…\n'
compose up -d "$SERVICE_NAME"

PORT_BINDING="$(compose port "$SERVICE_NAME" 18765 | head -n 1)"
SERVER_PORT="${PORT_BINDING##*:}"
[[ "$SERVER_PORT" =~ ^[0-9]+$ ]] || fail "无法读取服务端口映射：$PORT_BINDING"
SERVER_BASE_URL="http://127.0.0.1:$SERVER_PORT"

printf '等待服务端健康检查'
SERVER_READY=false
for _ in $(seq 1 90); do
  if curl --silent --show-error --fail \
    "$SERVER_BASE_URL/api/health" >/dev/null 2>&1; then
    SERVER_READY=true
    break
  fi
  printf '.'
  sleep 2
done
printf '\n'
[[ "$SERVER_READY" == true ]] || \
  fail "服务端未就绪。可查看日志：cd '$SUITE_DIR' && docker compose logs $SERVICE_NAME"

SERVER_TOKEN="$(compose exec -T "$SERVICE_NAME" printenv KNOWLEDGE_TOKEN 2>/dev/null || true)"
[[ -n "$SERVER_TOKEN" ]] || SERVER_TOKEN="dev-token"

if [[ -n "${DEVICE_ID:-}" ]]; then
  SELECTED_DEVICE="$DEVICE_ID"
else
  DEVICE_IDS=()
  while IFS= read -r device_id; do
    [[ -n "$device_id" ]] && DEVICE_IDS+=("$device_id")
  done < <(adb devices | awk 'NR > 1 && $2 == "device" { print $1 }')

  case "${#DEVICE_IDS[@]}" in
    0)
      adb devices -l
      fail "没有已连接的 Android 设备或 emulator。启动 emulator 后重试，或设置 DEVICE_ID。"
      ;;
    1) SELECTED_DEVICE="${DEVICE_IDS[0]}" ;;
    *)
      printf '检测到多个 Android 设备：\n' >&2
      printf '  %s\n' "${DEVICE_IDS[@]}" >&2
      fail "请用 DEVICE_ID=<设备 ID> ./run-local.sh 选择目标设备。"
      ;;
  esac
fi

printf '连接端口到设备 %s…\n' "$SELECTED_DEVICE"
adb -s "$SELECTED_DEVICE" reverse "tcp:$SERVER_PORT" "tcp:$SERVER_PORT"

DEFINE_FILE="$(mktemp "${TMPDIR:-/tmp}/knowledge-reader-local.XXXXXX")"
chmod 600 "$DEFINE_FILE"
cleanup() {
  rm -f "$DEFINE_FILE"
}
trap cleanup EXIT

SERVER_BASE_URL="$SERVER_BASE_URL" SERVER_TOKEN="$SERVER_TOKEN" \
  python3 - "$DEFINE_FILE" <<'PY'
import json
import os
import sys

path = sys.argv[1]
with open(path, "w", encoding="utf-8") as output:
    json.dump(
        {
            "SERVER_BASE_URL": os.environ["SERVER_BASE_URL"],
            "SERVER_TOKEN": os.environ["SERVER_TOKEN"],
            "SERVER_CONFIG_OVERRIDE": "true",
        },
        output,
    )
PY

printf '启动 Flutter app（本地地址：%s）…\n' "$SERVER_BASE_URL"
cd "$ANDROID_PROJECT_DIR"
"$FLUTTER_BIN" run \
  -d "$SELECTED_DEVICE" \
  --dart-define-from-file="$DEFINE_FILE" \
  "$@"
