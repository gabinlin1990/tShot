import Darwin
import Foundation

/// 请求 libmalloc 把「已经没人引用、但还挂在空闲链表上」的内存页还给系统。
///
/// 背景（1.0.78 实测，`footprint` + `vmmap`）：
/// - 选区遮罩每打开一次，`SCScreenshotManager` 会按屏给一张整屏原始像素图
///   （3840×2160×4 = 31.7 MB、4096×2304×4 = 36.0 MB），分配在 libmalloc 的 **purgeable zone**
///   （`vmmap` 里是 `Malloc Large … PURGE=V DefaultPurgeableMallocZone`）；
/// - 关遮罩后引用已经释放（`closeMaskWindows` 清空 `maskTargets`、断开视图回调），
///   但块仍留在该 zone 的空闲链表里 —— `footprint` 照样按脏页统计：实测「关遮罩后」仍有 71 MB
///   （其中 68 MB reclaimable）挂着，再开一次遮罩会再加一组（139 MB），只有等进程里发生别的
///   内存活动（例如打开历史截图窗）才会被系统回收（71 MB → 32 MB）。
///
/// `malloc_zone_pressure_relief` 是公开的 libmalloc API：请求分配器把空闲页 `madvise` 掉。
/// 它只动**没人引用**的空闲页，不影响正确性。
///
/// **实测结论（务必如实看待，别把这里当成「立刻归还」的保证）**：
/// - 普通 `malloc` 大块 free 之后调它，`phys_footprint` 不降（隔离测试：free 300 MB 后无变化），
///   返回值也是 0 —— 它只是「请求」，分配器可以不理；
/// - 「关掉遮罩后这 71 MB 立刻回落」这条链路**尚未在真机上实测确认**：
///   上一轮末做完 `de61e4b` 就没了步数；本轮复测时机器处于锁屏状态
///   （`CGSSessionScreenIsLocked = 1`），`SCScreenshotManager` 抓不到整屏图，遮罩打不开
///   （遮罩打开后 footprint 只有 21 MB → 34 MB，`vmmap` 里没有 31.7 MB 的 Malloc Large），
///   取不到「71 MB / 68 MB reclaimable」那个现场，因此**没有**「调了它 footprint 就掉」的实测数据。
/// 保留这次调用当作 best-effort 的「请求」（无副作用、不影响正确性），但不要把注释写成已证实的行为；
/// 等能实测时再确认，确认无效就该把这几个调用点删掉。
enum MemoryRelief {
    /// 请求 libmalloc 归还空闲页（`zone` 传 nil = 所有 zone，含 purgeable zone）。
    /// - Returns: 本次请求回收到的字节数（实测普通大块 free 之后返回 0）
    @discardableResult
    static func relieve() -> Int {
        malloc_zone_pressure_relief(nil, 0)
    }
}
