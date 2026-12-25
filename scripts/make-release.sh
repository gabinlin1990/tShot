#!/bin/bash
# 打 Release 包 + 生成 appcast.json（自建更新器用）。
# 用法: bash scripts/make-release.sh --notes-file <当前版本更新说明.md>
#       或 bash scripts/make-release.sh ["更新说明"]（兼容旧用法）
# 产物: build/release/tShot-<版本>.zip、build/release/appcast.json
# 更新说明 / appcast history 的唯一出处：docs/RELEASE_NOTES.md（面向用户，功能 / 修复 / 优化）
# 签名: 默认用 Apple Development 证书（个人团队，Team 47P7D42GZW）签名 —— TCC 授权按「identifier + 证书」
#       记录，换版本重建后仍然有效（不再每次更新都要重新授权屏幕录制）。
#       可用 TSHOT_SIGN_IDENTITY / TSHOT_DEVELOPMENT_TEAM 覆盖；设 TSHOT_ADHOC=1 退回 ad-hoc 签名。
set -euo pipefail
cd "$(dirname "$0")/.."

REPO="${TSHOT_REPO:-gabinlin1990/tShot}"
if [ "${1:-}" = "--notes-file" ]; then
  [ -n "${2:-}" ] && [ -f "$2" ] || { echo "找不到更新说明文件：${2:-}" >&2; exit 1; }
  NOTES="$(cat "$2")"
else
  NOTES="${1:-}"
fi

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
# history：从 docs/RELEASE_NOTES.md 摘出每个已发布版本的**用户可见**说明（新→旧），
# 跨版本更新时客户端会把「当前版本之后到目标版本」的所有版本说明都列出来（UpdateFeed.notesSince）。
# 技术细节只写 CHANGELOG.md，不进 appcast（避免把内部实现暴露给用户）。
history = []
try:
    with open("docs/RELEASE_NOTES.md", encoding="utf-8") as fh:
        release_notes = fh.read()
    for match in re.finditer(r"^## \[(\d+\.\d+\.\d+)\][^\n]*\n(.*?)(?=^## \[|\Z)", release_notes, re.S | re.M):
        entry_version = match.group(1).strip()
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
echo "下一步："
echo "  - 完整一键发版（自动升版本 / 提交 / tag / 推送 / GitHub Release）：bash scripts/release.sh"
echo "  - 或手动上传（注意：手动流程需自己保证版本号与 CHANGELOG / RELEASE_NOTES 已归档）："
echo "      git tag v${VER} && git push origin v${VER}"
echo "      gh release create v${VER} build/release/${ZIP_NAME} build/release/appcast.json --title \"v${VER}\" --notes \"${NOTES}\""
echo "      （没有 gh CLI：网页 Releases → Draft a new release → 选 v${VER} → 上传上面两个文件 → Publish）"
