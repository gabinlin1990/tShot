import Darwin
import Foundation

/// 让 libmalloc 把「已经没人引用、但还挂在空闲链表上」的大块内存立刻还给系统。
///
/// 背景（1.0.78 实测，`footprint` + `vmmap`）：
/// - 选区遮罩每打开一次，`SCScreenshotManager` 会按屏给一张整屏原始像素图
///   （3840×2160×4 = 31.7 MB、4096×2304×4 = 36.0 MB），这两块分配在 libmalloc 的
///   **purgeable zone**（`vmmap` 里是 `Malloc Large … PURGE=V DefaultPurgeableMallocZone`）；
/// - 关遮罩后引用已经释放（`closeMaskWindows` 清空 `maskTargets`、断开视图回调），
///   但块仍留在该 zone 的空闲链表里 —— `vmmap` 能看到 `Malloc Large (empty) 31.7M`，
///   而 `footprint` 照样按脏页统计：实测「关遮罩后」仍有 71 MB（其中 68 MB reclaimable）挂着，
///   再开一次遮罩会再加一组（139 MB），只有等进程里发生别的内存活动（例如打开历史截图窗）
///   才会被系统回收（71 MB → 32 MB）。用户视角就是「截个图就多占 70 MB」。
///
/// `malloc_zone_pressure_relief` 是公开的 libmalloc API：请求分配器把空闲页 `madvise` 掉。
/// 它只动**没人引用**的空闲页，不影响正确性，却能让这 60~70 MB 立刻从 footprint 里消失。
enum MemoryRelief {
    /// 请求 libmalloc 归还空闲大块内存（`zone` 传 nil = 所有 zone，含 purgeable zone）
    static func relieve() {
        _ = malloc_zone_pressure_relief(nil, 0)
    }
}
