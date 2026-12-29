#!/bin/bash
# 纯逻辑层随机 fuzz / 属性测试（固定 seed 可复现）。
# 与 scripts/test.sh 的区别：test.sh 跑确定性断言；这里用伪随机输入跑不变量，专门找
# 边界崩溃、不变量破坏和静默错值。默认 seed 固定，所以「一跑就能复现」。
#
#   bash scripts/fuzz.sh                                   # 默认 seed 跑全部案例（几秒）
#   bash scripts/fuzz.sh --seed 12345                      # 换种子
#   bash scripts/fuzz.sh --case geometry.pixelRect         # 只跑一个案例
#   bash scripts/fuzz.sh --list                            # 列出全部案例
#   bash scripts/fuzz.sh --seed <N> --case <名> --fail-fast # 复现单点（第一次失败就停）
#
# 每个案例单独起一个进程跑：某个案例被 trap（越界 / 溢出 / 强制解包）时只丢那一个案例，
# 其余案例照常跑完，最后统一汇报 seed 与案例名。
set -uo pipefail

cd "$(dirname "$0")/.."

BUILD_DIR="build/.build-fuzz"
FUZZ_BIN="$BUILD_DIR/fuzz"
DEFAULT_SEED="4028768292"      # 0xF0222024
DEFAULT_ITERATIONS="200"

SEED="${TSHOT_FUZZ_SEED:-$DEFAULT_SEED}"
ITERATIONS="${TSHOT_FUZZ_ITERATIONS:-$DEFAULT_ITERATIONS}"
CASE=""
EXCLUDE=""
FAIL_FAST=0
TRACE=0
LIST_ONLY=0

usage() {
  sed -n '2,18p' "$0" | sed 's/^# \{0,1\}//'
  exit 0
}

while [ $# -gt 0 ]; do
  case "$1" in
    --seed)        SEED="${2:-}"; shift 2 ;;
    --iterations)  ITERATIONS="${2:-}"; shift 2 ;;
    --case)        CASE="${2:-}"; shift 2 ;;
    --exclude)     EXCLUDE="${2:-}"; shift 2 ;;
    --fail-fast)   FAIL_FAST=1; shift ;;
    --trace)       TRACE=1; shift ;;
    --list)        LIST_ONLY=1; shift ;;
    -h|--help)     usage ;;
    *) echo "未知参数：$1（--help 看用法）" >&2; exit 2 ;;
  esac
done

case "$SEED" in
  ''|*[!0-9]*) echo "错误：--seed 必须是非负整数，收到「${SEED}」" >&2; exit 2 ;;
esac
case "$ITERATIONS" in
  ''|*[!0-9]*) echo "错误：--iterations 必须是正整数，收到「${ITERATIONS}」" >&2; exit 2 ;;
esac

# 编译列表直接从 scripts/test.sh 里取「被测源码」（tShot/** + Tests/Support/TestBed.swift），
# 这样脚本只有一个事实源：test.sh 加了新文件，fuzz 自动跟上。
SOURCES=()
while IFS= read -r line; do
  [ -n "$line" ] && SOURCES+=("$line")
done < <(sed -n '/^swiftc -O/,/^  -o /p' scripts/test.sh \
           | sed -n -e 's/^  \(tShot\/.*\.swift\) \\$/\1/p' \
                    -e 's/^  \(Tests\/Support\/TestBed\.swift\) \\$/\1/p')

if [ "${#SOURCES[@]}" -lt 100 ]; then
  echo "错误：从 scripts/test.sh 解析到的被测源码只有 ${#SOURCES[@]} 个（预期 130+）——" >&2
  echo "      scripts/test.sh 的编译列表格式可能变了，请同步 scripts/fuzz.sh 的解析规则。" >&2
  exit 2
fi

mkdir -p "$BUILD_DIR"

needs_build=0
if [ ! -x "$FUZZ_BIN" ]; then
  needs_build=1
elif [ -n "$(find tShot Tests -name '*.swift' -newer "$FUZZ_BIN" -print -quit 2>/dev/null)" ]; then
  needs_build=1
elif [ scripts/fuzz.sh -nt "$FUZZ_BIN" ]; then
  needs_build=1
fi

if [ "$needs_build" = "1" ]; then
  echo "==> 编译 fuzz（swiftc -Onone，含 ${#SOURCES[@]} 个被测源码 + Tests/Fuzz/*.swift）"
  # -Onone：编译快（约 40 秒，比 test.sh 的 -O 快很多），且保留全部整数溢出 / 越界 trap —— 正是 fuzz 要抓的。
  if ! swiftc -Onone -target "$(uname -m)-apple-macos14.0" "${SOURCES[@]}" Tests/Fuzz/*.swift -o "$FUZZ_BIN"; then
    echo "❌ fuzz 编译失败" >&2
    exit 2
  fi
  touch "$FUZZ_BIN"
fi

if [ "$LIST_ONLY" = "1" ]; then
  "$FUZZ_BIN" --list
  exit $?
fi

FLAGS=(--seed "$SEED" --iterations "$ITERATIONS")
[ "$FAIL_FAST" = "1" ] && FLAGS+=(--fail-fast)
[ "$TRACE" = "1" ] && FLAGS+=(--trace)

is_excluded() {
  [ -n "$EXCLUDE" ] || return 1
  case ",$EXCLUDE," in
    *",$1,"*) return 0 ;;
    *) return 1 ;;
  esac
}

echo "🔬 tShot fuzz：seed=${SEED}，每案例 $ITERATIONS 次迭代"
echo

START_SECONDS=$SECONDS
passed=0
failed=0
crashed=0
skipped=0
failed_names=()
crashed_names=()
crash_codes=()

while IFS=$'\t' read -r name summary; do
  [ -n "$name" ] || continue
  if [ -n "$CASE" ] && [ "$name" != "$CASE" ]; then
    continue
  fi
  if is_excluded "$name"; then
    skipped=$((skipped + 1))
    continue
  fi

  "$FUZZ_BIN" "${FLAGS[@]}" --case "$name"
  code=$?
  case "$code" in
    0) passed=$((passed + 1)) ;;
    1) failed=$((failed + 1)); failed_names+=("$name") ;;
    *) crashed=$((crashed + 1)); crashed_names+=("$name"); crash_codes+=("$code")
       echo "💥 案例崩溃：${name}（退出码 $code = 信号 $((code - 128))）"
       echo "   复现：bash scripts/fuzz.sh --seed $SEED --case $name --fail-fast"
       echo "   定位：bash scripts/fuzz.sh --seed $SEED --case $name --trace   # 最后一行「第 N 次迭代」就是崩的那次"
       ;;
  esac
  echo
done < <("$FUZZ_BIN" --list)

if [ -n "$CASE" ] && [ "$passed" = "0" ] && [ "$failed" = "0" ] && [ "$crashed" = "0" ]; then
  echo "错误：没有名为「${CASE}」的案例（bash scripts/fuzz.sh --list 看全部）" >&2
  exit 2
fi

ELAPSED=$((SECONDS - START_SECONDS))
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo "🎲 fuzz 结束：$((passed + failed + crashed)) 个案例（seed=${SEED}，每案例 $ITERATIONS 次迭代，耗时 ${ELAPSED}s）"
echo "   ✅ 通过 $passed    ❌ 断言失败 $failed    💥 崩溃 $crashed    ⏭️  跳过 $skipped"

if [ "$failed" -gt 0 ] || [ "$crashed" -gt 0 ]; then
  echo
  echo "需要处理的案例（都可以按 seed 精确复现）："
  for name in "${failed_names[@]+"${failed_names[@]}"}"; do
    echo "  ❌ $name"
    echo "     bash scripts/fuzz.sh --seed $SEED --case $name --fail-fast"
  done
  index=0
  for name in "${crashed_names[@]+"${crashed_names[@]}"}"; do
    echo "  💥 ${name}（退出码 ${crash_codes[$index]} = 信号 $((crash_codes[$index] - 128))）"
    echo "     bash scripts/fuzz.sh --seed $SEED --case $name --trace"
    index=$((index + 1))
  done
  echo
  echo "（已知问题清单见 docs/TESTING.md；暂时只想看其余案例可以加 --exclude <名,名>）"
  exit 1
fi

echo "✅ 全部通过"
exit 0
