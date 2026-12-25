import Foundation

private let tb = TestBed("StatusBarVisibilityTests.swift")

// 状态栏主图标可见性开关单测：默认隐藏、写入后读回一致、值变化才发通知

func runStatusBarVisibilityTests() -> Int {
    tb.failures = 0
    tb.checks = 0

    UserDefaults.standard.removeObject(forKey: StatusBarVisibility.defaultsKey)
    defer { UserDefaults.standard.removeObject(forKey: StatusBarVisibility.defaultsKey) }

    tb.expect(StatusBarVisibility.showsIcon == false, "没写过设置时默认隐藏")

    var notifications = 0
    let observer = NotificationCenter.default.addObserver(forName: StatusBarVisibility.didChangeNotification,
                                                           object: nil, queue: nil) { _ in notifications += 1 }
    defer { NotificationCenter.default.removeObserver(observer) }

    StatusBarVisibility.showsIcon = true
    tb.expect(StatusBarVisibility.showsIcon == true, "打开后读回 true")
    tb.expect(notifications == 1, "false → true 发一次通知")

    StatusBarVisibility.showsIcon = true
    tb.expect(notifications == 1, "值没变不重复发通知")

    StatusBarVisibility.showsIcon = false
    tb.expect(StatusBarVisibility.showsIcon == false, "关掉后读回 false")
    tb.expect(notifications == 2, "true → false 再发一次通知")

    tb.expect(StatusBarVisibility.defaultsKey == "tShot.statusBar.showIcon", "UserDefaults 键名固定")
    tb.expect(!StatusBarVisibility.checkboxTitle().isEmpty, "菜单栏图标开关文案非空（设置与首次引导共用）")

    if tb.failures == 0 {
        print("✅ StatusBarVisibility \(tb.checks) 项断言全部通过")
    } else {
        print("❌ StatusBarVisibility \(tb.failures)/\(tb.checks) 项断言失败")
    }
    return tb.failures
}
