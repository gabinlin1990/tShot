#!/bin/bash
# 打 Release 包 + 生成 appcast.json（自建更新器用）。
# 用法: bash scripts/make-release.sh --notes-file <当前版本更新说明.md>
#       或 bash scripts/make-release.sh ["更新说明"]（兼容旧用法）
# 产物: build/release/tShot-<版本>.zip、build/release/appcast.json
# 更新说明 / appcast history 的唯一出处：docs/RELEASE_NOTES.md（面向用户，功能 / 修复 / 优化）
# 签名: 默认用 Apple Development 证书（个人团队，Team 47P7D42GZW）签名 —— TCC 授权按「identifier + 证书」
#       记录，换版本重建后仍然有效（不再每次更新都要重新授权屏幕录制）。
#       正式发布包关闭基础 entitlements 注入（CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO），去掉开发签名自动加的
#       get-task-allow；Hardened Runtime 由工程 Release 配置 ENABLE_HARDENED_RUNTIME=YES 打开（无 JIT/第三方
#       dylib/脚本注入，无需额外 runtime exception）。打包前会断言产物无 get-task-allow 且带 runtime flag，
#       不满足直接非 0 退出，防止回归。
#       可用 TSHOT_SIGN_IDENTITY / TSHOT_DEVELOPMENT_TEAM 覆盖；设 TSHOT_ADHOC=1 退回 ad-hoc 签名。
set -euo pipefail
cd "$(dirname "$0")/.."

PROJECT_NAME="${PROJECT_NAME:-tShot}"
REPO="${TSHOT_REPO:-gabinlin1990/tShot}"
# Gitee 镜像仓库（release.sh 会 export GITEE_REPO；单独跑本脚本时从 release.conf 读）
if [ -z "${GITEE_REPO:-}" ] && [ -f scripts/release.conf ]; then
  # 读配置失败不能静默：否则 appcast 少了 zipMirrors / 下载镜像地址，用户看不出哪里不对
  if ! GITEE_REPO="$(. scripts/release.conf >/dev/null 2>&1; printf '%s' "${GITEE_REPO:-}")"; then
    echo "错误：读取 scripts/release.conf 的 GITEE_REPO 失败（appcast 会缺 Gitee 镜像地址）" >&2
    exit 1
  fi
fi
if [ "${1:-}" = "--notes-file" ]; then
  [ -n "${2:-}" ] && [ -f "$2" ] || { echo "找不到更新说明文件：${2:-}" >&2; exit 1; }
  NOTES="$(cat "$2")"
else
  NOTES="${1:-}"
fi

# grep 找不到时 pipefail 会让整条管道失败 → 兜成空串，由下面的非空校验报错（否则静默退出无提示）
VER=$(grep -m1 '"MARKETING_VERSION"' tShot.xcodeproj/project.xcproj | sed -E 's/.*: *"([^"]+)".*/\1/' || true)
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
  CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO \
  ARCHS="arm64 x86_64" ONLY_ACTIVE_ARCH=NO \
  -allowProvisioningUpdates \
  build > build/build-release.log 2>&1 || { tail -30 build/build-release.log; exit 1; }

APP="build/dd/Build/Products/Release/tShot.app"
[ -d "$APP" ] || { echo "找不到构建产物 $APP" >&2; exit 1; }

# 发版断言：正式包不能带 get-task-allow（开发调试用，不允许附加调试器/任务端口），且必须启用 Hardened Runtime。
# 失败时非 0 退出 → release.sh 会回滚版本号与文档；断言放在打 zip 之前，避免产出不合格产物。
echo "==> 校验发布签名（无 get-task-allow + Hardened Runtime）"
SIGN_ENTITLEMENTS="$(codesign -d --entitlements - "$APP" 2>/dev/null)" || {
  echo "发布校验失败：无法读取产物 entitlements（${APP}）" >&2
  exit 1
}
if grep -q "com.apple.security.get-task-allow" <<<"$SIGN_ENTITLEMENTS"; then
  echo "发布校验失败：产物 entitlements 仍含 com.apple.security.get-task-allow（检查 CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO 与签名配置）" >&2
  exit 1
fi
SIGN_FLAGS="$(codesign -dvvv "$APP" 2>&1 || true)"
if ! grep -Eq 'flags=0x[0-9a-fA-F]+\([^)]*runtime' <<<"$SIGN_FLAGS"; then
  echo "发布校验失败：产物未启用 Hardened Runtime（codesign flags 缺少 runtime；检查工程 Release 的 ENABLE_HARDENED_RUNTIME=YES）" >&2
  printf '%s\n' "$SIGN_FLAGS" >&2
  exit 1
fi
echo "==> 签名校验通过（无 get-task-allow，Hardened Runtime 已启用）"

echo "==> 打包 zip"
mkdir -p build/release
ZIP_NAME="tShot-${VER}.zip"
ditto -c -k --keepParent "$APP" "build/release/${ZIP_NAME}"
SHA=$(shasum -a 256 "build/release/${ZIP_NAME}" | awk '{print $1}')
ZIP_URL="https://github.com/${REPO}/releases/download/v${VER}/${ZIP_NAME}"
GITEE_ZIP_URL=""
if [ -n "${GITEE_REPO:-}" ]; then
  GITEE_ZIP_URL="https://gitee.com/${GITEE_REPO}/releases/download/v${VER}/${ZIP_NAME}"
fi

echo "==> 生成 appcast.json"
APPCAST_PAYLOAD="$(mktemp "${TMPDIR:-/tmp}/${PROJECT_NAME}-appcast-payload.XXXXXX")"
APPCAST_TMP="$(mktemp "${TMPDIR:-/tmp}/${PROJECT_NAME}-appcast.XXXXXX")"
trap 'rm -f "$APPCAST_PAYLOAD" "$APPCAST_TMP"' EXIT
# 先写临时文件，签名成功后再原子落位到 build/release/appcast.json（失败不留半成品）
python3 - "$VER" "$ZIP_URL" "$GITEE_ZIP_URL" "$SHA" "$NOTES" "$APPCAST_PAYLOAD" > "$APPCAST_TMP" <<'PY'
import json, re, sys
version, zip_url, gitee_zip_url, sha, notes, payload_path = sys.argv[1:7]
notes = notes.strip()
zip_mirrors = [gitee_zip_url] if gitee_zip_url else []
# history：从 docs/RELEASE_NOTES.md 摘出每个已发布版本的**用户可见**说明（新→旧），
# 跨版本更新时客户端会把「当前版本之后到目标版本」的所有版本说明都列出来（AppUpdater 包 AppcastFeed.notesSince）。
# 技术细节只写 CHANGELOG.md，不进 appcast（避免把内部实现暴露给用户）。
history = []
# 这份文件是 history 的唯一出处：读不到时 appcast 会整段缺跨版本说明（老版本用户看不到中间版本的更新内容），
# 不能静默吞掉 → 直接失败，不产出 appcast.json（release.sh 会据此回滚版本号与文档）
notes_source = "docs/RELEASE_NOTES.md"
try:
    with open(notes_source, encoding="utf-8") as fh:
        release_notes = fh.read()
except OSError as exc:
    sys.exit(f"错误：无法读取 {notes_source}（appcast history 的唯一出处）：{exc}")
for match in re.finditer(r"^## \[(\d+\.\d+\.\d+)\][^\n]*\n(.*?)(?=^## \[|\Z)", release_notes, re.S | re.M):
    entry_version = match.group(1).strip()
    body = match.group(2).strip()
    if body:
        history.append({"version": entry_version, "notes": body})
if not history:
    sys.exit(f"错误：{notes_source} 里没有任何 ## [x.y.z] 版本的说明（appcast history 会为空）")
doc = {
    "version": version,
    "minOS": "14.0",
    "zipURL": zip_url,
    "sha256": sha,
    "notes": notes,
}
if zip_mirrors:
    doc["zipMirrors"] = zip_mirrors
doc["history"] = history

# 签名原文（与 AppUpdater 包 AppcastFeed.signingPayload 逐字节一致）：
# 版本头 + 每字段「UTF-8 字节数:值\n」；顺序：version / minOS / zipURL / sha256 / notes /
# zipMirrors 数量与各地址 / history 数量与各条 version+notes
def field(value):
    data = str(value).encode("utf-8")
    return f"{len(data)}:".encode("utf-8") + data + b"\n"

parts = [b"tShot-appcast-v1\n"]
parts.append(field(version))
parts.append(field("14.0"))
parts.append(field(zip_url))
parts.append(field(sha))
parts.append(field(notes))
parts.append(field(len(zip_mirrors)))
for mirror in zip_mirrors:
    parts.append(field(mirror))
parts.append(field(len(history)))
for entry in history:
    parts.append(field(entry["version"]))
    parts.append(field(entry["notes"]))
with open(payload_path, "wb") as fh:
    fh.write(b"".join(parts))

print(json.dumps(doc, ensure_ascii=False, indent=2))
PY

echo "==> 签名 appcast.json（Ed25519，公钥固定在 App 内）"
SIGN_KEY="${TSHOT_APPCAST_SIGNING_KEY:-$HOME/.config/tshot/appcast-signing-key}"
if [ ! -f "$SIGN_KEY" ]; then
  echo "找不到 appcast 签名私钥：$SIGN_KEY" >&2
  echo "生成一次：swift scripts/appcast-sign.swift generate-key \"$SIGN_KEY\"，把输出的公钥填进 tShot/Domain/UpdateConfig.swift 的 publicKeyBase64；私钥务必备份、不要提交进仓库。" >&2
  exit 1
fi
command -v swift >/dev/null || { echo "缺少 swift（签名 appcast 需要，Xcode 自带）" >&2; exit 1; }
if ! SIGNATURE="$(swift scripts/appcast-sign.swift sign "$SIGN_KEY" "$APPCAST_PAYLOAD")"; then
  echo "发布校验失败：appcast 签名失败（scripts/appcast-sign.swift sign 非 0 退出），未产出 build/release/appcast.json" >&2
  exit 1
fi
[ -n "$SIGNATURE" ] || { echo "发布校验失败：appcast 签名为空，未产出 build/release/appcast.json" >&2; exit 1; }
if ! python3 - "$APPCAST_TMP" "$SIGNATURE" <<'PY'
import json, sys
path, signature = sys.argv[1:3]
with open(path, encoding="utf-8") as fh:
    doc = json.load(fh)
doc["signature"] = signature.strip()
with open(path, "w", encoding="utf-8") as fh:
    json.dump(doc, fh, ensure_ascii=False, indent=2)
    fh.write("\n")
PY
then
  echo "发布校验失败：写入 appcast 签名失败，未产出 build/release/appcast.json" >&2
  exit 1
fi
mv -f "$APPCAST_TMP" build/release/appcast.json

echo
echo "完成："
echo "  build/release/${ZIP_NAME}"
echo "  build/release/appcast.json"
echo "  sha256 = ${SHA}"
[ -n "$GITEE_ZIP_URL" ] && echo "  镜像 = ${GITEE_ZIP_URL}"
echo
echo "下一步："
echo "  - 完整一键发版（自动升版本 / 提交 / tag / 推送 / GitHub Release）：bash scripts/release.sh"
echo "  - 或手动上传（注意：手动流程需自己保证版本号与 CHANGELOG / RELEASE_NOTES 已归档）："
echo "      git tag v${VER} && git push origin v${VER}"
echo "      gh release create v${VER} build/release/${ZIP_NAME} build/release/appcast.json --title \"v${VER}\" --notes \"${NOTES}\""
echo "      （没有 gh CLI：网页 Releases → Draft a new release → 选 v${VER} → 上传上面两个文件 → Publish）"
