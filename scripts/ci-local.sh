#!/bin/bash
# 本地 CI：与线上 CI 同口径跑两层检查（零第三方依赖，不联网、不签名）。
#   1) scripts/test.sh  —— swiftc 类型检查全部源码 + 编译运行全部断言
#   2) xcodebuild test  —— 验证 Xcode 工程 / tShotTests target 配置（同步文件夹引用 / 文件表）
# 用法: bash scripts/ci-local.sh
# 可用 DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer 指定 Xcode。
set -euo pipefail

cd "$(dirname "$0")/.."

# 找可用的 Xcode：优先显式 DEVELOPER_DIR，其次当前 xcode-select，最后兜底 /Applications/Xcode.app
# （系统只装了 Command Line Tools 时 xcodebuild 不可用；工程需要完整 Xcode 27+）
if [ -n "${DEVELOPER_DIR:-}" ]; then
  XCODE_DEV="$DEVELOPER_DIR"
elif xcodebuild -version >/dev/null 2>&1; then
  XCODE_DEV="$(xcode-select -p)"
elif [ -x /Applications/Xcode.app/Contents/Developer/usr/bin/xcodebuild ]; then
  XCODE_DEV=/Applications/Xcode.app/Contents/Developer
else
  echo "找不到 Xcode：需要完整 Xcode（macOS）才能跑 xcodebuild test" >&2
  exit 1
fi
export DEVELOPER_DIR="$XCODE_DEV"

echo "==> [1/2] scripts/test.sh"
bash scripts/test.sh

echo "==> [2/2] xcodebuild test（DEVELOPER_DIR=${DEVELOPER_DIR}）"
mkdir -p build/.ci-deriveddata
xcodebuild \
  -project tShot.xcodeproj \
  -scheme tShot \
  -destination 'platform=macOS' \
  -derivedDataPath build/.ci-deriveddata \
  CODE_SIGNING_ALLOWED=NO \
  test

echo "==> 本地 CI 全部通过"
