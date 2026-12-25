#!/usr/bin/env python3
"""轻量变异抽查：对自动滚动的关键判断做几处小改动，确认测试会变红（不是「假绿」断言）。

用法（在仓库根目录）：
    python3 scripts/autoscroll-trace/mutation_check.py [--only N] [--work /tmp/tshot-mutation]
每个变异：把源码拷到临时目录 → 改一行 → 跑 `bash scripts/test.sh` → 期望 exit != 0。
不通过（测试仍然全绿）= 变异“存活”，说明对应断言没咬住它，要补断言。
耗时：每个变异一整轮编译 + 测试（约 2–3 分钟），默认只跑前 4 个；CI 不必常态跑。
"""
import argparse
import os
import shutil
import subprocess
import sys

# (文件, 原文, 改成, 说明)
MUTATIONS = [
    ("tShot/Domain/AutoScrollPlan.swift",
     "if feedback.isAtLimit { return .stop(.reachedLimit) }",
     "if feedback.isAtLimit { return .stop(.alignmentRisk) }",
     "到上限的停止原因改错"),
    ("tShot/Domain/AutoScrollPlan.swift",
     "lines = policy.clampLines(lines / 2)",
     "lines = policy.clampLines(lines)",
     "失败后步长不再减半"),
    ("tShot/Domain/AutoScrollPlan.swift",
     "if probedFailureCount != feedback.consecutiveFailures {",
     "if true {",
     "同一失败数恢复成每拍都试探滚动（旧 bug）"),
    ("tShot/Domain/AutoScrollPlan.swift",
     "if feedback.hasAlignmentRisk { return .stop(.alignmentRisk) }",
     "if feedback.hasAlignmentRisk { return .stop(.reachedLimit) }",
     "对齐歧义不停止（换原因）"),
    ("tShot/Flows/LongCaptureController.swift",
     "let ticker = AutoScrollTicker()",
     "let ticker = AutoScrollTicker() // mutated: no-op",
     "占位注释变异（不改变语义 → 应当「存活」，用来量噪声；脚本会照实报存活）"),
]


def run(only=None):
    root = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
    ap = argparse.ArgumentParser()
    ap.add_argument("--only", type=int, default=0, help="只跑第 N 个（1 起）")
    ap.add_argument("--work", default="/tmp/tshot-mutation")
    args = ap.parse_args()
    work = args.work
    survivors = 0
    ran = 0
    for idx, (rel, old, new, desc) in enumerate(MUTATIONS, 1):
        if args.only and idx != args.only:
            continue
        if not os.path.exists(os.path.join(root, rel)):
            print(f"[{idx}] 跳过（找不到 {rel}）")
            continue
        if os.path.exists(work):
            shutil.rmtree(work)
        subprocess.run(["rsync", "-a", "--exclude", "build", "--exclude", ".git",
                        "--exclude", ".alma-snapshots", root + "/", work + "/"], check=True)
        path = os.path.join(work, rel)
        src = open(path, encoding="utf-8").read()
        if old not in src:
            print(f"[{idx}] 跳过（原文不在：{desc}）")
            continue
        open(path, "w", encoding="utf-8").write(src.replace(old, new, 1))
        p = subprocess.run(["bash", "scripts/test.sh"], cwd=work,
                           stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
        ran += 1
        killed = p.returncode != 0
        if not killed:
            survivors += 1
        print(f"[{idx}] {'✅ 被测试杀死' if killed else '⚠️ 存活'}：{desc}（exit={p.returncode}）")
    if ran == 0:
        print("没有可跑的变异")
        return 1
    print(f"\n完成：{ran} 个变异，{survivors} 个存活（存活 = 断言没咬住，需要补断言）")
    return 0 if survivors == 0 else 2


if __name__ == "__main__":
    sys.exit(run())
