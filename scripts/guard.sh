#!/bin/sh
# guard.sh —— 官方 OTA 换掉后端二进制后，自动重新打补丁 → 重建镜像 → 重启 → 验证
# 建议放 cron（每 10 分钟）：
#   echo '*/10 * * * * root /path/to/guard.sh' > /etc/cron.d/mdc-ngi-guard
set -u
HERE=$(cd "$(dirname "$0")/.." && pwd)
BASE=${BASE:-leolitaly/mdc-ngi:latest}
IMAGE=${MDC_IMAGE:-ghcr.io/example/mdc-ngi-pro:latest}
PORT=${PORT:-19218}
BIN=/opt/mdc/builtin/backend/mdc-ngi
LOG=$HERE/guard.log
NOW=$(date '+%Y-%m-%d %H:%M:%S')

log() { echo "[$NOW] $*" | tee -a "$LOG"; }

NAME=$(docker ps --filter "publish=$PORT" --format '{{.Names}}' | head -1)
[ -n "$NAME" ] || NAME=mdcngi-ngi-1
docker inspect "$NAME" >/dev/null 2>&1 || { log "容器 $NAME 不存在，跳过"; exit 0; }

RUN_SUM=$(docker exec "$NAME" sha256sum "$BIN" 2>/dev/null | awk '{print $1}')
EXP_SUM=""
[ -f "$HERE/.build/mdc-ngi.patched" ] && EXP_SUM=$(sha256sum "$HERE/.build/mdc-ngi.patched" | awk '{print $1}')
NEWREL=$(docker exec "$NAME" sh -c 'ls /data/updates/releases 2>/dev/null | wc -l' | tr -d ' \r')

if [ -n "$EXP_SUM" ] && [ "$RUN_SUM" = "$EXP_SUM" ]; then
  log "健康（OTA 新版本数=$NEWREL）"
  exit 0
fi

log "检测到二进制被替换（运行=${RUN_SUM:-?} 期望=${EXP_SUM:-无}，OTA 新版本数=$NEWREL）→ 自动修复"

mkdir -p "$HERE/.build"
docker cp "$NAME:$BIN" "$HERE/.build/mdc-ngi.bin" 2>/dev/null || { log "取二进制失败"; exit 1; }

if python3 "$HERE/scripts/patch_auto.py" "$HERE/.build/mdc-ngi.bin" "$HERE/.build/mdc-ngi.patched" >>"$LOG" 2>&1; then
  log "按字节特征打补丁成功"
else
  log "!! 特征定位失败（版本变化过大），需人工重新分析"
  exit 3
fi

docker build -q -f "$HERE/Dockerfile" -t "$IMAGE" "$HERE" >>"$LOG" 2>&1 || { log "!! 镜像构建失败"; exit 4; }
log "镜像已重建: $IMAGE"

# 用同一个镜像重建容器（compose 文件在数据目录里）
COMPOSE=$(ls /vol*/1000/docker2/mdc-ngi/docker-compose.yml "$HERE/docker-compose.yml" 2>/dev/null | head -1)
if [ -n "$COMPOSE" ]; then
  ( cd "$(dirname "$COMPOSE")" && docker compose -p mdcngi up -d ) >>"$LOG" 2>&1
else
  docker restart "$NAME" >>"$LOG" 2>&1
fi

for i in $(seq 1 60); do
  docker exec "$NAME" python3 -c "import socket,sys;s=socket.socket();s.settimeout(1);sys.exit(0 if s.connect_ex(('127.0.0.1',19217))==0 else 1)" 2>/dev/null && break
  sleep 2
done
STATE=$(docker exec -i "$NAME" python3 -c "import json,urllib.request;print(json.loads(urllib.request.urlopen('http://127.0.0.1:19217/api/license/status',timeout=10).read()).get('state'))" 2>/dev/null)
log "重启后 state=${STATE:-未知}"
case "$STATE" in
  active) log "自动修复完成 ✅" ;;
  *) log "!! 修复后不是 active，人工介入" ;;
esac
