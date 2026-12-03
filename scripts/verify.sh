#!/bin/sh
# verify.sh —— 健康自检：镜像标签 / 二进制完整性 / 三处补丁字节 / 授权状态 / PRO 接口
set -u
HERE=$(cd "$(dirname "$0")/.." && pwd)
BIN=/opt/mdc/builtin/backend/mdc-ngi
PORT=${PORT:-19218}
FAIL=0

NAME=$(docker ps --filter "publish=$PORT" --format '{{.Names}}' | head -1)
[ -n "$NAME" ] || NAME=mdcngi-ngi-1
echo "=== 1. 容器 ==="
docker ps --filter "name=$NAME" --format '{{.Names}} | {{.Image}} | {{.Status}}' || { echo "[NG] 容器不在运行"; exit 1; }

IMG=$(docker inspect "$NAME" --format '{{.Config.Image}}' 2>/dev/null)
case "$IMG" in
  *:latest) echo "[NG] 镜像标签是 latest（未解锁）: $IMG"; FAIL=1 ;;
  *) echo "[OK] 镜像: $IMG" ;;
esac

echo
echo "=== 2. 二进制完整性 ==="
RUN_SUM=$(docker exec "$NAME" sha256sum "$BIN" 2>/dev/null | awk '{print $1}')
if [ -f "$HERE/.build/mdc-ngi.patched" ]; then
  EXP_SUM=$(sha256sum "$HERE/.build/mdc-ngi.patched" | awk '{print $1}')
  echo " 运行: ${RUN_SUM:-取不到}"
  echo " 补丁: $EXP_SUM"
  [ "$RUN_SUM" = "$EXP_SUM" ] && echo "[OK] 一致" || { echo "[NG] 不一致 → 跑 scripts/guard.sh"; FAIL=1; }
else
  echo " 运行: ${RUN_SUM:-取不到}（本地无 .build 副本，跳过比对）"
fi

echo
echo "=== 3. 三处补丁字节（仅对当前版本有效） ==="
for spec in "0x2c0b920 3 sete" "0x2c0b97f 4 cmove" "0x2c0c127 3 setno"; do
  set -- $spec
  R=$(docker exec "$NAME" sh -c "od -An -tx1 -j $(( $1 )) -N $2 '$BIN' 2>/dev/null" 2>/dev/null | tr -s ' ')
  echo " $3:$R"
done
echo " 期望: b0 00 90 / 90 90 90 90 / b0 01 90"

echo
echo "=== 4. 授权状态 ==="
docker exec -i "$NAME" python3 - <<'PY' 2>/dev/null
import json, urllib.request
try:
    s = json.loads(urllib.request.urlopen("http://127.0.0.1:19217/api/license/status", timeout=10).read())
    print(" state =", s.get("state"), "| code =", s.get("code"))
except Exception as e:
    print(" 读取失败:", e)
PY

echo
echo "=== 5. PRO 接口 ==="
docker exec -i "$NAME" python3 - <<'PY' 2>/dev/null
import urllib.request
for p in ("/api/media-library", "/api/media-library/settings"):
    try:
        r = urllib.request.urlopen("http://127.0.0.1:19217" + p, timeout=10)
        print(" %-30s %s" % (p, r.status))
    except Exception as e:
        print(" %-30s %s" % (p, getattr(e, "code", e)))
PY

echo
[ "$FAIL" = "0" ] && echo "结论: 健康 ✅" || echo "结论: 有问题 ❌"
exit "$FAIL"
