#!/bin/bash
# 从模板 scripts/install.sh 生成发布用的一行安装脚本（写入版本号与 zip 的 SHA-256）。
# 用法: bash scripts/render-install.sh <version> <zip-sha256> <out-path>
#   例: bash scripts/render-install.sh 1.0.86 "$(shasum -a 256 build/release/tShot-1.0.86.zip | awk '{print $1}')" build/release/install.sh
# 输出文件可执行（0755），生成后会自检：占位符已全部替换、内嵌版本号与 SHA-256 正确、bash -n 通过。
# 发版时由 scripts/make-release.sh（direct 变体）调用，结果作为 Release 资产 install.sh 上传。
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
TEMPLATE="${ROOT_DIR}/scripts/install.sh"

die() { echo "render-install 错误：$*" >&2; exit 1; }

[ $# -eq 3 ] || die "用法：bash scripts/render-install.sh <version> <zip-sha256> <out-path>"
VERSION="$1"
SHA256="$2"
OUT="$3"

[ -f "$TEMPLATE" ] || die "找不到模板 ${TEMPLATE}"
printf '%s' "$VERSION" | grep -Eq '^[0-9]+\.[0-9]+\.[0-9]+$' || die "版本号应形如 x.y.z：${VERSION}"
SHA256_LOWER="$(printf '%s' "$SHA256" | tr 'A-Z' 'a-z')"
printf '%s' "$SHA256_LOWER" | grep -Eq '^[0-9a-f]{64}$' || die "SHA-256 应为 64 位十六进制：${SHA256}"
[ -n "$OUT" ] || die "缺少输出路径"
OUT_ABS="$(cd "$(dirname "$OUT")" 2>/dev/null && pwd || true)/$(basename "$OUT")"
[ "$OUT_ABS" != "$TEMPLATE" ] || die "输出路径不能覆盖模板 ${TEMPLATE}"

mkdir -p "$(dirname "$OUT")"
TMP_OUT="${OUT}.tmp.$$"
trap 'rm -f "$TMP_OUT"' EXIT

python3 - "$TEMPLATE" "$TMP_OUT" "$VERSION" "$SHA256_LOWER" <<'PY'
import sys

template_path, out_path, version, sha = sys.argv[1:5]
text = open(template_path, encoding="utf-8").read()
for marker, value in (("@@TSHOT_VERSION@@", version), ("@@TSHOT_SHA256@@", sha)):
    if text.count(marker) != 1:
        sys.exit(f"render-install 错误：模板里 {marker} 应恰好出现 1 次（实际 {text.count(marker)} 次）")
    text = text.replace(marker, value)
if "@@TSHOT_" in text:
    sys.exit("render-install 错误：生成物里仍有未替换的占位符")
open(out_path, "w", encoding="utf-8").write(text)
PY

# 自检：内嵌值与参数逐字节一致（防止模板改了变量名而替换没生效）
grep -qx "TSHOT_VERSION=\"${VERSION}\"" "$TMP_OUT" || die "生成物缺少内嵌版本号行（TSHOT_VERSION）"
grep -qx "TSHOT_SHA256=\"${SHA256_LOWER}\"" "$TMP_OUT" || die "生成物缺少内嵌 SHA-256 行（TSHOT_SHA256）"
bash -n "$TMP_OUT" || die "生成物 bash -n 语法检查失败"

chmod 755 "$TMP_OUT"
mv -f "$TMP_OUT" "$OUT"
echo "==> 已生成 install.sh：${OUT}（tShot ${VERSION}，sha256 ${SHA256_LOWER}）"
