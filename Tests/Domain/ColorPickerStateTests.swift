import Foundation
import CoreGraphics

private let tb = TestBed("ColorPickerStateTests.swift")

// 色盘 HSV 取值（ColorPickerState）单测：默认值 / 拖色轮 / 拖明度条 / HSV→RGB /
// 按通道步进 / 从 h/s/v 填入 / 值语义。换算本身的期望值都直接对 AnnotationGeometry 求，保证与重构前逐条一致。

/// 跑色盘 HSV 状态单测，返回失败断言数（0 = 全过）
func runColorPickerStateTests() -> Int {
    tb.failures = 0
    tb.checks = 0

    // 默认值：红、饱和 85%、明度 100%（= 重构前 SelectionView 三个字段的初值）
    var picker = ColorPickerState()
    tb.expectClose(picker.hue, 0, "默认色相 = 0")
    tb.expectClose(picker.saturation, 0.85, "默认饱和度 = 0.85")
    tb.expectClose(picker.value, 1, "默认明度 = 1")
    tb.expectEqual(ColorPickerState(), picker, "默认构造出来的两份相等（Equatable）")

    // 从已算好的 h/s/v 填入（openPicker 用）：三个字段一起换掉
    picker.set(hue: 0.5, saturation: 0.25, value: 0.75)
    tb.expectClose(picker.hue, 0.5, "填入后色相 = 0.5")
    tb.expectClose(picker.saturation, 0.25, "填入后饱和度 = 0.25")
    tb.expectClose(picker.value, 0.75, "填入后明度 = 0.75")
    tb.expectEqual(picker, ColorPickerState(hue: 0.5, saturation: 0.25, value: 0.75), "填入结果 = 逐字段构造")

    // 拖色轮：右 / 上 / 左 / 下 / 圆内半半径 / 圆心 / 圆外
    let center = CGPoint(x: 460, y: 358)
    let radius: CGFloat = 50

    var wheel = ColorPickerState()
    wheel.dragWheel(to: CGPoint(x: 510, y: 358), center: center, radius: radius)
    tb.expectClose(wheel.hue, 0, "圆盘右边 → 色相 0")
    tb.expectClose(wheel.saturation, 1, "圆盘右边（圆周）→ 饱和 1")

    wheel.dragWheel(to: CGPoint(x: 460, y: 408), center: center, radius: radius)
    tb.expectClose(wheel.hue, 0.25, "圆盘上边 → 色相 0.25")
    tb.expectClose(wheel.saturation, 1, "圆盘上边（圆周）→ 饱和 1")

    wheel.dragWheel(to: CGPoint(x: 410, y: 358), center: center, radius: radius)
    tb.expectClose(wheel.hue, 0.5, "圆盘左边 → 色相 0.5")
    tb.expectClose(wheel.saturation, 1, "圆盘左边（圆周）→ 饱和 1")

    wheel.dragWheel(to: CGPoint(x: 460, y: 308), center: center, radius: radius)
    tb.expectClose(wheel.hue, 0.75, "圆盘下边 → 色相 0.75")
    tb.expectClose(wheel.saturation, 1, "圆盘下边（圆周）→ 饱和 1")

    wheel.dragWheel(to: CGPoint(x: 435, y: 358), center: center, radius: radius)
    tb.expectClose(wheel.hue, 0.5, "圆内半半径 → 色相 0.5")
    tb.expectClose(wheel.saturation, 0.5, "圆内半半径 → 饱和 0.5")

    wheel.dragWheel(to: center, center: center, radius: radius)
    tb.expectClose(wheel.saturation, 0, "圆心 → 饱和 0")

    wheel.dragWheel(to: CGPoint(x: 610, y: 358), center: center, radius: radius)
    tb.expectClose(wheel.hue, 0, "圆外仍按角度 → 色相 0")
    tb.expectClose(wheel.saturation, 1, "圆外饱和度被夹到 1")

    // 拖色轮只动色相 / 饱和度，明度不跟着变
    var fixedValue = ColorPickerState(hue: 0, saturation: 0, value: 0.4)
    fixedValue.dragWheel(to: CGPoint(x: 460, y: 408), center: center, radius: radius)
    tb.expectClose(fixedValue.value, 0.4, "拖色轮不动明度")
    tb.expectClose(fixedValue.hue, 0.25, "拖色轮改了色相")

    // 与 AnnotationGeometry.hueSaturation 的期望逐点一致（换算本身没换一套）
    for point in [CGPoint(x: 510, y: 358), CGPoint(x: 460, y: 408), CGPoint(x: 410, y: 358),
                  CGPoint(x: 460, y: 308), CGPoint(x: 435, y: 358), center, CGPoint(x: 610, y: 358),
                  CGPoint(x: 470, y: 390)] {
        let expected = AnnotationGeometry.hueSaturation(inWheelAt: point, center: center, radius: radius)
        var state = ColorPickerState()
        state.dragWheel(to: point, center: center, radius: radius)
        tb.expectClose(state.hue, expected.hue, "点 \(point) 色相与 hueSaturation 一致")
        tb.expectClose(state.saturation, expected.saturation, "点 \(point) 饱和度与 hueSaturation 一致")
    }

    // 拖明度条：底 0 / 中 0.5 / 顶 1 / 上下越界夹紧 / 零高度
    let bar = CGRect(x: 520, y: 308, width: 14, height: 100)
    var valueBar = ColorPickerState(hue: 0.3, saturation: 0.6, value: 0.5)

    valueBar.dragValueBar(to: CGPoint(x: 527, y: 308), in: bar)
    tb.expectClose(valueBar.value, 0, "条底 → 明度 0")
    valueBar.dragValueBar(to: CGPoint(x: 527, y: 358), in: bar)
    tb.expectClose(valueBar.value, 0.5, "条中 → 明度 0.5")
    valueBar.dragValueBar(to: CGPoint(x: 527, y: 408), in: bar)
    tb.expectClose(valueBar.value, 1, "条顶 → 明度 1")
    valueBar.dragValueBar(to: CGPoint(x: 527, y: 500), in: bar)
    tb.expectClose(valueBar.value, 1, "超出上方 → 夹到 1")
    valueBar.dragValueBar(to: CGPoint(x: 527, y: 0), in: bar)
    tb.expectClose(valueBar.value, 0, "超出下方 → 夹到 0")
    valueBar.dragValueBar(to: CGPoint(x: 527, y: 50), in: .zero)
    tb.expectClose(valueBar.value, 0, "零高度 → 0")

    // 拖明度条只动明度，色相 / 饱和度不跟着变
    var valueOnly = ColorPickerState(hue: 0.3, saturation: 0.6, value: 0.5)
    valueOnly.dragValueBar(to: CGPoint(x: 527, y: 408), in: bar)
    tb.expectClose(valueOnly.hue, 0.3, "拖明度条不动色相")
    tb.expectClose(valueOnly.saturation, 0.6, "拖明度条不动饱和度")

    // HSV → RGB：红 / 绿 / 蓝 / 橙 / 白 / 黑 / 灰 / 色相绕一圈
    let red = ColorPickerState(hue: 0, saturation: 1, value: 1).rgb
    tb.expectClose(red.r, 1, "红 r"); tb.expectClose(red.g, 0, "红 g"); tb.expectClose(red.b, 0, "红 b")
    let green = ColorPickerState(hue: 1.0 / 3, saturation: 1, value: 1).rgb
    tb.expectClose(green.r, 0, "绿 r"); tb.expectClose(green.g, 1, "绿 g"); tb.expectClose(green.b, 0, "绿 b")
    let blue = ColorPickerState(hue: 2.0 / 3, saturation: 1, value: 1).rgb
    tb.expectClose(blue.r, 0, "蓝 r"); tb.expectClose(blue.g, 0, "蓝 g"); tb.expectClose(blue.b, 1, "蓝 b")
    let orange = ColorPickerState(hue: 1.0 / 12, saturation: 1, value: 1).rgb
    tb.expectClose(orange.r, 1, "橙 r"); tb.expectClose(orange.g, 0.5, "橙 g"); tb.expectClose(orange.b, 0, "橙 b")
    let white = ColorPickerState(hue: 0.42, saturation: 0, value: 1).rgb
    tb.expectClose(white.r, 1, "白 r"); tb.expectClose(white.g, 1, "白 g"); tb.expectClose(white.b, 1, "白 b")
    let black = ColorPickerState(hue: 0.42, saturation: 1, value: 0).rgb
    tb.expectClose(black.r, 0, "黑 r"); tb.expectClose(black.g, 0, "黑 g"); tb.expectClose(black.b, 0, "黑 b")
    let gray = ColorPickerState(hue: 0.42, saturation: 0, value: 0.5).rgb
    tb.expectClose(gray.r, 0.5, "灰 r"); tb.expectClose(gray.g, 0.5, "灰 g"); tb.expectClose(gray.b, 0.5, "灰 b")
    let wrapped = ColorPickerState(hue: 1.0, saturation: 1, value: 1).rgb
    tb.expectClose(wrapped.r, 1, "色相 1.0 绕回红 r")
    tb.expectClose(wrapped.g, 0, "色相 1.0 绕回红 g")
    tb.expectClose(wrapped.b, 0, "色相 1.0 绕回红 b")

    // rgb 输出与 AnnotationGeometry.rgbFromHSV 逐点一致（没另写一套换算）
    for state in [ColorPickerState(),
                  ColorPickerState(hue: 0.17, saturation: 0.63, value: 0.42),
                  ColorPickerState(hue: 0.95, saturation: 0.1, value: 0.9),
                  ColorPickerState(hue: 0.5, saturation: 1, value: 0.5)] {
        let expected = AnnotationGeometry.rgbFromHSV(h: state.hue, s: state.saturation, v: state.value)
        let actual = state.rgb
        tb.expectClose(actual.r, expected.r, "rgb r 与 rgbFromHSV 一致")
        tb.expectClose(actual.g, expected.g, "rgb g 与 rgbFromHSV 一致")
        tb.expectClose(actual.b, expected.b, "rgb b 与 rgbFromHSV 一致")
    }

    // 按通道步进一档：hue 只动色相、saturation 只动饱和度、brightness 只动明度
    // （沿用 AccessibilityItems.steppedChannelValue：一档 5%，夹在 0...1，按 0.01 取整）
    var stepped = ColorPickerState(hue: 0.2, saturation: 0.5, value: 0.7)
    stepped.step(.hue, bySteps: 1)
    tb.expectClose(stepped.hue, 0.25, "色相 +1 档 → +5%")
    tb.expectClose(stepped.saturation, 0.5, "色相步进不动饱和度")
    tb.expectClose(stepped.value, 0.7, "色相步进不动明度")

    stepped.step(.hue, bySteps: -1)
    tb.expectClose(stepped.hue, 0.2, "色相 -1 档 → 回到原值")

    stepped.step(.saturation, bySteps: 1)
    tb.expectClose(stepped.saturation, 0.55, "饱和度 +1 档 → +5%")
    tb.expectClose(stepped.hue, 0.2, "饱和度步进不动色相")
    tb.expectClose(stepped.value, 0.7, "饱和度步进不动明度")

    stepped.step(.brightness, bySteps: -1)
    tb.expectClose(stepped.value, 0.65, "明度 -1 档 → -5%")
    tb.expectClose(stepped.hue, 0.2, "明度步进不动色相")
    tb.expectClose(stepped.saturation, 0.55, "明度步进不动饱和度")

    // 步进结果与 AccessibilityItems.steppedChannelValue 的语义逐条一致（取整 + 夹取都不另写一套）
    let roundTrip: [(PickerChannel, CGFloat, Int)] = [
        (.hue, 0.333, 1), (.hue, 0.333, -1), (.saturation, 0.85, 1), (.brightness, 1, 1),
        (.brightness, 0, -1), (.saturation, 0.02, -1), (.hue, 0.98, 1), (.brightness, 1.03, -1)
    ]
    for (channel, start, steps) in roundTrip {
        var state = ColorPickerState(hue: start, saturation: start, value: start)
        state.step(channel, bySteps: steps)
        let expected = AccessibilityItems.steppedChannelValue(current: start, steps: steps)
        switch channel {
        case .hue: tb.expectClose(state.hue, expected, "通道 hue 步进与 steppedChannelValue 一致")
        case .saturation: tb.expectClose(state.saturation, expected, "通道 saturation 步进与 steppedChannelValue 一致")
        case .brightness: tb.expectClose(state.value, expected, "通道 brightness 步进与 steppedChannelValue 一致")
        }
    }

    // 边界：已经顶到 1 再往上、已经到 0 再往下 —— 都夹在 0...1 不回绕
    var top = ColorPickerState(hue: 1, saturation: 1, value: 1)
    top.step(.hue, bySteps: 1)
    top.step(.saturation, bySteps: 3)
    top.step(.brightness, bySteps: 1)
    tb.expectClose(top.hue, 1, "色相顶到 1 后不再超")
    tb.expectClose(top.saturation, 1, "饱和度顶到 1 后不再超")
    tb.expectClose(top.value, 1, "明度顶到 1 后不再超")

    var bottom = ColorPickerState(hue: 0, saturation: 0, value: 0)
    bottom.step(.hue, bySteps: -1)
    bottom.step(.saturation, bySteps: -2)
    bottom.step(.brightness, bySteps: -1)
    tb.expectClose(bottom.hue, 0, "色相到 0 后不再低于 0（不回绕到 0.95）")
    tb.expectClose(bottom.saturation, 0, "饱和度到 0 后不再低于 0")
    tb.expectClose(bottom.value, 0, "明度到 0 后不再低于 0")

    // 步进按 0.01 取整（0.333 + 0.05 = 0.383 → 0.38）
    var rounding = ColorPickerState(hue: 0.333, saturation: 0.333, value: 0.333)
    rounding.step(.hue, bySteps: 1)
    tb.expectClose(rounding.hue, 0.38, "步进结果按 0.01 取整")

    // 值语义：拷一份互不影响（每个视图各持一份自己的色盘取值）
    let original = ColorPickerState(hue: 0.1, saturation: 0.2, value: 0.3)
    var copy = original
    copy.dragWheel(to: CGPoint(x: 460, y: 408), center: center, radius: radius)
    copy.dragValueBar(to: CGPoint(x: 527, y: 308), in: bar)
    copy.step(.saturation, bySteps: 1)
    tb.expectClose(original.hue, 0.1, "拷贝改动不影响原件色相")
    tb.expectClose(original.saturation, 0.2, "拷贝改动不影响原件饱和度")
    tb.expectClose(original.value, 0.3, "拷贝改动不影响原件明度")
    tb.expect(original != copy, "拷贝改完与原值不等")

    // 整圈拖色轮：明度保持默认 1（拖色轮不会顺手把明度清掉）
    var wholeCircle = ColorPickerState()
    for step in 0..<8 {
        let angle = CGFloat(step) / 8 * 2 * .pi
        wholeCircle.dragWheel(to: CGPoint(x: center.x + cos(angle) * radius,
                                          y: center.y + sin(angle) * radius),
                              center: center, radius: radius)
        tb.expectClose(wholeCircle.value, 1, "绕圈拖色轮第 \(step) 步明度保持 1")
    }

    if tb.failures == 0 {
        print("✅ ColorPickerState \(tb.checks) 项断言全部通过")
    } else {
        print("❌ ColorPickerState \(tb.failures)/\(tb.checks) 项断言失败")
    }
    return tb.failures
}
