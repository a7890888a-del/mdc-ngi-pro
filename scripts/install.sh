#!/bin/sh
# install.sh —— 一键安装：优先拉预构建镜像，失败则本地从官方镜像提取二进制并打补丁构建
#
#   sudo ./scripts/install.sh                  # 自动
#   sudo ./scripts/install.sh --build          # 强制本地构建
#   sudo ./scripts/install.sh --dir /vol1/1000/docker2/mdc-ngi --port 19218
#   sudo ./scripts/install.sh --image leolitaly/mdc-ngi:pro
set -eu

HERE=$(cd "$(dirname "$0")/.." && pwd)
BASE=${BASE:-leolitaly/mdc-ngi:latest}
IMAGE=${MDC_IMAGE:-ghcr.io/example/mdc-ngi-pro:latest}
TARGET=$HERE
PORT=${PORT:-19218}
TZVAL=${TZ:-Asia/Shanghai}
BUILD=0
UP=1
PROJECT=${PROJECT:-mdcngi}

while [ $# -gt 0 ]; do
  case "$1" in
    --build) BUILD=1 ;;
    --dir) TARGET=$2; shift ;;
    --port) PORT=$2; shift ;;
    --image) IMAGE=$2; shift ;;
    --project) PROJECT=$2; shift ;;
    --no-up) UP=0 ;;
    -h|--help) sed -n '2,12p' "$0"; exit 0 ;;
    *) echo "未知参数: $1"; exit 2 ;;
  esac
  shift
done

say() { printf '\033[36m==>\033[0m %s\n' "$*"; }
die() { printf '\033[31m[!]\033[0m %s\n' "$*" >&2; exit 1; }

command -v docker >/dev/null 2>&1 || die "没有 docker"

have_image() { docker image inspect "$1" >/dev/null 2>&1; }

########################
# 1. 准备镜像
########################
build_local() {
  command -v python3 >/dev/null 2>&1 || die "本地构建需要 python3"
  say "拉取官方镜像 $BASE"
  docker pull "$BASE" >/dev/null
  say "从官方镜像提取后端二进制"
  mkdir -p "$HERE/.build"
  CID=$(docker create "$BASE")
  docker cp "$CID:/opt/mdc/builtin/backend/mdc-ngi" "$HERE/.build/mdc-ngi.bin" >/dev/null
  docker rm -f "$CID" >/dev/null
  say "按字节特征打补丁"
  python3 "$HERE/scripts/patch_auto.py" "$HERE/.build/mdc-ngi.bin" "$HERE/.build/mdc-ngi.patched"
  say "构建 $IMAGE"
  docker build -f "$HERE/Dockerfile" -t "$IMAGE" "$HERE" >/dev/null
  say "本地构建完成: $IMAGE"
}

if [ "$BUILD" = "1" ]; then
  build_local
elif have_image "$IMAGE"; then
  say "本地已有镜像 $IMAGE，直接使用"
else
  say "尝试拉取预构建镜像 $IMAGE"
  if docker pull "$IMAGE" >/dev/null 2>&1; then
    say "拉取成功"
  else
    say "拉取失败（ghcr 私有/未构建/token 未授权）→ 改为本地构建"
    build_local
  fi
fi

########################
# 2. 生成 compose 并启动
########################
mkdir -p "$TARGET"
cat > "$TARGET/docker-compose.yml" <<EOF
services:
  ngi:
    image: $IMAGE
    user: "0:0"
    ports:
      - "$PORT:19218"
    environment:
      TZ: $TZVAL
    volumes:
      - ./data:/data
      - ./downloads:/downloads
      - ./movies:/movies
    stop_grace_period: 40s
    restart: unless-stopped
    security_opt:
      - no-new-privileges:true
    healthcheck:
      test: ["CMD", "python3", "-c", "import socket,sys;s=socket.socket();s.settimeout(2);sys.exit(0 if s.connect_ex(('127.0.0.1',19217))==0 else 1)"]
      interval: 30s
      timeout: 5s
      retries: 5
      start_period: 150s
EOF
mkdir -p "$TARGET/data" "$TARGET/downloads" "$TARGET/movies"
say "compose 已写入 $TARGET/docker-compose.yml"

if [ "$UP" = "1" ]; then
  cd "$TARGET"
  if docker compose version >/dev/null 2>&1; then
    docker compose -p "$PROJECT" up -d
  else
    die "没有 docker compose 插件，请手动 docker run 或安装 compose"
  fi

  say "等待后端就绪（最长 5 分钟）"
  NAME=$(docker ps --filter "publish=$PORT" --format '{{.Names}}' | head -1)
  [ -n "$NAME" ] || die "容器没起来，看 docker ps / docker logs"
  i=0
  while [ $i -lt 150 ]; do
    if docker exec "$NAME" python3 -c "import socket,sys;s=socket.socket();s.settimeout(1);sys.exit(0 if s.connect_ex(('127.0.0.1',19217))==0 else 1)" 2>/dev/null; then
      break
    fi
    i=$((i+1)); sleep 2
  done

  say "校验授权状态"
  docker exec -i "$NAME" python3 - <<'PY' || true
import json, urllib.request
try:
    r = urllib.request.urlopen("http://127.0.0.1:19217/api/license/status", timeout=10)
    s = json.loads(r.read())
    print("   state =", s.get("state"))
except Exception as e:
    print("   status 读取失败:", e)
for p in ("/api/media-library", "/api/media-library/settings"):
    try:
        r = urllib.request.urlopen("http://127.0.0.1:19217" + p, timeout=10)
        print("   %-30s %s" % (p, r.status))
    except Exception as e:
        print("   %-30s %s" % (p, getattr(e, "code", e)))
PY

  cat <<EOF

$(printf '\033[32m✔\033[0m') 安装完成
   地址:   http://<本机IP>:$PORT
   容器:   $NAME
   数据:   $TARGET/data
   自检:   sudo $HERE/scripts/verify.sh
   回滚:   把 $TARGET/docker-compose.yml 里 image 改回 $BASE 后 docker compose up -d
EOF
fi
