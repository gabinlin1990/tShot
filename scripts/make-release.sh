#!/bin/bash
# 打 Release 包 + 生成 appcast.json（自建更新器用）。
# 用法: bash scripts/make-release.sh ["更新说明"]
# 产物: build/release/tShot-<版本>.zip、build/release/appcast.json
# 签名: 默认用 Apple Development 证书（个人团队，Team 47P7D42GZW）签名 —— TCC 授权按「identifier + 证书」
#       记录，换版本重建后仍然有效（不再每次更新都要重新授权屏幕录制）。
#       可用 TSHOT_SIGN_IDENTITY / TSHOT_DEVELOPMENT_TEAM 覆盖；设 TSHOT_ADHOC=1 退回 ad-hoc 签名。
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

SIGN_IDENTITY="${TSHOT_SIGN_IDENTITY:-Apple Development}"
SIGN_TEAM="${TSHOT_DEVELOPMENT_TEAM:-47P7D42GZW}"
if [ "${TSHOT_ADHOC:-0}" = "1" ]; then
  SIGN_IDENTITY="-"; SIGN_TEAM=""; STYLE=Manual; EXTRA_SIGN="CODE_SIGNING_ALLOWED=YES"
  echo "==> 编译 Release（通用二进制 arm64 + x86_64，ad-hoc 签名）"
else
  STYLE=Automatic; EXTRA_SIGN=""
  echo "==> 编译 Release（通用二进制 arm64 + x86_64，Apple Development 签名，Team ${SIGN_TEAM}）"
fi
mkdir -p build
rm -rf build/dd build/release
DEVELOPER_DIR="$XCODE_DEV" xcodebuild \
  -project tShot.xcodeproj -scheme tShot -configuration Release \
  -destination 'generic/platform=macOS' \
  -derivedDataPath build/dd \
  CODE_SIGN_IDENTITY="$SIGN_IDENTITY" CODE_SIGN_STYLE="$STYLE" DEVELOPMENT_TEAM="$SIGN_TEAM" $EXTRA_SIGN \
  ARCHS="arm64 x86_64" ONLY_ACTIVE_ARCH=NO \
  -allowProvisioningUpdates \
  build > build/build-release.log 2>&1 || { tail -30 build/build-release.log; exit 1; }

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
import json, re, sys
version, zip_url, sha, notes = sys.argv[1:5]
# history：从 CHANGELOG.md 摘出每个已发布版本的说明（新→旧），跨版本更新时客户端会把
# 「当前版本之后到目标版本」的所有版本说明都列出来（UpdateFeed.notesSince）
history = []
try:
    with open("CHANGELOG.md", encoding="utf-8") as fh:
        changelog = fh.read()
    for match in re.finditer(r"^## \[([^\]]+)\][^\n]*\n(.*?)(?=^## \[|\Z)", changelog, re.S | re.M):
        entry_version = match.group(1).strip()
        if not re.match(r"^\d+\.\d+\.\d+$", entry_version):
            continue  # 跳过 [Unreleased] 等
        body = match.group(2).strip()
        if body:
            history.append({"version": entry_version, "notes": body})
except OSError:
    pass
print(json.dumps({
    "version": version,
    "minOS": "14.0",
    "zipURL": zip_url,
    "sha256": sha,
    "notes": notes,
    "history": history,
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
