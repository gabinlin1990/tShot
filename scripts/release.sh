#!/bin/bash
# 通用发版脚本：校验发版说明 → 跑校验 → 升版本号 → 归档 CHANGELOG / 发版说明 → 打包 → 提交打 tag → 推送 → GitHub Release（+ 可选 Gitee 镜像 Release）。
# 用法: bash scripts/release.sh [选项]
#   --version X.Y.Z       指定目标版本（默认按 --bump 递增）
#   --bump patch|minor|major  未指定 --version 时递增哪一位（默认 patch）
#   --config FILE         项目配置（默认 scripts/release.conf）
#   --title TEXT          release 提交标题括号里的简述（默认从发版说明第一条提炼）
#   --dry-run             只校验并打印计划，不改文件 / 不提交 / 不推送
#   --skip-test           跳过 TEST_CMD
#   --skip-build          跳过 BUILD_CMD（要求产物已存在）
#   --skip-publish        不 push、不创建 GitHub / Gitee Release（本地打包 + 提交 + 打 tag）
#   --yes                 不交互确认，直接执行
#
# 项目差异全部放配置文件；发版说明规则见 docs/RELEASE_NOTES.md 与 .opencode/skills/release/SKILL.md。
set -euo pipefail
cd "$(dirname "$0")/.."

CONFIG="scripts/release.conf"
TARGET_VERSION=""
BUMP="patch"
TITLE=""
DRY_RUN=0
SKIP_TEST=0
SKIP_BUILD=0
SKIP_PUBLISH=0
ASSUME_YES=0

die() { echo "错误：$*" >&2; exit 1; }
step() { echo; echo "==> $*"; }

# 临时文件清理：任何退出路径都不残留令牌临时文件 / 发版说明临时文件
GITEE_TOKEN_TMP=""
NOTES_TMP=""
cleanup_temp_files() {
  if [ -n "${GITEE_TOKEN_TMP:-}" ]; then rm -f "$GITEE_TOKEN_TMP"; fi
  if [ -n "${NOTES_TMP:-}" ]; then rm -f "$NOTES_TMP"; fi
}
trap cleanup_temp_files EXIT

# Gitee 镜像的 git 命令：显式走默认 ssh，避开仓库本地 core.sshCommand（通常给 GitHub 钉了另一把 key）
# 需要指定 key 时设 GITEE_SSH_COMMAND，例如 'ssh -i ~/.ssh/id_ed25519_gitee'
gitee_git() {
  GIT_SSH_COMMAND="${GITEE_SSH_COMMAND:-ssh}" git "$@"
}

# 读取 Gitee 访问令牌：优先环境变量 GITEE_TOKEN，其次 ~/.config/tshot/gitee-token（或 GITEE_TOKEN_FILE）。
# 令牌文件权限过宽（group/other 有任何权限位）时警告并提示 chmod 600（不自动改用户文件权限）。
gitee_token() {
  if [ -n "${GITEE_TOKEN:-}" ]; then
    printf '%s' "$GITEE_TOKEN"
    return 0
  fi
  local token_file="${GITEE_TOKEN_FILE:-$HOME/.config/tshot/gitee-token}"
  if [ -f "$token_file" ]; then
    local perms=""
    perms="$(stat -f '%Lp' "$token_file" 2>/dev/null || stat -c '%a' "$token_file" 2>/dev/null || true)"
    if [ -n "$perms" ] && [ $((8#$perms & 077)) -ne 0 ]; then
      echo "警告：Gitee 令牌文件权限过宽（${perms}）：${token_file}，建议 chmod 600 \"${token_file}\"" >&2
    fi
    tr -d '\r\n' < "$token_file"
  fi
}

# 把 Gitee 令牌写入 0600 临时文件，curl 用 `@文件` / `<文件` 从文件读取令牌，
# 令牌本身绝不出现在 curl 命令行 argv（ps 可见）；临时文件由 GITEE_TOKEN_TMP 跟踪，EXIT trap 兜底清理。
gitee_prepare_token_file() {
  local token="$1"
  GITEE_TOKEN_TMP="$(umask 077; mktemp "${TMPDIR:-/tmp}/${PROJECT_NAME}-gitee-token.XXXXXX")" \
    || die "无法创建临时 Gitee 令牌文件"
  chmod 600 "$GITEE_TOKEN_TMP" 2>/dev/null || { gitee_clear_token_file; die "无法收紧临时 Gitee 令牌文件权限"; }
  printf '%s' "$token" > "$GITEE_TOKEN_TMP" || { gitee_clear_token_file; die "无法写入临时 Gitee 令牌文件"; }
}

gitee_clear_token_file() {
  if [ -n "${GITEE_TOKEN_TMP:-}" ]; then
    rm -f "$GITEE_TOKEN_TMP"
    GITEE_TOKEN_TMP=""
  fi
}

while [ $# -gt 0 ]; do
  case "$1" in
    --version) TARGET_VERSION="${2:-}"; shift 2 ;;
    --bump) BUMP="${2:-}"; shift 2 ;;
    --config) CONFIG="${2:-}"; shift 2 ;;
    --title) TITLE="${2:-}"; shift 2 ;;
    --dry-run) DRY_RUN=1; shift ;;
    --skip-test) SKIP_TEST=1; shift ;;
    --skip-build) SKIP_BUILD=1; shift ;;
    --skip-publish) SKIP_PUBLISH=1; shift ;;
    --yes|-y) ASSUME_YES=1; shift ;;
    -h|--help) sed -n '2,18p' "$0"; exit 0 ;;
    *) die "未知参数：${1}（--help 查看用法）" ;;
  esac
done

[ -f "$CONFIG" ] || die "找不到配置文件 $CONFIG"
# shellcheck disable=SC1090
. "$CONFIG"
: "${PROJECT_NAME:?配置缺少 PROJECT_NAME}"
: "${REPO:?配置缺少 REPO}"
: "${VERSION_FILE:?配置缺少 VERSION_FILE}"
: "${VERSION_KEY:?配置缺少 VERSION_KEY}"
: "${RELEASE_NOTES_FILE:?配置缺少 RELEASE_NOTES_FILE}"

# Gitee 镜像（GITEE_REPO 留空则关闭；配置里已给默认值，--config 可覆盖）
GITEE_ENABLED=0
GITEE_TOKEN_VALUE=""
if [ -n "${GITEE_REPO:-}" ]; then
  case "$GITEE_REPO" in
    */*) ;;
    *) die "GITEE_REPO 需为 owner/repo：${GITEE_REPO}" ;;
  esac
  GITEE_ENABLED=1
  GITEE_PUSH_URL="${GITEE_PUSH_URL:-git@gitee.com:${GITEE_REPO}.git}"
  GITEE_API_BASE="${GITEE_API_BASE:-https://gitee.com/api/v5}"
fi

TODAY="$(TZ=Asia/Shanghai date +%F)"

# ---------- 版本号 ----------
read_version() {
  grep -m1 "\"$VERSION_KEY\"" "$VERSION_FILE" | sed -E 's/.*: *"([^"]+)".*/\1/'
}
CURRENT_VERSION="$(read_version)"
[[ "$CURRENT_VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "读不到合法版本号（${VERSION_FILE} 的 ${VERSION_KEY}：${CURRENT_VERSION}）"

if [ -n "$TARGET_VERSION" ]; then
  NEXT_VERSION="$TARGET_VERSION"
  [[ "$NEXT_VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "--version 需为 X.Y.Z：${NEXT_VERSION}"
elif [ "$BUMP" = "patch" ] || [ "$BUMP" = "minor" ] || [ "$BUMP" = "major" ]; then
  IFS=. read -r v_major v_minor v_patch <<<"$CURRENT_VERSION"
  case "$BUMP" in
    major) NEXT_VERSION="$((v_major + 1)).0.0" ;;
    minor) NEXT_VERSION="${v_major}.$((v_minor + 1)).0" ;;
    patch) NEXT_VERSION="${v_major}.${v_minor}.$((v_patch + 1))" ;;
  esac
else
  die "--bump 只能是 patch / minor / major"
fi

# 必须大于当前版本
if [ "$(printf '%s\n%s\n' "$CURRENT_VERSION" "$NEXT_VERSION" | sort -V | tail -1)" != "$NEXT_VERSION" ] || [ "$NEXT_VERSION" = "$CURRENT_VERSION" ]; then
  die "目标版本 $NEXT_VERSION 必须大于当前版本 $CURRENT_VERSION"
fi
TAG="v${NEXT_VERSION}"

# ---------- 前置检查 ----------
step "前置检查（当前 v${CURRENT_VERSION} → 目标 v${NEXT_VERSION}）"

[ -z "$(git status --porcelain)" ] || die "工作区不干净，先提交或清理改动再发版"
BRANCH="$(git rev-parse --abbrev-ref HEAD)"
[ -z "${MAIN_BRANCH:-}" ] || [ "$BRANCH" = "$MAIN_BRANCH" ] || die "请在 ${MAIN_BRANCH} 分支发版（当前：${BRANCH}）"
! git rev-parse -q --verify "refs/tags/$TAG" >/dev/null || die "tag $TAG 已存在"
if [ "$SKIP_PUBLISH" = "0" ] && [ "$DRY_RUN" = "0" ]; then
  command -v gh >/dev/null || die "缺少 gh（GitHub CLI）"
  ! gh release view "$TAG" --repo "$REPO" >/dev/null 2>&1 || die "GitHub Release $TAG 已存在"
  if [ "$GITEE_ENABLED" = "1" ]; then
    command -v curl >/dev/null || die "缺少 curl（Gitee 镜像发布需要）"
    GITEE_TOKEN_VALUE="$(gitee_token)"
    [ -n "$GITEE_TOKEN_VALUE" ] || die "Gitee 镜像发布需要令牌：export GITEE_TOKEN=... 或写入 ~/.config/tshot/gitee-token（Gitee 私人令牌勾选 projects 权限）"
    if ! gitee_tag="$(gitee_git ls-remote --tags "$GITEE_PUSH_URL" "refs/tags/$TAG")"; then
      die "无法访问 Gitee 仓库 ${GITEE_PUSH_URL}（检查 SSH key / 仓库是否存在）"
    fi
    [ -z "$gitee_tag" ] || die "Gitee 已存在 tag $TAG（${GITEE_PUSH_URL}）"
    gitee_check="$(mktemp "${TMPDIR:-/tmp}/${PROJECT_NAME}-gitee-check.XXXXXX")"
    gitee_prepare_token_file "$GITEE_TOKEN_VALUE"
    gitee_http="$(curl -sS -m 20 -G -o "$gitee_check" -w '%{http_code}' \
      --data-urlencode "access_token@${GITEE_TOKEN_TMP}" \
      "${GITEE_API_BASE}/repos/${GITEE_REPO}/releases/tags/${TAG}")" || { rm -f "$gitee_check"; gitee_clear_token_file; die "无法访问 Gitee API（${GITEE_API_BASE}）"; }
    gitee_clear_token_file
    case "$gitee_http" in
      200)
        if [ "$(python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); print("exists" if d else "")' "$gitee_check")" = "exists" ]; then
          rm -f "$gitee_check"; die "Gitee Release $TAG 已存在（${GITEE_REPO}）"
        fi
        ;;
      404) ;;
      401|403)
        rm -f "$gitee_check"; die "Gitee 令牌无效或无权限（HTTP $gitee_http；需要勾选 projects 读写仓库权限）" ;;
      *)
        rm -f "$gitee_check"; die "检查 Gitee Release 失败（HTTP $gitee_http）" ;;
    esac
    rm -f "$gitee_check"
  fi
fi
[ -f "$RELEASE_NOTES_FILE" ] || die "找不到发版说明 $RELEASE_NOTES_FILE"
if [ -n "${CHANGELOG_FILE:-}" ] && [ "$CHANGELOG_FILE" != "" ]; then
  [ -f "$CHANGELOG_FILE" ] || die "找不到 $CHANGELOG_FILE"
  grep -q '^## \[Unreleased\]' "$CHANGELOG_FILE" || die "$CHANGELOG_FILE 缺少 ## [Unreleased] 小节"
fi

# ---------- 发版说明校验（产品层面，仅允许 功能 / 修复 / 优化） ----------
NOTES_TMP="$(mktemp "${TMPDIR:-/tmp}/${PROJECT_NAME}-release-notes.XXXXXX")"

python3 - "$RELEASE_NOTES_FILE" "$NOTES_TMP" >&2 <<'PY'
import re
import sys

src, out_path = sys.argv[1], sys.argv[2]
text = open(src, encoding="utf-8").read()
match = re.search(r"^## \[Unreleased\][^\n]*\n(.*?)(?=^## \[|\Z)", text, re.S | re.M)
if not match:
    sys.exit("错误：docs/RELEASE_NOTES.md 缺少 ## [Unreleased] 小节")
body = match.group(1).strip()
if not body:
    sys.exit("错误：docs/RELEASE_NOTES.md 的 [Unreleased] 下没有发版说明")

allowed = ["功能", "修复", "优化"]
sections = []
current = None
for line in body.splitlines():
    heading = re.match(r"^###\s*(.+?)\s*$", line)
    if heading:
        name = heading.group(1).rstrip("：:")
        if name not in allowed:
            sys.exit(f"错误：发版说明只允许 ### 功能 / ### 修复 / ### 优化，发现 ### {name}")
        current = {"name": name, "lines": []}
        sections.append(current)
        continue
    if re.match(r"^\s*[-*]\s+\S", line) and current is None:
        sys.exit("错误：发版说明的条目必须写在 ### 功能 / ### 修复 / ### 优化 小节下")
    if current is not None:
        current["lines"].append(line)

if not sections:
    sys.exit("错误：发版说明需要按 ### 功能 / ### 修复 / ### 优化 分类（没有内容的小节直接省略）")
for section in sections:
    if not any(re.match(r"^\s*[-*]\s+\S", line) for line in section["lines"]):
        sys.exit(f"错误：发版说明「{section['name']}」小节下没有条目")

tech_hits = []
for line in body.splitlines():
    if re.search(r"`|\.swift\b|\.sh\b|根因|单测|测试通过|重构|构建号|NSScrollView|CALayer|AVPlayer", line):
        tech_hits.append(line.strip())
if tech_hits:
    print("提醒：发版说明偏技术，建议改成用户能感知的产品表述：", file=sys.stderr)
    for line in tech_hits:
        print("  " + line, file=sys.stderr)

open(out_path, "w", encoding="utf-8").write(body + "\n")
PY

if [ -z "$TITLE" ]; then
  TITLE="$(python3 -c 'import re, sys
body = open(sys.argv[1], encoding="utf-8").read()
for line in body.splitlines():
    match = re.match(r"^\s*[-*]\s+(.+)$", line)
    if match:
        text = re.sub("[" + chr(96) + "*]", "", match.group(1)).strip()
        print(text[:40])
        break' "$NOTES_TMP")"
fi
[ -n "$TITLE" ] || die "无法从发版说明提炼提交标题，用 --title 指定"

echo "  发版说明：$RELEASE_NOTES_FILE"
sed 's/^/    /' "$NOTES_TMP"

if [ "$DRY_RUN" = "1" ]; then
  step "Dry-run 计划"
  echo "  版本：v${CURRENT_VERSION} → v${NEXT_VERSION}"
  echo "  标题：release: v${NEXT_VERSION}（${TITLE}）"
  echo "  更新：$VERSION_FILE ($VERSION_KEY=$NEXT_VERSION${BUILD_KEY:+, $BUILD_KEY+1})"
  [ -n "${CHANGELOG_FILE:-}" ] && echo "  归档：$CHANGELOG_FILE 的 [Unreleased] → [${NEXT_VERSION}] - ${TODAY}"
  echo "  归档：$RELEASE_NOTES_FILE 的 [Unreleased] → [${NEXT_VERSION}] - ${TODAY}"
  [ "$SKIP_TEST" = "0" ] && [ -n "${TEST_CMD:-}" ] && echo "  校验：$TEST_CMD"
  [ "$SKIP_BUILD" = "0" ] && echo "  打包：${BUILD_CMD:-（未配置）}"
  [ "$SKIP_PUBLISH" = "0" ] && echo "  发布：git push origin ${BRANCH} + tag ${TAG} + gh release create ${TAG}（@${REPO}）"
  if [ "$SKIP_PUBLISH" = "0" ] && [ "$GITEE_ENABLED" = "1" ]; then
    if [ -n "$(gitee_token)" ]; then gitee_token_state="令牌已设置"; else gitee_token_state="缺少令牌（GITEE_TOKEN / ~/.config/tshot/gitee-token）"; fi
    echo "  Gitee 镜像：git push ${GITEE_PUSH_URL} ${BRANCH} + tag ${TAG} + Gitee Release 上传资产（${GITEE_REPO}；${gitee_token_state}）"
  fi
  echo "  （dry-run 未修改任何文件）"
  exit 0
fi

if [ "$ASSUME_YES" = "0" ]; then
  printf '\n确认发布 v%s ？[y/N] ' "$NEXT_VERSION"
  read -r answer
  [ "$answer" = "y" ] || [ "$answer" = "Y" ] || die "已取消"
fi

# ---------- 校验 ----------
if [ "$SKIP_TEST" = "0" ] && [ -n "${TEST_CMD:-}" ]; then
  step "运行校验"
  eval "$TEST_CMD"
fi

# ---------- 改版本号 / 归档文档 ----------
step "升版本号并归档文档"
export RELEASE_VERSION="$NEXT_VERSION"
export RELEASE_NOTES_PATH="$NOTES_TMP"
export PROJECT_NAME REPO
if [ "$GITEE_ENABLED" = "1" ]; then
  export GITEE_REPO GITEE_API_BASE
fi

python3 - "$VERSION_FILE" "$VERSION_KEY" "${BUILD_KEY:-}" "$NEXT_VERSION" <<'PY'
import re
import sys

path, version_key, build_key, new_version = sys.argv[1:5]
text = open(path, encoding="utf-8").read()

def replace_key(src, key, value):
    pattern = re.compile(r'("' + re.escape(key) + r'"\s*:\s*")([^"]+)(")')
    result, count = pattern.subn(lambda m: m.group(1) + value + m.group(3), src, count=1)
    if count != 1:
        sys.exit(f"错误：{path} 里找不到字段 {key}")
    return result

text = replace_key(text, version_key, new_version)
if build_key:
    match = re.search(r'"' + re.escape(build_key) + r'"\s*:\s*"([^"]+)"', text)
    if not match:
        sys.exit(f"错误：{path} 里找不到字段 {build_key}")
    old_build = match.group(1)
    if not old_build.isdigit():
        sys.exit(f"错误：{build_key} 当前值不是整数：{old_build}")
    text = replace_key(text, build_key, str(int(old_build) + 1))
open(path, "w", encoding="utf-8").write(text)
PY

finalize_doc() {
  local file="$1"
  python3 - "$file" "$NEXT_VERSION" "$TODAY" <<'PY'
import re
import sys

path, version, today = sys.argv[1:4]
text = open(path, encoding="utf-8").read()
new_text, count = re.subn(
    r"^## \[Unreleased\][^\n]*$",
    f"## [Unreleased]\n\n## [{version}] - {today}",
    text,
    count=1,
    flags=re.M,
)
if count != 1:
    sys.exit(f"错误：{path} 缺少 ## [Unreleased]")
open(path, "w", encoding="utf-8").write(new_text)
PY
}
[ -n "${CHANGELOG_FILE:-}" ] && finalize_doc "$CHANGELOG_FILE"
finalize_doc "$RELEASE_NOTES_FILE"

rollback_docs() {
  git checkout -- "$VERSION_FILE" "${CHANGELOG_FILE:-$RELEASE_NOTES_FILE}" "$RELEASE_NOTES_FILE" 2>/dev/null || true
  if [ -n "${CHANGELOG_FILE:-}" ]; then
    git checkout -- "$CHANGELOG_FILE" 2>/dev/null || true
  fi
}

# ---------- 打包 ----------
if [ "$SKIP_BUILD" = "0" ]; then
  [ -n "${BUILD_CMD:-}" ] || die "配置缺少 BUILD_CMD"
  step "打包 Release"
  # make-release.sh 内含发布签名断言（无 get-task-allow + Hardened Runtime），失败非 0 退出
  if ! eval "$BUILD_CMD"; then
    rollback_docs
    die "打包失败，已还原版本号与文档改动"
  fi
fi

ASSETS=()
for template in "${RELEASE_ASSETS[@]:-}"; do
  [ -n "$template" ] || continue
  asset="${template//\{version\}/$NEXT_VERSION}"
  [ -f "$asset" ] || { rollback_docs; die "找不到发布产物 $asset"; }
  ASSETS+=("$asset")
done

# ---------- 提交 / 打 tag / 推送 / 发布 ----------
step "提交并打 tag $TAG"
git add -- "$VERSION_FILE" ${CHANGELOG_FILE:+"$CHANGELOG_FILE"} "$RELEASE_NOTES_FILE"
git commit -m "release: v${NEXT_VERSION}（${TITLE}）"
git tag "$TAG"

# 创建 Gitee Release 并上传资产（access_token 放 0600 临时文件由 curl 从文件读取，不进 argv、不打印）
publish_gitee_release() {
  local token="$1" tag="$2" version="$3" branch="$4" notes_file="$5"; shift 5
  local api="${GITEE_API_BASE}/repos/${GITEE_REPO}/releases"
  local resp http release_id asset resp2 http2 url token_file

  gitee_prepare_token_file "$token"
  token_file="$GITEE_TOKEN_TMP"

  resp="$(mktemp "${TMPDIR:-/tmp}/${PROJECT_NAME}-gitee-release.XXXXXX")"
  if ! http="$(curl -sS -m 60 -o "$resp" -w '%{http_code}' -X POST "$api" \
    --data-urlencode "access_token@$token_file" \
    --data-urlencode "tag_name=$tag" \
    --data-urlencode "target_commitish=$branch" \
    --data-urlencode "name=v$version" \
    --data-urlencode "body@$notes_file" \
    --data-urlencode "prerelease=false")"; then
    cat "$resp" >&2; rm -f "$resp"; gitee_clear_token_file; die "Gitee Release 创建请求失败"
  fi
  if [ "$http" != "200" ] && [ "$http" != "201" ]; then
    cat "$resp" >&2; rm -f "$resp"; gitee_clear_token_file; die "Gitee Release 创建失败（HTTP $http）"
  fi
  release_id="$(python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); print(d.get("id", "") if isinstance(d, dict) else "")' "$resp")"
  rm -f "$resp"
  [ -n "$release_id" ] || { gitee_clear_token_file; die "Gitee Release 响应缺少 id"; }
  echo "  Gitee Release id=${release_id}（${GITEE_REPO}）"

  for asset in "$@"; do
    resp2="$(mktemp "${TMPDIR:-/tmp}/${PROJECT_NAME}-gitee-asset.XXXXXX")"
    if ! http2="$(curl -sS -m 600 -o "$resp2" -w '%{http_code}' -X POST "${api}/${release_id}/attach_files" \
      -F "access_token=<$token_file" \
      -F "file=@${asset}")"; then
      cat "$resp2" >&2; rm -f "$resp2"; gitee_clear_token_file; die "Gitee 资产上传失败：$asset"
    fi
    if [ "$http2" != "200" ] && [ "$http2" != "201" ]; then
      cat "$resp2" >&2; rm -f "$resp2"; gitee_clear_token_file; die "Gitee 资产上传失败：$asset（HTTP $http2）"
    fi
    url="$(python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); print(d.get("browser_download_url", "") if isinstance(d, dict) else "")' "$resp2")"
    echo "  ✓ $(basename "$asset")${url:+ -> $url}"
    rm -f "$resp2"
  done
  gitee_clear_token_file
}

if [ "$SKIP_PUBLISH" = "0" ]; then
  step "推送到 GitHub"
  git push origin "$BRANCH"
  git push origin "$TAG"

  step "创建 GitHub Release $TAG"
  gh release create "$TAG" "${ASSETS[@]}" \
    --repo "$REPO" \
    --title "v${NEXT_VERSION}" \
    --notes-file "$NOTES_TMP"

  if [ "$GITEE_ENABLED" = "1" ]; then
    step "推送到 Gitee 镜像（${GITEE_REPO}）"
    gitee_git push "$GITEE_PUSH_URL" "$BRANCH"
    gitee_git push "$GITEE_PUSH_URL" "$TAG"

    step "创建 Gitee Release $TAG"
    publish_gitee_release "$GITEE_TOKEN_VALUE" "$TAG" "$NEXT_VERSION" "$BRANCH" "$NOTES_TMP" "${ASSETS[@]}"
  fi
else
  step "已跳过推送与 GitHub / Gitee Release（--skip-publish）"
fi

step "完成 v${NEXT_VERSION}"
for asset in "${ASSETS[@]}"; do echo "  $asset"; done
echo "  发版说明：${RELEASE_NOTES_FILE}"
