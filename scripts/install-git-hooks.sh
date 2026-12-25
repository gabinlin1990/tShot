#!/bin/bash
# 一键启用仓库自带的 git hooks（pre-push 自动跑 scripts/ci-local.sh）
set -euo pipefail
cd "$(dirname "$0")/.."
git config core.hooksPath .githooks
echo "已启用 .githooks（pre-push 会跑 scripts/ci-local.sh）"
