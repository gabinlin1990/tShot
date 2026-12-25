#!/bin/bash
# 自动滚动闭环标定：一键跑一次「长页面 + 自动滚动 + 遥测采集 + 出报告」。
#
# 用法（在 tShot 仓库根目录）:
#   bash scripts/autoscroll-trace/run_session.sh \
#       --app /tmp/tshot-trace/build/dd/Build/Products/Release/tShot.app \
#       [--seconds 18] [--out /tmp/autoscroll-lab] [--port 8765]
#
# 会占用屏幕约 30–40 秒：把 Safari 摆到主屏、光标被 tShot 临时移到选区中心（结束后自动挪回）。
# 只在屏幕空闲时跑。
set -euo pipefail
cd "$(dirname "$0")/../.."

APP=""
SECONDS_RUN=18
OUT="/tmp/autoscroll-lab"
PORT=8765
while [ $# -gt 0 ]; do
  case "$1" in
    --app) APP="$2"; shift 2 ;;
    --seconds) SECONDS_RUN="$2"; shift 2 ;;
    --out) OUT="$2"; shift 2 ;;
    --port) PORT="$2"; shift 2 ;;
    *) echo "未知参数：$1" >&2; exit 2 ;;
  esac
done
[ -n "$APP" ] || { echo "缺少 --app <tShot.app 路径>" >&2; exit 2; }
[ -x "$APP/Contents/MacOS/tShot" ] || { echo "找不到可执行文件：$APP" >&2; exit 2; }

mkdir -p "$OUT"
SCRIPT_DIR="scripts/autoscroll-trace"

# 1) 标定台服务
[ -f "$OUT/server.pid" ] && kill "$(cat "$OUT/server.pid")" 2>/dev/null || true
python3 "$SCRIPT_DIR/server.py" --port "$PORT" --out "$OUT" > "$OUT/server.log" 2>&1 &
echo $! > "$OUT/server.pid"
sleep 0.6
curl -sf "http://127.0.0.1:$PORT/ping" >/dev/null || { echo "标定台没起来" >&2; exit 1; }

# 2) Safari 打开长页面，摆到主屏铺满（主屏 1920×1080 点；其它分辨率自己改这两个坐标）
open -a Safari "http://127.0.0.1:$PORT/?rows=1500"
sleep 2.5
osascript -e 'tell application "Safari" to activate' \
          -e 'tell application "Safari" to set bounds of front window to {0, 25, 1920, 1080}' >/dev/null
sleep 1.5

# 3) 带遥测启动 tShot：直接进长截图（选区在主屏横幅下方的内容区），1.5 秒后自动开滚，跑够秒数自己停
TRACE="$HOME/Library/Containers/io.github.gabinlin1990.tshot/Data/tmp/autoscroll-trace.jsonl"
rm -f "$TRACE"
env \
  TSHOT_AUTO_SCROLL=1 \
  TSHOT_AUTOSCROLL_TRACE=1 \
  TSHOT_AUTO_SCROLL_AUTOSTART=1.5 \
  TSHOT_AUTO_SCROLL_SECONDS="$SECONDS_RUN" \
  TSHOT_LONGCAPTURE_DEBUG_RECT="4,250,1200,790" \
  "$APP/Contents/MacOS/tShot" > "$OUT/tshot-run.log" 2>&1 &
TSPID=$!
echo "tShot 已启动（pid $TSPID），等 $((SECONDS_RUN + 6)) 秒跑完…"
sleep $((SECONDS_RUN + 6))
kill "$TSPID" 2>/dev/null || true

# 4) 汇总分析
python3 "$SCRIPT_DIR/analyze.py" --trace "$TRACE" --scroll "$OUT/scroll.jsonl" --table --out "$OUT/report.md"
