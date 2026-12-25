#!/bin/bash
# 自动滚动相关文件的单测覆盖率（Xcode test target + xccov）：
#   bash scripts/autoscroll-trace/coverage.sh [--result <xcode result bundle>]
# 走 xcodebuild 的 tShotTests（与命令行 test.sh 同一批断言，由 tShotHarnessTests 包装），
# 开 -enableCodeCoverage YES，然后用 xcrun xccov 只报自动滚动相关源码的行覆盖。
# 首次跑要编整个 app + test bundle（几分钟）。产物：build/coverage.xcresult 与 build/coverage.txt
set -euo pipefail
cd "$(dirname "$0")/../.."

RESULT="${1:-}"
if [ "$RESULT" = "--result" ]; then RESULT="${2:-}"; fi
OUT="${RESULT:-build/coverage.xcresult}"
[ -d "$OUT" ] || rm -rf "$OUT"

if [ ! -d "$OUT" ]; then
  DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild \
    -project tShot.xcodeproj -scheme tShot -destination 'platform=macOS' \
    -derivedDataPath build/dd-cov CODE_SIGNING_ALLOWED=NO \
    -enableCodeCoverage YES -resultBundlePath "$OUT" test > build/coverage-run.log 2>&1 \
    || { tail -30 build/coverage-run.log; exit 1; }
fi

DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcrun xccov view --report --json "$OUT" > build/coverage.json
python3 - build/coverage.json build/coverage.txt <<'PY'
import json, re, sys
data = json.load(open(sys.argv[1]))
targets = data.get("targets", [])
wanted = re.compile(r"(AutoScroll|CapturePacing|LongCaptureSession|ScrollStitch|BlockRegistration|BoundedFrameQueue|PixelBuffer|DHash|FrameChange|FixedBand)")
rows = []
for t in targets:
    for f in t.get("files", []):
        path = f.get("path", "")
        if wanted.search(path.split("/")[-1]) and path.endswith(".swift"):
            rows.append((path, f.get("lineCoverage", 0.0),
                         int(f.get("coveredLines", 0)), int(f.get("executableLines", 0))))
rows.sort(key=lambda r: r[1])
lines = [f"{cov*100:5.1f}%  {covd:>5}/{tot:<5}  {p}" for p, cov, covd, tot in rows]
text = "\n".join(lines) if lines else "没有匹配到文件（检查 xccov JSON 结构 / target 名）"
open(sys.argv[2], "w", encoding="utf-8").write(text + "\n")
print(text)
PY
