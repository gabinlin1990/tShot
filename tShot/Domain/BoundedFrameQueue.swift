import Foundation

/// 有界 FIFO 帧队列（纯逻辑，可单测）：长截图把「抓帧」和「配准」解耦后，
/// 抓帧循环按节奏往里投，workQueue 上配准完一帧取一帧。
///
/// 满了不覆盖也不丢旧帧：`enqueue` 返回 false，由生产者（抓帧循环）等一会儿再投（背压）——
/// 配准跟不上时宁可少抓几帧，也不能把还没拼的帧丢掉（相邻帧没重叠就拼不上了）。
/// 纯值类型，跨线程访问由调用方加锁（见 `LongCaptureController.frameQueueLock`）。
struct BoundedFrameQueue<Element> {
    let capacity: Int
    private var items: [Element] = []

    init(capacity: Int) {
        self.capacity = max(1, capacity)
    }

    /// 当前排队的帧数
    var count: Int { items.count }
    var isEmpty: Bool { items.isEmpty }
    /// 还有没有空位（抓帧循环投下一帧前先看它）
    var hasSpace: Bool { items.count < capacity }

    /// 投一帧到队尾；队列满了返回 false（这一帧没投进去，调用方负责重试）
    @discardableResult
    mutating func enqueue(_ element: Element) -> Bool {
        guard hasSpace else { return false }
        items.append(element)
        return true
    }

    /// 取队首一帧；空队列返回 nil
    mutating func dequeue() -> Element? {
        guard !items.isEmpty else { return nil }
        return items.removeFirst()
    }

    /// 清空（暂停 / 结束时丢掉还没配准的旧帧）
    mutating func removeAll() {
        items.removeAll()
    }
}
