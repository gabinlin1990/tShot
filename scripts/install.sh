#!/bin/bash
# tShot 一行安装脚本（direct 非沙盒版首次安装 / one-line installer for the direct build of tShot）
#
# 这是【模板】：下面的 TSHOT_VERSION / TSHOT_SHA256 是占位符（@@...@@），发版时由
# scripts/render-install.sh 填成真实版本号与 tShot-<版本>.zip 的 SHA-256，生成 Release 资产
# install.sh（GitHub / Gitee Release 都会上传）。直接跑模板会报错退出；本地生成：
#   bash scripts/render-install.sh <版本> <zip 的 sha256> /tmp/install.sh
#
# 发布后的用法（脚本内嵌版本号，不需要参数）:
#   curl -fsSL https://github.com/gabinlin1990/tShot/releases/latest/download/install.sh | bash
#   bash install.sh --dry-run                     # 只下载校验，不改安装目录
#   bash install.sh --local-zip ~/Downloads/tShot-1.0.86.zip   # 用本地已下载的 zip
#
# 参数:
#   --version          打印脚本内嵌的版本号 / SHA-256 / 下载地址
#   --dry-run          下载、校验 SHA-256、解压并检查 app 版本，但不改动安装目录、不启动
#   --local-zip PATH   用本地 zip（跳过网络下载，仍校验 SHA-256）
#   --install-dir DIR  安装到 DIR（默认 /Applications；不可写时回退 ~/Applications）
#   --no-open          装完不自动打开 tShot
#   -h, --help         帮助
# 环境变量:
#   TSHOT_INSTALL_DIR  同 --install-dir
#   TSHOT_ZIP_URL      只从这个地址下载（覆盖默认的 GitHub + Gitee 回退）
#
# 流程（全部校验通过才动安装目录）:
#   GitHub 下载（失败回退 Gitee）→ SHA-256 比对脚本内嵌值 → ditto 解压到临时目录
#   → 检查 bundle id 与版本号 → 停掉守护层 LaunchAgent（launchctl bootout <bundleid>.watchdog，best-effort）
#   → 请求正在运行的 tShot 退出（必要时强制结束）→ 清掉残留的 running 标记（旧 pid / 已死 pid）
#   → 旧版移到备份 → 新版放入安装目录（失败还原旧版）→ 去掉 com.apple.quarantine → codesign 校验
#   （失败只警告）→ 打开 tShot；任何一步失败都不会留下半装状态；临时目录退出即删。

set -euo pipefail

# ---- 发版时由 scripts/render-install.sh 写入（不要手改这两行）----
TSHOT_VERSION="@@TSHOT_VERSION@@"
TSHOT_SHA256="@@TSHOT_SHA256@@"
# ------------------------------------------------------------------

TSHOT_GITHUB_REPO="gabinlin1990/tShot"
TSHOT_GITEE_REPO="gabinlin/tShop"
TSHOT_BUNDLE_ID="io.github.gabinlin1990.tshot"
TSHOT_TEAM_ID="47P7D42GZW"
APP_NAME="tShot"
# 守护层（watchdog，direct 变体）的 LaunchAgent 标签：约定同 tRequest 的 <bundleid>.watchdog
# （bundle 内 Contents/Library/LaunchAgents/<label>.plist；将来 tShot 的 watchdog 必须沿用这个标签）。
TSHOT_WATCHDOG_LABEL="${TSHOT_BUNDLE_ID}.watchdog"
ZIP_NAME="${APP_NAME}-${TSHOT_VERSION}.zip"
GITHUB_ZIP_URL="https://github.com/${TSHOT_GITHUB_REPO}/releases/download/v${TSHOT_VERSION}/${ZIP_NAME}"
GITEE_ZIP_URL="https://gitee.com/${TSHOT_GITEE_REPO}/releases/download/v${TSHOT_VERSION}/${ZIP_NAME}"

die() {
  echo "✗ $1" >&2
  [ -z "${2:-}" ] || echo "  $2" >&2
  exit 1
}

usage() {
  sed -n '2,31p' "$0" 2>/dev/null | sed 's/^# \{0,1\}//' || true
}

DRY_RUN=0
NO_OPEN=0
LOCAL_ZIP=""
INSTALL_DIR_ARG=""
ACTION="install"

while [ $# -gt 0 ]; do
  case "$1" in
    --version|-V) ACTION="version"; shift ;;
    --dry-run) DRY_RUN=1; shift ;;
    --no-open) NO_OPEN=1; shift ;;
    --local-zip)
      [ $# -ge 2 ] || die "--local-zip 需要一个 zip 路径 / --local-zip needs a path"
      LOCAL_ZIP="$2"; shift 2 ;;
    --local-zip=*) LOCAL_ZIP="${1#*=}"; shift ;;
    --install-dir)
      [ $# -ge 2 ] || die "--install-dir 需要一个目录 / --install-dir needs a directory"
      INSTALL_DIR_ARG="$2"; shift 2 ;;
    --install-dir=*) INSTALL_DIR_ARG="${1#*=}"; shift ;;
    -h|--help) usage; exit 0 ;;
    *) die "未知参数 / unknown option: $1（--help 查看用法）" ;;
  esac
done

if [ "$(uname -s)" != "Darwin" ]; then
  die "这个脚本只能在 macOS 上运行（当前系统：$(uname -s)）/ this installer supports macOS only"
fi

# 模板未写入版本号 / SHA-256 时不能安装（防止有人把源码里的模板当成发布脚本跑）
if [ -z "$TSHOT_VERSION" ] || [ -z "$TSHOT_SHA256" ] \
   || case "$TSHOT_VERSION$TSHOT_SHA256" in *@@*) true ;; *) false ;; esac; then
  die "这是源码模板（版本号 / SHA-256 还是占位符），不是可安装的发布版本。请用 scripts/render-install.sh 生成 / this is the unreleased source template"
fi

if [ "$ACTION" = "version" ]; then
  echo "tShot install script: v${TSHOT_VERSION}"
  echo "sha256: ${TSHOT_SHA256}"
  echo "github: ${GITHUB_ZIP_URL}"
  echo "gitee: ${GITEE_ZIP_URL}"
  exit 0
fi

TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/tshot-install.XXXXXX")" || die "无法创建临时目录 / cannot create temp directory"
KEEP_TMP=0
cleanup() {
  if [ "$KEEP_TMP" = "1" ]; then
    echo "注意：临时目录保留在 ${TMP_DIR} / temp dir kept" >&2
  else
    rm -rf "$TMP_DIR" 2>/dev/null || true
  fi
}
trap cleanup EXIT

# ---------------------------------------------------------------- 1) 取 zip
# 下载成功与否看「文件存在且非空」，不看 curl 退出码：curl 8.14 用 --retry 时连接失败
# 仍可能返回 0（实测本机 x86_64 构建），只看退出码会把失败当成功、也不会回退 Gitee。
download_to() {  # download_to <url> <out-file>
  rm -f "$2"
  curl -fsSL --retry 3 --retry-delay 2 --connect-timeout 15 --max-time 900 -o "$2" "$1" || true
  [ -s "$2" ]
}
ZIP_FILE="${TMP_DIR}/${ZIP_NAME}"
if [ -n "$LOCAL_ZIP" ]; then
  [ -f "$LOCAL_ZIP" ] || die "找不到本地 zip：${LOCAL_ZIP} / local zip not found"
  ZIP_FILE="$LOCAL_ZIP"
  echo "==> 使用本地 zip / using local zip: ${LOCAL_ZIP}"
elif [ -n "${TSHOT_ZIP_URL:-}" ]; then
  echo "==> 下载 / downloading: ${TSHOT_ZIP_URL}"
  download_to "$TSHOT_ZIP_URL" "$ZIP_FILE" || die "下载失败 / download failed: ${TSHOT_ZIP_URL}"
else
  echo "==> 下载 / downloading: ${GITHUB_ZIP_URL}"
  if ! download_to "$GITHUB_ZIP_URL" "$ZIP_FILE"; then
    echo "    GitHub 下载失败，改用 Gitee 镜像 / GitHub download failed, trying Gitee mirror"
    echo "==> 下载 / downloading: ${GITEE_ZIP_URL}"
    if ! download_to "$GITEE_ZIP_URL" "$ZIP_FILE"; then
      die "GitHub 与 Gitee 都下载失败。请检查网络，或手动下载 ${ZIP_NAME} 后用 --local-zip <路径> 安装 / download failed from both GitHub and Gitee"
    fi
  fi
fi

# ---------------------------------------------------------------- 2) 校验 SHA-256
echo "==> 校验 SHA-256 / verifying SHA-256"
ACTUAL_SHA="$(shasum -a 256 "$ZIP_FILE" | awk '{print $1}')"
EXPECTED_SHA="$(printf '%s' "$TSHOT_SHA256" | tr 'A-Z' 'a-z')"
if [ "$(printf '%s' "$ACTUAL_SHA" | tr 'A-Z' 'a-z')" != "$EXPECTED_SHA" ]; then
  die "SHA-256 不匹配（zip 可能损坏、被替换，或脚本与 zip 不是同一版本），已中止 / SHA-256 mismatch, aborting
  期望 expected: ${EXPECTED_SHA}
  实际 actual:   ${ACTUAL_SHA}
  文件 file:     ${ZIP_FILE}"
fi
echo "    ${ACTUAL_SHA}"

# ---------------------------------------------------------------- 3) 解压并检查 app
echo "==> 解压到临时目录 / extracting to temp dir"
STAGE_DIR="${TMP_DIR}/stage"
mkdir -p "$STAGE_DIR"
if ! ditto -x -k "$ZIP_FILE" "$STAGE_DIR" >/dev/null 2>&1; then
  die "解压失败（zip 可能损坏）/ failed to extract zip"
fi
NEW_APP="${STAGE_DIR}/${APP_NAME}.app"
[ -d "$NEW_APP" ] || die "zip 里找不到 ${APP_NAME}.app / ${APP_NAME}.app not found in zip"

PLIST="${NEW_APP}/Contents/Info.plist"
[ -f "$PLIST" ] || die "app 里缺少 Info.plist / missing Info.plist in app bundle"
BUNDLE_ID="$(defaults read "$PLIST" CFBundleIdentifier 2>/dev/null || true)"
BUNDLE_VERSION="$(defaults read "$PLIST" CFBundleShortVersionString 2>/dev/null || true)"
[ "$BUNDLE_ID" = "$TSHOT_BUNDLE_ID" ] || die "zip 里的 app 不是 tShot（bundle id=${BUNDLE_ID:-无}，期望 ${TSHOT_BUNDLE_ID}）/ unexpected bundle id"
[ "$BUNDLE_VERSION" = "$TSHOT_VERSION" ] || die "zip 里的版本（${BUNDLE_VERSION:-未知}）与脚本版本（${TSHOT_VERSION}）不一致 / bundle version mismatch"
echo "    tShot ${BUNDLE_VERSION}（${BUNDLE_ID}）"

# ---------------------------------------------------------------- 4) 决定安装目录
EXPLICIT_DIR=0
if [ -n "$INSTALL_DIR_ARG" ]; then
  INSTALL_DIR="$INSTALL_DIR_ARG"; EXPLICIT_DIR=1
elif [ -n "${TSHOT_INSTALL_DIR:-}" ]; then
  INSTALL_DIR="$TSHOT_INSTALL_DIR"; EXPLICIT_DIR=1
elif [ -w "/Applications" ]; then
  INSTALL_DIR="/Applications"
else
  INSTALL_DIR="${HOME}/Applications"
  echo "提示：/Applications 不可写，改装到 ${INSTALL_DIR} / /Applications is not writable, installing to ~/Applications"
fi
DEST="${INSTALL_DIR}/${APP_NAME}.app"

if [ "$DRY_RUN" = "1" ]; then
  if [ -e "$DEST" ]; then
    echo "    （会替换已有安装 / would replace existing ${DEST}）"
  fi
  echo "==> Dry-run：校验通过（tShot ${BUNDLE_VERSION}），未改动任何文件 / dry-run: verified, nothing changed"
  echo "    将安装到 would install to: ${DEST}"
  exit 0
fi

if [ "$EXPLICIT_DIR" = "1" ]; then
  mkdir -p "$INSTALL_DIR" 2>/dev/null || die "无法创建安装目录 / cannot create install dir: ${INSTALL_DIR}"
fi
[ -d "$INSTALL_DIR" ] || die "安装目录不存在 / install dir does not exist: ${INSTALL_DIR}"
[ -w "$INSTALL_DIR" ] || die "安装目录不可写（换个目录用 --install-dir 指定，例如 ~/Applications）/ install dir is not writable: ${INSTALL_DIR}"

# ---------------------------------------------------------------- 5) 退出正在运行的 tShot + 清守护标记
#
# 守护层（watchdog，direct 变体）约定（与 tRequest 的 WatchdogStore 同构，将来 tShot 实现必须沿用）：
#   running 标记 = ~/Library/Application Support/tShot/watchdog/running.json（非沙盒；JSON 至少含 "pid"）
#   主进程启动时写、正常退出（⌘Q / applicationWillTerminate / atexit）时删；异常退出（崩溃 / kill -9 /
#   SIGTERM 不走清理路径）标记残留 → 守护 agent 宽限期（3s）后把 app 拉起来。
# 覆盖安装用 pkill(SIGTERM) 结束旧 tShot 时旧 app 走不到正常退出清理 → 标记残留 → 守护会把旧/新 app
# 拉起来，正好撞上替换 /Applications/tShot.app。所以结束旧进程（或发现它本来就没在跑）之后、替换之前，
# 把「属于本次被结束的旧 pid」或「pid 已不存在的陈旧」running 标记删掉。只删 running.json 本身，
# 不碰 watchdog 目录里别的状态（state.json 崩溃计数等）。
watchdog_running_marker() {
  printf '%s' "${HOME}/Library/Application Support/tShot/watchdog/running.json"
}

# 读 running.json 里的 pid（正整数）；文件不存在 / JSON 坏 / 没有 pid / 不是数字 → 输出空。
# 用系统自带 /usr/bin/plutil 解析（不依赖第三方 JSON 工具；JSON 带空白 / 换行都行）。
read_watchdog_marker_pid() {  # read_watchdog_marker_pid <marker-file>
  local raw=""
  raw="$("/usr/bin/plutil" -extract pid raw -o - "$1" 2>/dev/null || true)"
  # 去掉尾部空白 / 换行
  raw="$(printf '%s' "$raw" | tr -d '[:space:]')"
  case "$raw" in
    ''|*[!0-9]*) printf '%s' "" ;;
    0) printf '%s' "" ;;
    *) printf '%s' "$raw" ;;
  esac
}

# 清理守护层 running 标记。参数 = 本次结束的旧 tShot pid（可为空 = 旧 app 本来就没在跑）。
# 规则：
#   - 标记 pid 属于本次被结束的旧 pid → 删（不依赖进程表判断）；
#   - 标记 pid 已不存在（ps 查不到）→ 陈旧标记，删；
#   - 标记 pid 属于别的活进程（不是本次结束的，例如已就位的新版）→ 不删；
#   - JSON 解析失败 / 没有 pid / 无法确定 → 不删（只提示），不报错、不中断安装。
cleanup_watchdog_running_marker() {  # cleanup_watchdog_running_marker [old-pid ...]
  local marker pid old
  marker="$(watchdog_running_marker)"
  [ -f "$marker" ] || return 0
  pid="$(read_watchdog_marker_pid "$marker")"
  if [ -z "$pid" ]; then
    echo "    守护层 running 标记解析不出 pid，保留不动 / watchdog running marker unreadable, leaving it: ${marker}"
    return 0
  fi
  for old in "$@"; do
    if [ -n "$old" ] && [ "$pid" = "$old" ]; then
      if rm -f "$marker" 2>/dev/null; then
        echo "    已清理旧进程的守护层 running 标记（pid ${pid}）/ removed watchdog running marker of the terminated tShot (pid ${pid})"
      fi
      return 0
    fi
  done
  # 用 ps 判断 pid 是否还存在（kill -0 对别人的进程会因 EPERM 失败，被误判成「已死」）
  if /bin/ps -p "$pid" -o pid= >/dev/null 2>&1; then
    echo "    守护层 running 标记属于仍在运行的进程（pid ${pid}），保留不动 / watchdog marker belongs to a live process (pid ${pid}), leaving it"
    return 0
  fi
  if rm -f "$marker" 2>/dev/null; then
    echo "    已清理陈旧的守护层 running 标记（pid ${pid} 已不存在）/ removed stale watchdog running marker (pid ${pid} is gone)"
  fi
  return 0
}

# 停掉守护层 LaunchAgent（best-effort）：`launchctl bootout gui/<uid>/<bundleid>.watchdog`。
# 这是比清 running 标记更根本的一层——agent 还登记在 launchd 里的话，旧 app 被 pkill(SIGTERM)
# 留下 running 标记时，它 3 秒后就会把旧/新 app 拉起来撞上替换；bootout 后当前登录会话里 agent
# 不再运行，不会再拉起任何进程。agent 没登记 / 已卸载 / launchctl 失败都不报错、不中断安装。
# 新版启动后会自己重新登记（SMAppService.agent.register，将来 tShot 的 watchdog 实现负责）。
stop_watchdog_agent() {
  local uid=""
  command -v launchctl >/dev/null 2>&1 || return 0
  uid="$(id -u 2>/dev/null || true)"
  [ -n "$uid" ] || return 0
  if launchctl bootout "gui/${uid}/${TSHOT_WATCHDOG_LABEL}" >/dev/null 2>&1; then
    echo "    已停止守护层 LaunchAgent（${TSHOT_WATCHDOG_LABEL}）/ stopped the watchdog LaunchAgent"
  fi
  return 0
}

# 只在标准安装位置（/Applications、~/Applications）时动正在运行的 tShot；
# 自定义 --install-dir（便携 / 测试）不去打断用户当前开着的 tShot（也不动 running 标记 / LaunchAgent）。
quit_running_app() {
  local old_pids="" p
  # 先停守护层（早于结束旧进程：否则 agent 可能在 pkill 与替换之间把 app 拉起来），再退出旧 tShot
  stop_watchdog_agent
  old_pids="$(pgrep -x "$APP_NAME" 2>/dev/null || true)"
  if [ -n "$old_pids" ]; then
    echo "==> 检测到 tShot 正在运行，请求退出 / tShot is running, asking it to quit"
    osascript -e "tell application \"${APP_NAME}\" to quit" >/dev/null 2>&1 || true
    local tries=0
    while pgrep -x "$APP_NAME" >/dev/null 2>&1 && [ "$tries" -lt 8 ]; do
      sleep 0.25
      tries=$((tries + 1))
    done
    if pgrep -x "$APP_NAME" >/dev/null 2>&1; then
      echo "    未能正常退出，强制结束 / still running, terminating"
      pkill -x "$APP_NAME" >/dev/null 2>&1 || true
      tries=0
      while pgrep -x "$APP_NAME" >/dev/null 2>&1 && [ "$tries" -lt 12 ]; do
        sleep 0.25
        tries=$((tries + 1))
      done
    fi
    if pgrep -x "$APP_NAME" >/dev/null 2>&1; then
      die "tShot 仍在运行，请手动退出后再重试 / tShot is still running; quit it and retry"
    fi
  fi
  # 旧进程已结束（或本来就没在跑）→ 在替换安装目录之前清掉残留的 running 标记
  local old_pid_list=()
  for p in $old_pids; do
    case "$p" in
      ''|*[!0-9]*) ;;
      *) old_pid_list+=("$p") ;;
    esac
  done
  if [ "${#old_pid_list[@]}" -gt 0 ]; then
    cleanup_watchdog_running_marker "${old_pid_list[@]}"
  else
    cleanup_watchdog_running_marker
  fi
}
if [ "$INSTALL_DIR" = "/Applications" ] || [ "$INSTALL_DIR" = "${HOME}/Applications" ]; then
  quit_running_app
fi

# ---------------------------------------------------------------- 6) 备份旧版 → 放入新版
BACKUP_APP="${TMP_DIR}/backup/${APP_NAME}.app"
HAD_OLD=0

restore_old() {
  [ "$HAD_OLD" = "1" ] || return 0
  [ -d "$BACKUP_APP" ] || return 0
  if rm -rf "$DEST" && mv "$BACKUP_APP" "$DEST"; then
    echo "  已还原旧版本 / restored the previous version" >&2
  else
    KEEP_TMP=1
    echo "  还原旧版本失败，旧版备份留在：${BACKUP_APP}（请手动移回 ${DEST}）/ restore failed, backup kept" >&2
  fi
}

if [ -d "$DEST" ]; then
  echo "==> 备份旧版本 / backing up existing ${DEST}"
  mkdir -p "${TMP_DIR}/backup"
  if ! mv "$DEST" "$BACKUP_APP"; then
    die "无法移走旧版本（是否被占用或权限不足？）/ cannot move away the existing app"
  fi
  HAD_OLD=1
fi

STAGED="${INSTALL_DIR}/.${APP_NAME}.app.installing.$$"
rm -rf "$STAGED"

echo "==> 安装到 / installing to ${DEST}"
if ! ditto "$NEW_APP" "$STAGED"; then
  rm -rf "$STAGED" 2>/dev/null || true
  restore_old
  die "复制新版本失败 / failed to copy the new app"
fi
if ! mv "$STAGED" "$DEST"; then
  rm -rf "$STAGED" 2>/dev/null || true
  restore_old
  die "放入新版本失败 / failed to move the new app into place"
fi

# ---------------------------------------------------------------- 7) 去隔离属性 + 校验
# 脚本下载的文件没有 com.apple.quarantine（只有浏览器 / 沙盒 App 下载才带），
# 这里兜底清一遍，保险起见（/Applications 下由用户手动拖入的旧包可能带）。
xattr -dr com.apple.quarantine "$DEST" 2>/dev/null || true

INSTALLED_VERSION="$(defaults read "${DEST}/Contents/Info.plist" CFBundleShortVersionString 2>/dev/null || true)"
[ "$INSTALLED_VERSION" = "$TSHOT_VERSION" ] || echo "警告：安装后读到的版本是「${INSTALLED_VERSION:-未知}」，与 ${TSHOT_VERSION} 不一致 / warning: installed version differs"

if command -v codesign >/dev/null 2>&1; then
  echo "==> 校验签名 / verifying signature"
  if ! codesign --verify --deep --strict "$DEST" >/dev/null 2>&1; then
    echo "  警告：codesign 校验未通过（签名缺失 / 不完整）。SHA-256 已与发布值一致，可继续使用 / warning: codesign verification failed"
  else
    SIGN_TEAM="$(codesign -dv "$DEST" 2>&1 | awk -F= '/^TeamIdentifier=/{print $2; exit}')"
    if [ -n "$TSHOT_TEAM_ID" ] && [ "$SIGN_TEAM" != "$TSHOT_TEAM_ID" ]; then
      echo "  警告：签名 Team 为「${SIGN_TEAM:-无}」，与预期的 ${TSHOT_TEAM_ID} 不一致 / warning: unexpected signing team"
    fi
  fi
fi

# ---------------------------------------------------------------- 8) 启动 + 结果
if [ "$NO_OPEN" = "0" ]; then
  if ! open -g "$DEST" >/dev/null 2>&1; then
    echo "提示：未能自动打开，请手动打开 ${DEST} / could not open automatically, open it manually"
  fi
fi

echo
echo "✓ 已安装 tShot ${TSHOT_VERSION} → ${DEST}"
echo "  installed tShot ${TSHOT_VERSION} → ${DEST}"
echo "  SHA-256 已与发布值一致，隔离属性已清除（首次打开不再被 Gatekeeper 拦）/ checksum matches, quarantine cleared"
echo "  之后的更新：在 tShot 里点「检查更新…」，会原地覆盖安装（同一签名 Team，已授权的权限保留）/ use Check for Updates inside the app"
if [ "$INSTALL_DIR" != "/Applications" ]; then
  echo "  注意：tShot 装在 ${INSTALL_DIR}（不是 /Applications），可从那里打开或拖进 Dock / installed to ${INSTALL_DIR}"
fi
