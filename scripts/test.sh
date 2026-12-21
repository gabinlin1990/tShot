#!/bin/bash
# 单测：把纯几何源码 + 测试文件编成一个命令行程序跑断言。
# 不需要启动 App，也不需要屏幕录制权限。用法: bash scripts/test.sh
set -euo pipefail

cd "$(dirname "$0")/.."

OUT_DIR=".build-tests"
mkdir -p "$OUT_DIR"

echo "==> 编译测试 (swiftc)"
swiftc -O \
  tShot/SelectionGeometry.swift \
  tShot/CaptureGeometry.swift \
  tShot/AnnotationGeometry.swift \
  Tests/GeometryTests.swift \
  Tests/main.swift \
  -o "$OUT_DIR/geometry-tests"

echo "==> 运行测试"
"$OUT_DIR/geometry-tests"
