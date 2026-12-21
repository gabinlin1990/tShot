import Foundation

// 状态栏主图标可见性开关单测：默认隐藏、写入后读回一致、值变化才发通知
private var sbFailures = 0
private var sbChecks = 0

private func sbExpect(_ condition: Bool, _ message: String, line: Int = #line) {
    sbChecks += 1
    if !condition {
        sbFailures += 1
        print("  ✗ StatusBarVisibilityTests.swift:\(line)  \(message)")
    }
}

func runStatusBarVisibilityTests() -> Int {
    sbFailures = 0
    sbChecks = 0

    UserDefaults.standard.removeObject(forKey: StatusBarVisibility.defaultsKey)
    defer { UserDefaults.standard.removeObject(forKey: StatusBarVisibility.defaultsKey) }

    sbExpect(StatusBarVisibility.showsIcon == false, "没写过设置时默认隐藏")

    var notifications = 0
    let observer = NotificationCenter.default.addObserver(forName: StatusBarVisibility.didChangeNotification,
                                                           object: nil, queue: nil) { _ in notifications += 1 }
    defer { NotificationCenter.default.removeObserver(observer) }

    StatusBarVisibility.showsIcon = true
    sbExpect(StatusBarVisibility.showsIcon == true, "打开后读回 true")
    sbExpect(notifications == 1, "false → true 发一次通知")

    StatusBarVisibility.showsIcon = true
    sbExpect(notifications == 1, "值没变不重复发通知")

    StatusBarVisibility.showsIcon = false
    sbExpect(StatusBarVisibility.showsIcon == false, "关掉后读回 false")
    sbExpect(notifications == 2, "true → false 再发一次通知")

    sbExpect(StatusBarVisibility.defaultsKey == "tShot.statusBar.showIcon", "UserDefaults 键名固定")

    if sbFailures == 0 {
        print("✅ StatusBarVisibility \(sbChecks) 项断言全部通过")
    } else {
        print("❌ StatusBarVisibility \(sbFailures)/\(sbChecks) 项断言失败")
    }
    return sbFailures
}
