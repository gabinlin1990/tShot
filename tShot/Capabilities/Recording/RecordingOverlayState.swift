import Cocoa
import CoreGraphics
import Foundation

/// 合成一帧时用到的叠加内容快照（annotations / keystrokes / 摄像头画面）。
/// 纯数据集合，交给 `RecordingCompositor` 往视频帧上烧。
struct RecordingOverlaySnapshot {
    var annotations: [Annotation]
    var keystrokes: [KeystrokeEntry]
    var cameraFrame: CGImage?

    var hasContent: Bool {
        !annotations.isEmpty || !keystrokes.isEmpty || cameraFrame != nil
    }

    static let empty = RecordingOverlaySnapshot(annotations: [], keystrokes: [], cameraFrame: nil)
}

/// 录制中叠加层的线程安全状态柜：UI（主线程）往里写标注 / 按键 / 摄像头帧，
/// 采集写帧线程（frameQueue）读快照做合成。
/// 锁只包住很小的读 / 写，不会和抓屏回调抢太久。
final class RecordingOverlayState {
    private let lock = NSLock()
    private var annotations: [Annotation] = []
    private var keystrokes: [KeystrokeEntry] = []
    private var cameraFrame: CGImage?
    /// 标注 / 按键变化回调（锁外调用）：录屏 helper 模式下主进程用它把最新内容同步给子进程。
    /// 摄像头帧由 helper 自己采集，不触发回调（否则主进程空发会覆盖掉 helper 的画面）。
    private var changeHandler: (([Annotation], [KeystrokeEntry]) -> Void)?

    /// 标注 / 按键变化回调（设置 / 读取都过锁；回调本身在锁外调）
    var onChange: (([Annotation], [KeystrokeEntry]) -> Void)? {
        get {
            lock.lock()
            defer { lock.unlock() }
            return changeHandler
        }
        set {
            lock.lock()
            changeHandler = newValue
            lock.unlock()
        }
    }

    // MARK: - 实时标注

    /// 追加一条标注（坐标是选区局部点、y 向上）
    func addAnnotation(_ annotation: Annotation) {
        lock.lock()
        annotations.append(annotation)
        lock.unlock()
        notifyChange()
    }

    /// 撤销最后一条标注；没有可撤销的返回 false
    @discardableResult
    func undoLastAnnotation() -> Bool {
        lock.lock()
        guard !annotations.isEmpty else {
            lock.unlock()
            return false
        }
        annotations.removeLast()
        lock.unlock()
        notifyChange()
        return true
    }

    /// 清空全部标注
    func clearAnnotations() {
        lock.lock()
        let hadContent = !annotations.isEmpty
        annotations.removeAll()
        lock.unlock()
        if hadContent { notifyChange() }
    }

    var annotationCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return annotations.count
    }

    func annotationsSnapshot() -> [Annotation] {
        lock.lock()
        defer { lock.unlock() }
        return annotations
    }

    // MARK: - 键盘按键

    func addKeystroke(_ entry: KeystrokeEntry) {
        lock.lock()
        keystrokes.append(entry)
        // 只留最近 64 条，避免长录制无限增长
        if keystrokes.count > 64 {
            keystrokes.removeFirst(keystrokes.count - 64)
        }
        lock.unlock()
        notifyChange()
    }

    func clearKeystrokes() {
        lock.lock()
        let hadContent = !keystrokes.isEmpty
        keystrokes.removeAll()
        lock.unlock()
        if hadContent { notifyChange() }
    }

    /// 当前可见（未过期）按键，老的在前
    func visibleKeystrokes(now: Date) -> [KeystrokeEntry] {
        lock.lock()
        let entries = keystrokes
        lock.unlock()
        return KeystrokeFormatter.visibleEntries(entries, now: now)
    }

    // MARK: - 摄像头画中画

    func setCameraFrame(_ image: CGImage) {
        lock.lock()
        cameraFrame = image
        lock.unlock()
    }

    func clearCameraFrame() {
        lock.lock()
        cameraFrame = nil
        lock.unlock()
    }

    // MARK: - 合成用快照

    /// 一次性取出这一帧要画的内容（过期按键顺手在这里滤掉）
    func snapshot(now: Date) -> RecordingOverlaySnapshot {
        lock.lock()
        let annotations = self.annotations
        let visible = KeystrokeFormatter.visibleEntries(keystrokes, now: now)
        let camera = cameraFrame
        lock.unlock()
        return RecordingOverlaySnapshot(annotations: annotations, keystrokes: visible, cameraFrame: camera)
    }

    /// 重置全部（一次录制收尾后调用）
    func reset() {
        lock.lock()
        let hadContent = !annotations.isEmpty || !keystrokes.isEmpty
        annotations.removeAll()
        keystrokes.removeAll()
        cameraFrame = nil
        lock.unlock()
        if hadContent { notifyChange() }
    }

    // MARK: - 主进程 ↔ helper 同步

    /// 当前标注与按键（不含摄像头帧）：主进程随 start / overlay 命令发给 helper
    func exportedContent() -> (annotations: [Annotation], keystrokes: [KeystrokeEntry]) {
        lock.lock()
        defer { lock.unlock() }
        return (annotations, keystrokes)
    }

    /// 用主进程下发的标注 / 按键覆盖（helper 侧用）：摄像头帧是本进程采集的，保留不动；不触发 onChange
    func applyRemoteContent(annotations: [Annotation], keystrokes: [KeystrokeEntry]) {
        lock.lock()
        self.annotations = annotations
        self.keystrokes = keystrokes
        lock.unlock()
    }

    /// 锁外把最新标注 / 按键交给回调（没有设置回调时只取一次拷贝，很快）
    private func notifyChange() {
        lock.lock()
        let callback = changeHandler
        let annotations = self.annotations
        let keystrokes = self.keystrokes
        lock.unlock()
        callback?(annotations, keystrokes)
    }
}
