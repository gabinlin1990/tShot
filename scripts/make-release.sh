#!/bin/bash
# 打 Release 包（direct / store 双变体，共用同一个 bundle id）。
# 用法: bash scripts/make-release.sh [--variant direct|store] --notes-file <当前版本更新说明.md>
#       或 bash scripts/make-release.sh [--variant direct|store] ["更新说明"]（兼容旧用法）
#       省略 --variant 时读环境变量 VARIANT，仍为空则默认 direct（现有发版流程不变）。
# 变体:
#   direct（默认，非沙盒直发）: 签名用 Config/tShot.direct.entitlements（无 app-sandbox，ENABLE_APP_SANDBOX=NO），
#          保留 AppUpdater 自更新。产物 build/release/tShot-<版本>.zip + build/release/appcast.json
#          + build/release/install.sh（一行安装脚本，由模板 scripts/install.sh 经 render-install.sh 填入版本号与 zip sha256）
#          （GitHub / Gitee 发布渠道照旧；签名默认 Apple Development，以后可换 Developer ID）。
#   store（App Store，沙盒）: 签名用 tShot.entitlements（app-sandbox、无 network.client），编译注入
#          -D TSHOT_STORE（更新器入口在编译期整体裁剪：菜单 / 设置 / UIHelper / 自动检查都没有）。
#          只本地打包出 build/store-release/tShot-<版本>-store.zip，不生成 appcast、不发布 GitHub/Gitee。
#          release.sh --variant store 也只做本地打包（强制 skip-publish）。
# 更新说明 / appcast history 的唯一出处：docs/RELEASE_NOTES.md（面向用户，功能 / 修复 / 优化）
# 签名: 正式发布包关闭基础 entitlements 注入（CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO），去掉开发签名自动加的
#       get-task-allow；Hardened Runtime 由工程 Release 配置 ENABLE_HARDENED_RUNTIME=YES 打开（无 JIT/第三方
#       dylib/脚本注入，无需额外 runtime exception）。打包前会断言产物无 get-task-allow、带 runtime flag，
#       并断言变体对应的 entitlements（direct 无 app-sandbox；store 有 app-sandbox 且无 network.client），
#       不满足直接非 0 退出，防止回归。
#       可用 TSHOT_SIGN_IDENTITY / TSHOT_DEVELOPMENT_TEAM 覆盖；store 可用 TSHOT_STORE_SIGN_IDENTITY 单独覆盖
#       （默认 Apple Distribution）；设 TSHOT_ADHOC=1 退回 ad-hoc 签名。
set -euo pipefail
cd "$(dirname "$0")/.."

PROJECT_NAME="${PROJECT_NAME:-tShot}"
VARIANT="${VARIANT:-direct}"
NOTES=""
NOTES_SET=0
while [ $# -gt 0 ]; do
  case "$1" in
    --variant) [ -n "${2:-}" ] || { echo "--variant 需要一个值（direct|store）" >&2; exit 2; }; VARIANT="$2"; shift 2 ;;
    --variant=*) VARIANT="${1#*=}"; shift ;;
    --notes-file)
      [ -n "${2:-}" ] && [ -f "$2" ] || { echo "找不到更新说明文件：${2:-}" >&2; exit 1; }
      NOTES="$(cat "$2")"; NOTES_SET=1; shift 2 ;;
    -h|--help) sed -n '2,22p' "$0"; exit 0 ;;
    *)
      if [ "$NOTES_SET" = "0" ] && [ -z "$NOTES" ]; then
        NOTES="$1"; NOTES_SET=1; shift
      else
        echo "未知参数：$1（--help 查看用法）" >&2; exit 2
      fi ;;
  esac
done
case "$VARIANT" in
  direct|store) ;;
  *) echo "错误：未知变体 --variant $VARIANT（可选 direct | store）" >&2; exit 2 ;;
esac
echo "==> 变体: $VARIANT"

REPO="${TSHOT_REPO:-gabinlin1990/tShot}"
# Gitee 镜像仓库（release.sh 会 export GITEE_REPO；单独跑本脚本时从 release.conf 读；store 版不发布，不需要）
if [ "$VARIANT" = "direct" ] && [ -z "${GITEE_REPO:-}" ] && [ -f scripts/release.conf ]; then
  # 读配置失败不能静默：否则 appcast 少了 zipMirrors / 下载镜像地址，用户看不出哪里不对
  if ! GITEE_REPO="$(. scripts/release.conf >/dev/null 2>&1; printf '%s' "${GITEE_REPO:-}")"; then
    echo "错误：读取 scripts/release.conf 的 GITEE_REPO 失败（appcast 会缺 Gitee 镜像地址）" >&2
    exit 1
  fi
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

if [ "$VARIANT" = "store" ]; then
  DD_DIR="build/dd-store"
  OUT_DIR="build/store-release"
  ZIP_NAME="tShot-${VER}-store.zip"
  DEFAULT_SIGN_IDENTITY="Apple Distribution"
  if [ -n "${TSHOT_STORE_SIGN_IDENTITY:-}" ]; then DEFAULT_SIGN_IDENTITY="$TSHOT_STORE_SIGN_IDENTITY"; fi
else
  DD_DIR="build/dd"
  OUT_DIR="build/release"
  ZIP_NAME="tShot-${VER}.zip"
  DEFAULT_SIGN_IDENTITY="Apple Development"
fi
SIGN_IDENTITY="${TSHOT_SIGN_IDENTITY:-$DEFAULT_SIGN_IDENTITY}"
SIGN_TEAM="${TSHOT_DEVELOPMENT_TEAM:-47P7D42GZW}"
if [ "${TSHOT_ADHOC:-0}" = "1" ]; then
  SIGN_IDENTITY="-"; SIGN_TEAM=""; STYLE=Manual; EXTRA_SIGN="CODE_SIGNING_ALLOWED=YES"
  echo "==> 编译 Release（$VARIANT 变体，通用二进制 arm64 + x86_64，ad-hoc 签名）"
else
  STYLE=Automatic; EXTRA_SIGN=""
  echo "==> 编译 Release（$VARIANT 变体，通用二进制 arm64 + x86_64，${SIGN_IDENTITY} 签名，Team ${SIGN_TEAM}）"
fi
# 变体差异用命令行构建设置覆盖（工程默认 = 现有沙盒版，Debug / 测试不变）：
#   direct: 关沙盒 + Config/tShot.direct.entitlements（不注入 TSHOT_STORE → 更新器照常编译）
#   store: 沙盒 + tShot.entitlements（无 network.client）+ TSHOT_STORE（编译期裁剪更新器）
# 注意：命令行设置会一并作用到 SwiftPM 包目标（AppUpdaterCore 等）；CODE_SIGN_ENTITLEMENTS 必须传
# **绝对路径**（相对路径会被包目标按自己的目录解析而找不到文件）；变体 entitlements 只由主 target 实际使用。
ROOT_DIR="$(pwd)"
if [ "$VARIANT" = "store" ]; then
  ENTITLEMENTS_PATH="${ROOT_DIR}/tShot.entitlements"
  VARIANT_ARGS=(
    CODE_SIGN_ENTITLEMENTS="$ENTITLEMENTS_PATH"
    ENABLE_APP_SANDBOX="YES"
    ENABLE_USER_SELECTED_FILES="readwrite"
    REGISTER_APP_GROUPS="YES"
    SWIFT_ACTIVE_COMPILATION_CONDITIONS="TSHOT_STORE"
  )
else
  ENTITLEMENTS_PATH="${ROOT_DIR}/Config/tShot.direct.entitlements"
  VARIANT_ARGS=(
    CODE_SIGN_ENTITLEMENTS="$ENTITLEMENTS_PATH"
    ENABLE_APP_SANDBOX="NO"
    ENABLE_USER_SELECTED_FILES=""
    REGISTER_APP_GROUPS="NO"
  )
fi
mkdir -p build
rm -rf "$DD_DIR" "$OUT_DIR"
DEVELOPER_DIR="$XCODE_DEV" xcodebuild \
  -project tShot.xcodeproj -scheme tShot -configuration Release \
  -destination 'generic/platform=macOS' \
  -derivedDataPath "$DD_DIR" \
  CODE_SIGN_IDENTITY="$SIGN_IDENTITY" CODE_SIGN_STYLE="$STYLE" DEVELOPMENT_TEAM="$SIGN_TEAM" $EXTRA_SIGN \
  CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO \
  "${VARIANT_ARGS[@]}" \
  ARCHS="arm64 x86_64" ONLY_ACTIVE_ARCH=NO \
  -allowProvisioningUpdates \
  build > "build/build-release-${VARIANT}.log" 2>&1 || { tail -30 "build/build-release-${VARIANT}.log"; exit 1; }

APP="${DD_DIR}/Build/Products/Release/tShot.app"
[ -d "$APP" ] || { echo "找不到构建产物 $APP" >&2; exit 1; }

# 发版断言：正式包不能带 get-task-allow（开发调试用，不允许附加调试器/任务端口），且必须启用 Hardened Runtime。
# 另按变体校验 entitlements：direct 不得带 app-sandbox；store 必须有 app-sandbox 且不得带 network.client。
# 失败时非 0 退出 → release.sh 会回滚版本号与文档；断言放在打 zip 之前，避免产出不合格产物。
echo "==> 校验发布签名（无 get-task-allow + Hardened Runtime + $VARIANT entitlements）"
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
if [ "$VARIANT" = "store" ]; then
  if ! grep -q "com.apple.security.app-sandbox" <<<"$SIGN_ENTITLEMENTS"; then
    echo "发布校验失败：store 产物 entitlements 缺少 com.apple.security.app-sandbox（检查 CODE_SIGN_ENTITLEMENTS=tShot.entitlements / ENABLE_APP_SANDBOX=YES）" >&2
    exit 1
  fi
  if grep -q "com.apple.security.network.client" <<<"$SIGN_ENTITLEMENTS"; then
    echo "发布校验失败：store 产物 entitlements 仍含 com.apple.security.network.client（store 版不带网络客户端权限）" >&2
    exit 1
  fi
  # 更新器入口必须已在编译期裁剪：app 自有代码里不能有 UpdateSupport/UpdateConfig/UpdateTexts 符号，
  # 二进制里不能出现 appcast / 更新源字符串（AppUpdater 包代码可能仍被链接但无活跃入口，靠下面断言兜底）。
  STORE_BINARY="$APP/Contents/MacOS/tShot"
  if [ -n "$(nm "$STORE_BINARY" 2>/dev/null | grep -E 'UpdateSupport|UpdateConfig|UpdateTexts' || true)" ]; then
    echo "发布校验失败：store 产物二进制仍含更新器符号（UpdateSupport / UpdateConfig / UpdateTexts；检查 TSHOT_STORE 编译条件与 #if !TSHOT_STORE）" >&2
    exit 1
  fi
  STORE_UPDATER_STRINGS="$(strings "$STORE_BINARY" | grep -E 'tShot-appcast-v1|gabinlin1990/tShot/releases|gitee.com/api/v5' || true)"
  if [ -n "$STORE_UPDATER_STRINGS" ]; then
    echo "发布校验失败：store 产物二进制仍含更新源字符串（appcast / releases URL）" >&2
    printf '%s\n' "$STORE_UPDATER_STRINGS" | head -5 >&2
    exit 1
  fi
  echo "==> 签名校验通过（store：有 app-sandbox、无 network.client、无 get-task-allow、Hardened Runtime；无更新器符号 / 更新源字符串）"
else
  if grep -q "com.apple.security.app-sandbox" <<<"$SIGN_ENTITLEMENTS"; then
    echo "发布校验失败：direct 产物 entitlements 不应含 com.apple.security.app-sandbox（检查 CODE_SIGN_ENTITLEMENTS=Config/tShot.direct.entitlements / ENABLE_APP_SANDBOX=NO）" >&2
    exit 1
  fi
  echo "==> 签名校验通过（direct：无 app-sandbox、无 get-task-allow、Hardened Runtime）"
fi

if [ "$VARIANT" = "store" ]; then
  echo "==> 打包 store zip（本地产出，不发布 GitHub/Gitee）"
  mkdir -p "$OUT_DIR"
  ditto -c -k --keepParent "$APP" "${OUT_DIR}/${ZIP_NAME}"
  SHA=$(shasum -a 256 "${OUT_DIR}/${ZIP_NAME}" | awk '{print $1}')
  echo
  # store 变体不走 curl 安装脚本（scripts/install.sh 只装 direct 版）：不应存在 install.sh 产物
  [ ! -e "${OUT_DIR}/install.sh" ] || { echo "发布校验失败：store 变体不应生成 install.sh（只装 direct 版）" >&2; exit 1; }
  echo "完成（store 变体）："
  echo "  ${OUT_DIR}/${ZIP_NAME}"
  echo "  sha256 = ${SHA}"
  echo
  echo "说明：store 版不生成 appcast / install.sh、不上传 GitHub/Gitee。App Store 上传请用 Xcode Organizer"
  echo "      （archive → Distribute App → App Store Connect）或 Transporter（见 docs/RELEASE.md）。"
  exit 0
fi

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

# 一行安装脚本（direct 版首次安装用：从 GitHub Releases 下载 zip 并校验 sha256，
# 脚本自身与 zip 都不带 com.apple.quarantine → 首次打开不会被 Gatekeeper 拦）。
# 由模板 scripts/install.sh 填入本次版本号与 zip 的 sha256 生成；render-install.sh 已自检占位符替换与 bash -n。
echo "==> 生成 install.sh（curl 安装脚本：内嵌 v${VER} 与 zip sha256）"
INSTALL_SH="build/release/install.sh"
if ! bash scripts/render-install.sh "$VER" "$SHA" "$INSTALL_SH"; then
  echo "发布校验失败：生成 install.sh 失败（scripts/render-install.sh 非 0 退出）" >&2
  exit 1
fi
# 生成后再核对一遍：可执行、内嵌版本号 / SHA-256 与本次 zip 逐字一致、语法通过
if [ ! -x "$INSTALL_SH" ] \
   || ! grep -qx "TSHOT_VERSION=\"${VER}\"" "$INSTALL_SH" \
   || ! grep -qx "TSHOT_SHA256=\"${SHA}\"" "$INSTALL_SH" \
   || ! bash -n "$INSTALL_SH"; then
  echo "发布校验失败：${INSTALL_SH} 不可执行，或内嵌版本号 / sha256 与 zip 不一致，或语法检查失败" >&2
  exit 1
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
echo "  build/release/install.sh（一行安装脚本：内嵌 v${VER} 与上面 zip 的 sha256）"
echo "  sha256 = ${SHA}"
[ -n "$GITEE_ZIP_URL" ] && echo "  镜像 = ${GITEE_ZIP_URL}"
echo
echo "下一步："
echo "  - 完整一键发版（自动升版本 / 提交 / tag / 推送 / GitHub Release）：bash scripts/release.sh"
echo "  - 或手动上传（注意：手动流程需自己保证版本号与 CHANGELOG / RELEASE_NOTES 已归档）："
echo "      git tag v${VER} && git push origin v${VER}"
echo "      gh release create v${VER} build/release/${ZIP_NAME} build/release/appcast.json build/release/install.sh --title \"v${VER}\" --notes \"${NOTES}\""
echo "      （没有 gh CLI：网页 Releases → Draft a new release → 选 v${VER} → 上传上面三个文件 → Publish）"
