#!/bin/bash
# 打 Release 包 + 生成 appcast.json（自建更新器用）。
# 用法: bash scripts/make-release.sh ["更新说明"]
# 产物: build/release/tShot-<版本>.zip、build/release/appcast.json
# 说明: 没配开发者证书时用 ad-hoc 签名（CODE_SIGN_IDENTITY="-"），沙盒 entitlements 会一并签名；
#       直接发 zip 给用户是 Gatekeeper 未认证包，用户需右键打开 / 系统设置里放行。
set -euo pipefail
cd "$(dirname "$0")/.."

REPO="${TSHOT_REPO:-gabinlin1990/tShot}"
NOTES="${1:-}"

VER=$(grep -m1 '"MARKETING_VERSION"' tShot.xcodeproj/project.xcproj | sed -E 's/.*: *"([^"]+)".*/\1/')
if [ -z "$VER" ]; then
  echo "无法读取 MARKETING_VERSION" >&2
  exit 1
fi
echo "==> 版本: $VER"

XCODE_DEV="/Applications/Xcode.app/Contents/Developer"
if [ ! -x "$XCODE_DEV/usr/bin/xcodebuild" ]; then
  echo "需要完整 Xcode（找不到 $XCODE_DEV/usr/bin/xcodebuild）" >&2
  exit 1
fi

echo "==> 编译 Release（通用二进制 arm64 + x86_64，ad-hoc 签名）"
rm -rf build/dd build/release
DEVELOPER_DIR="$XCODE_DEV" xcodebuild \
  -project tShot.xcodeproj -scheme tShot -configuration Release \
  -destination 'generic/platform=macOS' \
  -derivedDataPath build/dd \
  CODE_SIGN_IDENTITY="-" CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM="" CODE_SIGNING_ALLOWED=YES \
  ARCHS="arm64 x86_64" ONLY_ACTIVE_ARCH=NO \
  build > build-release.log 2>&1 || { tail -30 build-release.log; exit 1; }

APP="build/dd/Build/Products/Release/tShot.app"
[ -d "$APP" ] || { echo "找不到构建产物 $APP" >&2; exit 1; }

echo "==> 打包 zip"
mkdir -p build/release
ZIP_NAME="tShot-${VER}.zip"
ditto -c -k --keepParent "$APP" "build/release/${ZIP_NAME}"
SHA=$(shasum -a 256 "build/release/${ZIP_NAME}" | awk '{print $1}')
ZIP_URL="https://github.com/${REPO}/releases/download/v${VER}/${ZIP_NAME}"

echo "==> 生成 appcast.json"
python3 - "$VER" "$ZIP_URL" "$SHA" "$NOTES" > build/release/appcast.json <<'PY'
import json, sys
version, zip_url, sha, notes = sys.argv[1:5]
print(json.dumps({
    "version": version,
    "minOS": "14.0",
    "zipURL": zip_url,
    "sha256": sha,
    "notes": notes,
}, ensure_ascii=False, indent=2))
PY

echo
echo "完成："
echo "  build/release/${ZIP_NAME}"
echo "  build/release/appcast.json"
echo "  sha256 = ${SHA}"
echo
echo "下一步（上传到 GitHub Releases）："
echo "  git tag v${VER} && git push origin v${VER}"
echo "  gh release create v${VER} build/release/${ZIP_NAME} build/release/appcast.json --title \"v${VER}\" --notes \"${NOTES}\""
echo "  （没有 gh CLI：网页 Releases → Draft a new release → 选 v${VER} → 上传上面两个文件 → Publish）"
