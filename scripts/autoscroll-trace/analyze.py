#!/usr/bin/env python3
"""把 tShot 的自动滚动遥测和标定台的 scrollY 真值合起来算闭环参数。

用法:
    python3 scripts/autoscroll-trace/analyze.py \
        --trace ~/Library/Containers/io.github.gabinlin1990.tshot/Data/tmp/autoscroll-trace.jsonl \
        --scroll /tmp/autoscroll-lab/scroll.jsonl [--table] [--out report.md]
"""
import argparse
import json
import os
import statistics as st
import sys


def load_jsonl(path):
    rows = []
    with open(path, "r", encoding="utf-8") as f:
        for line in f:
            line = line.strip()
            if not line:
                continue
            try:
                rows.append(json.loads(line))
            except json.JSONDecodeError:
                continue
    return rows


def pct(xs, p):
    if not xs:
        return float("nan")
    xs = sorted(xs)
    if len(xs) == 1:
        return xs[0]
    k = (len(xs) - 1) * p
    lo = int(k)
    hi = min(lo + 1, len(xs) - 1)
    return xs[lo] + (xs[hi] - xs[lo]) * (k - lo)


def fmt(x, nd=1):
    if x != x:  # NaN
        return "n/a"
    return f"{x:.{nd}f}"


def load_scroll_truth(path):
    """→ (events[(t_ms, y)], metas[dict])"""
    events, metas = [], []
    if not path or not os.path.exists(path):
        return events, metas
    for row in load_jsonl(path):
        kind = row.get("kind")
        payload = row.get("payload") or {}
        if kind == "scroll":
            for ev in payload.get("events", []):
                if isinstance(ev, list) and len(ev) >= 2:
                    events.append((float(ev[0]), float(ev[1])))
        elif kind == "meta":
            metas.append(payload)
    events.sort(key=lambda e: e[0])
    return events, metas


def y_at(events, t_ms, before=False):
    """最后一个 t <= t_ms（before=True 用严格 <）的 scrollY；没有就 None"""
    if not events:
        return None
    lo, hi = 0, len(events)
    while lo < hi:
        mid = (lo + hi) // 2
        if events[mid][0] < t_ms if before else events[mid][0] <= t_ms:
            lo = mid + 1
        else:
            hi = mid
    if lo == 0:
        return None
    return events[lo - 1][1]


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--trace", required=True)
    ap.add_argument("--scroll", default="")
    ap.add_argument("--table", action="store_true", help="逐拍打印明细")
    ap.add_argument("--out", default="")
    ap.add_argument("--world-out", default="", help="把拟合出的世界参数写成 JSON（供 TSHOT_WORLD_JSON 回灌闭环仿真）")
    args = ap.parse_args()

    rows = load_jsonl(os.path.expanduser(args.trace))
    if not rows:
        print(f"没读到 trace：{args.trace}", file=sys.stderr)
        sys.exit(1)

    events, metas = load_scroll_truth(args.scroll)
    out = []
    W = out.append

    starts = [r for r in rows if r.get("ev") == "start"]
    stops = [r for r in rows if r.get("ev") == "stop"]
    ticks = sorted([r for r in rows if r.get("ev") == "tick"], key=lambda r: r.get("seq", 0))
    syncs = sorted([r for r in rows if r.get("ev") == "sync"], key=lambda r: r.get("seq", 0))
    frames = sorted([r for r in rows if r.get("ev") == "frame"], key=lambda r: r.get("seq", 0))
    if not ticks:
        print("trace 里没有 tick 事件（自动滚动没跑起来？）", file=sys.stderr)
        sys.exit(1)

    start = starts[0] if starts else ticks[0]
    t0 = start["t"]
    stop = stops[0] if stops else None
    sel_w = start.get("selW", 0.0)
    sel_h = start.get("selH", 0.0)
    scale = start.get("scale", 1.0)

    W("# 自动滚动闭环遥测报告\n")
    W(f"- 选区（点）：{sel_w:.0f} × {sel_h:.0f}，屏缩放 {scale:.1f}x → 选区像素高 {sel_h * scale:.0f}")
    W(f"- trace 事件：start {len(starts)} / tick {len(ticks)} / sync {len(syncs)} / frame {len(frames)} / stop {len(stops)}")
    if stop:
        W(f"- 停止原因：{stop.get('reason')}")
    if ticks:
        W(f"- 滚动会话时长：{(ticks[-1]['t'] - t0)/1000:.2f} s（tick {len(ticks)} 拍）")
    if metas:
        m = metas[0]
        W(f"- 标定台页面：视口 {m.get('innerHeight')}px，文档 {m.get('scrollHeight')}px，dpr {m.get('dpr')}，smooth={m.get('smooth')}")
        W(f"- 页面 scrollY 采样：{len(events)} 条（{events[0][0]:.0f} → {events[-1][0]:.0f} ms）" if events else "- 标定台：无 scrollY 数据")
    W("")

    # ---------- 1) 每拍节拍 ----------
    gaps, jitter = [], []
    for i in range(len(ticks) - 1):
        gap = ticks[i + 1]["t"] - ticks[i]["t"]
        gaps.append(gap)
        planned = ticks[i].get("afterMs")
        if planned:
            jitter.append(gap - planned)
    W("## 1) 节拍与调度\n")
    W(f"- 实际 tick 间隔 ms：中位 {fmt(st.median(gaps))}，p90 {fmt(pct(gaps, 0.9))}，最大 {fmt(max(gaps) if gaps else float('nan'))}")
    if jitter:
        W(f"- 相对排期的偏差 ms：中位 {fmt(st.median(jitter))}，p90 {fmt(pct(jitter, 0.9))}，最大 {fmt(max(jitter))}")
    W("")

    # ---------- 2) 真值：每拍发出多少行 → 页面实际滚了多少 ----------
    scroll_ticks = [t for t in ticks if t.get("act") == "scroll"]
    waits = [t for t in ticks if t.get("act") == "wait"]
    W("## 2) 发出的滚动量 vs 页面真实 scrollY（标定台真值）\n")
    pairs = []  # (lines_emitted_at_tick, actual_y_delta_in_that_beat)
    if events:
        for idx, tick in enumerate(ticks):
            if tick.get("act") != "scroll":
                continue
            t_next = ticks[idx + 1]["t"] if idx + 1 < len(ticks) else tick["t"] + (tick.get("afterMs") or 70)
            y0 = y_at(events, tick["t"])
            y1 = y_at(events, t_next, before=True)
            if y0 is None or y1 is None:
                continue
            pairs.append((float(tick.get("actLines", 0)), y1 - y0))
        if pairs:
            xs = [p[0] for p in pairs]
            ys = [p[1] for p in pairs]
            k = sum(x * y for x, y in pairs) / max(1e-9, sum(x * x for x in xs))
            resid = [y - k * x for x, y in pairs]
            W(f"- 有效滚动拍数：{len(pairs)}（wait 拍 {len(waits)}）")
            W(f"- 拟合：页面滚动 px ≈ **{k:.2f} px / 行**（最小二乘过原点，残差 σ={fmt(st.pstdev(resid))} px）")
            W(f"- 每拍真实位移 px：中位 {fmt(st.median(ys))}，p10 {fmt(pct(ys, 0.1))}，p90 {fmt(pct(ys, 0.9))}")
            W(f"- 每拍实际位移占选区高：中位 {fmt(st.median(ys) / max(1.0, sel_h) * 100)}%，p90 {fmt(pct(ys, 0.9) / max(1.0, sel_h) * 100)}%（目标 ≈ 25%）")
            zero = sum(1 for y in ys if abs(y) < 0.5)
            W(f"- 发了没动的拍数：{zero} / {len(ys)}")
            # 每行折合多少 pt（CSS px ≈ pt，浏览器 100% 缩放时）
            if k > 0:
                W(f"- 按 {k:.2f} px/行 折算：每拍发 {st.median(xs):.0f} 行 ≈ {st.median(xs)*k:.0f} pt；"
                  f"目标 1/4 选区高 {sel_h/4:.0f} pt ≈ **{sel_h/4/k:.1f} 行**")
                W(f"- 当前基准 baseLines={start.get('baseLines')} 行 ≈ {start.get('baseLines', 0)*k:.0f} pt "
                  f"= 选区高的 {start.get('baseLines', 0)*k/max(1.0, sel_h)*100:.1f}%")
        else:
            W("- 没有能和 scrollY 对齐的滚动拍（检查标定台页面是否在前台/选区是否盖住页面）")
    else:
        W("- 没提供 --scroll 真值文件，跳过（只算 trace 内部时间关系）")
    W("")

    # ---------- 3) 画布增长（配准实测位移） ----------
    appended = [f for f in frames if f.get("result") == "appended"]
    failed = [f for f in frames if f.get("result") == "failed"]
    new_lines = [f.get("newLines", 0) for f in appended]
    W("## 3) 画布增长（拼接实测）\n")
    if new_lines:
        W(f"- 拼上帧数：{len(appended)}，失败帧数：{len(failed)}")
        W(f"- 每帧拼入 newLines：中位 {fmt(st.median(new_lines))}，均值 {fmt(st.mean(new_lines))}，p90 {fmt(pct(new_lines, 0.9))}，最大 {max(new_lines)}")
        W(f"- 画布总增长：{sum(new_lines)} px（高度 {start.get('selH', 0)*scale:.0f} → 末帧 canvasH {appended[-1].get('canvasH')}）")
    else:
        W("- 没有 appended 帧")
    W("")

    # ---------- 4) 反馈滞后：帧拼上 → 到 plan 第一拍看见 ----------
    W("## 4) 反馈滞后（帧拼入画布 → 计划第一次在 fbCanvasH 里看见）\n")
    lags_ms, lags_beats = [], []
    for fr in appended:
        ch = fr.get("canvasH")
        if ch is None:
            continue
        first_tick_after = None
        for tick in ticks:
            if tick["t"] < fr["t"]:
                continue
            if first_tick_after is None:
                first_tick_after = tick
            if tick.get("fbCanvasH", -1) >= ch:
                lags_ms.append(tick["t"] - fr["t"])
                # 从「帧之后的第一拍」到「看见它的那一拍」隔了几拍
                base_idx = ticks.index(first_tick_after)
                lags_beats.append(ticks.index(tick) - base_idx)
                break
    if lags_ms:
        W(f"- 样本 {len(lags_ms)}：滞后 ms 中位 {fmt(st.median(lags_ms))}，p90 {fmt(pct(lags_ms, 0.9))}，最大 {fmt(max(lags_ms))}")
        W(f"- 滞后拍数：中位 {fmt(st.median(lags_beats))} 拍，p90 {fmt(pct(lags_beats, 0.9))} 拍，最大 {max(lags_beats)} 拍")
    else:
        W("- 无法计算（没有画布增长的样本）")
    W("")

    # ---------- 5) 失败 / 步长回落 ----------
    halves = 0
    prev_lines = None
    for tick in ticks:
        lb = tick.get("linesBefore")
        la = tick.get("linesAfter")
        if lb is not None and la is not None and la < lb:
            halves += 1
        prev_lines = la
    W("## 5) 步长调节\n")
    lines_seq = [t.get("linesAfter") for t in ticks if t.get("linesAfter") is not None]
    if lines_seq:
        W(f"- 步长：起 {lines_seq[0]} 行 → 末 {lines_seq[-1]} 行；最小 {min(lines_seq)}，最大 {max(lines_seq)}；回落次数 {halves}")
        W(f"- 失败拍（act=wait 且 fbFailures>0）：{sum(1 for t in ticks if t.get('act') == 'wait' and t.get('fbFailures', 0) > 0)}")
    W("")

    # ---------- 6) 导出世界参数（回灌闭环仿真用）----------
    world = {
        "viewportHeightPx": int(round(sel_h * scale)) if sel_h else 0,
        "documentHeightPx": int(max([r.get("fbCanvasH", 0) for r in ticks] + [0])),
        "feedbackLagMs": st.median(lags_ms) if lags_ms else 0.0,
        "stopReason": str(stop.get("reason")) if stop else "",
        "source": "tShot autoscroll trace",
    }
    if events and pairs:
        xs = [p[0] for p in pairs]
        ys = [p[1] for p in pairs]
        world["pixelsPerLine"] = round(sum(x * y for x, y in pairs) / max(1e-9, sum(x * x for x in xs)), 2)
    if args.world_out:
        os.makedirs(os.path.dirname(os.path.abspath(args.world_out)) or ".", exist_ok=True)
        with open(args.world_out, "w", encoding="utf-8") as f:
            json.dump(world, f, ensure_ascii=False, indent=2, sort_keys=True)
        print(f"世界参数已写入：{args.world_out}", file=sys.stderr)

    if args.table:
        W("## 逐拍明细\n")
        W("| # | t(ms) | act | lines | afterMs | Δt(ms) | fbFailures | fbCanvasH | fb_newLines | 页面Δy |")
        W("|---|---|---|---|---|---|---|---|---|---|")
        for i, tick in enumerate(ticks):
            dt = ticks[i + 1]["t"] - tick["t"] if i + 1 < len(ticks) else 0
            dy = ""
            if events:
                y0 = y_at(events, tick["t"])
                y1 = y_at(events, ticks[i + 1]["t"], before=True) if i + 1 < len(ticks) else None
                if y0 is not None and y1 is not None:
                    dy = f"{y1 - y0:+.0f}"
            W(f"| {i} | {tick['t'] - t0:.0f} | {tick.get('act')} | {tick.get('actLines', '-')} | "
              f"{fmt(tick.get('afterMs', float('nan')), 0)} | {dt:.0f} | {tick.get('fbFailures')} | "
              f"{tick.get('fbCanvasH')} | {tick.get('newLines', '')} | {dy} |")
        W("")

    text = "\n".join(out)
    print(text)
    if args.out:
        with open(args.out, "w", encoding="utf-8") as f:
            f.write(text + "\n")
        print(f"\n报告已写入：{args.out}", file=sys.stderr)


if __name__ == "__main__":
    main()
