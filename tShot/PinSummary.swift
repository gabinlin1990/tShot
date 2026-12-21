import Foundation
import CoreGraphics

/// 一张贴图的「对外信息」：状态栏「贴图」子菜单与 PinManager 都用它，纯数据方便单测。
struct PinSummary: Equatable {
    /// PinManager 分配的稳定编号（菜单项靠它找到要操作哪张贴图）
    let id: Int
    /// 1 起的序号（给用户看的 #1、#2…）
    let index: Int
    /// 100% 时的显示尺寸（点）
    let pointSize: CGSize
    /// 图像像素尺寸
    let pixelSize: CGSize
    /// 当前窗口在屏幕上的位置（全局屏幕坐标，点）
    let frame: CGRect
    /// 鼠标穿透中（`ignoresMouseEvents = true`，点不到）
    let isClickThrough: Bool
    /// 当前不透明度（0.2 ~ 1.0）
    let opacity: CGFloat

    /// 状态栏「贴图」子菜单里的条目文案：`#1 420×310 · (1100, 200)`，穿透中加后缀。
    /// 尺寸用点（屏幕上看到的尺寸），位置是窗口左下角的全局屏幕坐标。
    var title: String {
        let size = "\(Int(pointSize.width.rounded()))×\(Int(pointSize.height.rounded()))"
        let origin = "(\(Int(frame.minX.rounded())), \(Int(frame.minY.rounded())))"
        var text = "#\(index) \(size) · \(origin)"
        if isClickThrough {
            text += " · " + L10n.t("已穿透", "click-through")
        }
        return text
    }
}
