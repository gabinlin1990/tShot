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

    // MARK: - 实时标注

    /// 追加一条标注（坐标是选区局部点、y 向上）
    func addAnnotation(_ annotation: Annotation) {
        lock.lock()
        annotations.append(annotation)
        lock.unlock()
    }

    /// 撤销最后一条标注；没有可撤销的返回 false
    @discardableResult
    func undoLastAnnotation() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !annotations.isEmpty else { return false }
        annotations.removeLast()
        return true
    }

    /// 清空全部标注
    func clearAnnotations() {
        lock.lock()
        annotations.removeAll()
        lock.unlock()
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
    }

    func clearKeystrokes() {
        lock.lock()
        keystrokes.removeAll()
        lock.unlock()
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
        annotations.removeAll()
        keystrokes.removeAll()
        cameraFrame = nil
        lock.unlock()
    }
}
