import CoreGraphics
import Darwin
import Foundation

private let tb = TestBed("OCRImageBoxTests.swift")

// 选区图保管盒（OCRImageBox）单测：
// OCR 失败时上层弹模态 NSAlert（runModal 阻塞主线程），选区图必须在弹窗之前就能放掉。
// 选区图是整屏快照 `cropping(to:)` 出来的，与整屏源图共用 provider（4K 约 32MB）——
// 这里用 provider 的 releaseData 回调实测「谁还攥着图、什么时候真的释放」。

/// 源图数据释放探针：provider 的 releaseData 回调里 +1
private final class ReleaseProbe {
    var releaseCount = 0
}

/// 造一张「源图释放可观测」的 CGImage：像素缓冲由 provider 持有，释放时记到 `probe`
private func oibMakeTrackedImage(width: Int = 32, height: Int = 32,
                                 probe: ReleaseProbe) -> CGImage {
    let byteCount = width * height * 4
    let buffer = UnsafeMutableRawPointer.allocate(byteCount: byteCount, alignment: 1)
    memset(buffer, 0xFF, byteCount)
    let dataInfo = Unmanaged.passRetained(probe).toOpaque()
    let provider = CGDataProvider(
        dataInfo: dataInfo,
        data: UnsafeRawPointer(buffer).assumingMemoryBound(to: UInt8.self),
        size: byteCount,
        releaseData: { dataInfo, data, _ in
            if let dataInfo {
                let probe = Unmanaged<ReleaseProbe>.fromOpaque(dataInfo).takeUnretainedValue()
                probe.releaseCount += 1
                Unmanaged<ReleaseProbe>.fromOpaque(dataInfo).release()
            }
            UnsafeMutableRawPointer(mutating: data).deallocate()
        }
    )!
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    return CGImage(
        width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
        bytesPerRow: width * 4, space: space,
        bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
        provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
    )!
}

/// 跑选区图保管盒单测，返回失败断言数（0 = 全过）
func runOCRImageBoxTests() -> Int {
    tb.failures = 0
    tb.checks = 0

    // ============================================================
    // MARK: - 持有 / 放掉（release 后图立刻释放，不等闭包 / 栈帧退出）
    // ============================================================

    let holdProbe = ReleaseProbe()
    var source: CGImage? = oibMakeTrackedImage(probe: holdProbe)
    let box = OCRImageBox(source)
    tb.expect(box.current === source, "盒子初始持有传入的选区图")
    tb.expectEqual(holdProbe.releaseCount, 0, "图还活着时 provider 未释放")

    source = nil   // 外部引用放手，只剩盒子持有
    tb.expect(box.current != nil, "外部引用放掉后盒子仍持有选区图")
    tb.expectEqual(holdProbe.releaseCount, 0, "盒子还持有时源图不释放")

    box.release()
    tb.expect(box.current == nil, "release 后盒子不再持有选区图")
    tb.expectEqual(holdProbe.releaseCount, 1, "release 后选区图立刻释放（provider 释放回调已触发）")

    box.release()
    tb.expect(box.current == nil, "重复 release 后仍为空")
    tb.expectEqual(holdProbe.releaseCount, 1, "重复 release 不会重复释放")

    // 空盒子：nil 进 nil 出，release 无副作用
    let emptyBox = OCRImageBox(nil)
    tb.expect(emptyBox.current == nil, "nil 进盒子仍是 nil")
    emptyBox.release()
    tb.expect(emptyBox.current == nil, "空盒子 release 后仍是 nil")

    // ============================================================
    // MARK: - 选区裁剪图引用整屏源图（32MB 释放不掉的根源）
    // ============================================================

    let cropProbe = ReleaseProbe()
    var fullImage: CGImage? = oibMakeTrackedImage(width: 64, height: 64, probe: cropProbe)
    var cropped: CGImage? = fullImage!.cropping(to: CGRect(x: 8, y: 8, width: 16, height: 16))
    tb.expect(cropped != nil, "裁剪出选区图")
    fullImage = nil
    tb.expectEqual(cropProbe.releaseCount, 0, "整屏源图引用放掉后，裁剪图仍让源图 provider 活着")

    let cropBox = OCRImageBox(cropped)
    cropped = nil   // 只剩盒子里的选区图
    tb.expect(cropBox.current != nil, "盒子持有选区裁剪图")
    tb.expectEqual(cropProbe.releaseCount, 0, "盒子还攥着选区图时，整屏源图释放不了")

    cropBox.release()
    tb.expect(cropBox.current == nil, "盒子 release 后不再持有选区裁剪图")
    tb.expectEqual(cropProbe.releaseCount, 1, "放掉选区图后整屏源图随之释放")

    if tb.failures == 0 {
        print("✅ OCRImageBox \(tb.checks) 项断言全部通过")
    } else {
        print("❌ OCRImageBox \(tb.failures)/\(tb.checks) 项断言失败")
    }
    return tb.failures
}
