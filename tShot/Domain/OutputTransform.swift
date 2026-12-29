import CoreGraphics
import Foundation

/// 截图导出前的**整图变换**（顺时针旋转 90° / 水平翻转 / 垂直翻转）。
///
/// 设计取舍：
/// - 变换只作用在**最终合成图**上（含标注），选区的屏幕坐标、标注坐标一律不变 ——
///   所以确认时先按选区裁好、把标注画进去，再整张转/翻一下就行；
/// - 纯值类型，不依赖窗口 / 全局状态，可直接单测（含像素级断言）；
/// - 语义：结果图 = `顺时针旋转 k×90°` 作用在 `水平翻转^f(源图)` 之上（先翻转、后旋转）。
///
/// 这是正方形的二面体群 D4（8 个元素），所以：
/// - 顺时针旋转 4 次回到原图；
/// - 水平翻转 2 次回到原图（垂直翻转同理）；
/// - 水平翻转 + 垂直翻转 = 旋转 180°；
/// - 任何按键顺序都只落到 8 个状态之一，不会越转越乱。
struct OutputTransform: Equatable, Hashable, Sendable, Codable {
    /// 顺时针 90° 的累计次数（恒定 0...3）
    private(set) var quarterTurns: Int
    /// 是否对源图做水平翻转（左右镜像），在旋转之前作用
    private(set) var flippedHorizontally: Bool

    private enum CodingKeys: String, CodingKey {
        case quarterTurns, flippedHorizontally
    }

    /// 解码时归一化（外部 JSON 写超范围也能落进 8 个合法状态之一）
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let turns = try container.decodeIfPresent(Int.self, forKey: .quarterTurns) ?? 0
        let flipped = try container.decodeIfPresent(Bool.self, forKey: .flippedHorizontally) ?? false
        self.init(quarterTurns: turns, flippedHorizontally: flipped)
    }

    /// 不做任何变换（默认值：输出与原版逐字节一致）
    static let identity = OutputTransform()

    init(quarterTurns: Int = 0, flippedHorizontally: Bool = false) {
        self.quarterTurns = ((quarterTurns % 4) + 4) % 4
        self.flippedHorizontally = flippedHorizontally
    }

    /// 没有变换（导出时直接返回原图对象，不重编码像素）
    var isIdentity: Bool { quarterTurns == 0 && !flippedHorizontally }

    /// 输出的宽高是否互换（旋转奇数次 90°）—— 点尺寸 / 贴图显示尺寸要跟着换
    var swapsDimensions: Bool { quarterTurns % 2 == 1 }

    // MARK: - 变更（可连点，始终落在 8 个状态里）

    /// 顺时针旋转 90°（连点 4 次回到原图）
    mutating func rotateClockwise() {
        quarterTurns = (quarterTurns + 1) % 4
    }

    /// 水平翻转（左右镜像）。换算：F ∘ R^k ∘ F^f = R^(-k) ∘ F^(1-f)
    mutating func flipHorizontally() {
        quarterTurns = (4 - quarterTurns) % 4
        flippedHorizontally.toggle()
    }

    /// 垂直翻转（上下镜像）= 旋转 180° + 水平翻转。换算：V ∘ R^k ∘ F^f = R^(2-k) ∘ F^(1-f)
    mutating func flipVertically() {
        quarterTurns = ((2 - quarterTurns) % 4 + 4) % 4
        flippedHorizontally.toggle()
    }

    // MARK: - 尺寸与像素

    /// 变换后的像素 / 点尺寸（旋转奇数次时宽高互换）
    func transformedSize(_ size: CGSize) -> CGSize {
        swapsDimensions ? CGSize(width: size.height, height: size.width) : size
    }

    /// 源像素坐标 (x, y)（左上原点、y 向下）→ 变换后像素坐标。
    /// 只做算术，单测可以直接对照像素搬运结果。
    func transformedPoint(_ x: Int, _ y: Int, imageWidth: Int, imageHeight: Int) -> (x: Int, y: Int) {
        var currentX = x
        var currentY = y
        var width = imageWidth
        var height = imageHeight
        if flippedHorizontally {
            currentX = width - 1 - currentX
        }
        for _ in 0..<quarterTurns {
            // 顺时针 90°：(x, y) → (h-1-y, x)，尺寸 (w, h) → (h, w)
            let newX = height - 1 - currentY
            let newY = currentX
            currentX = newX
            currentY = newY
            swap(&width, &height)
        }
        return (currentX, currentY)
    }

    /// 对图像应用变换。没有变换时**原样返回同一个对象**（不重编码，保证默认行为逐字节一致）；
    /// 编码失败返回 nil（调用方回退原图）。
    func apply(to image: CGImage) -> CGImage? {
        guard !isIdentity else { return image }
        guard let source = PixelBuffer(cgImage: image) else { return nil }
        var current = source
        if flippedHorizontally {
            guard let flipped = OutputTransform.mirrorHorizontally(current) else { return nil }
            current = flipped
        }
        for _ in 0..<quarterTurns {
            guard let rotated = OutputTransform.rotateClockwise(current) else { return nil }
            current = rotated
        }
        return current.makeCGImage()
    }

    /// 水平镜像（左右翻转）：源 (x, y) → 目标 (w-1-x, y)
    static func mirrorHorizontally(_ source: PixelBuffer) -> PixelBuffer? {
        let width = source.width
        let height = source.height
        guard width > 0, height > 0 else { return nil }
        var out = [UInt8](repeating: 0, count: width * height * 4)
        source.pixels.withUnsafeBufferPointer { src in
            out.withUnsafeMutableBufferPointer { dst in
                for y in 0..<height {
                    let row = y * width * 4
                    for x in 0..<width {
                        let si = row + x * 4
                        let di = row + (width - 1 - x) * 4
                        dst[di] = src[si]
                        dst[di + 1] = src[si + 1]
                        dst[di + 2] = src[si + 2]
                        dst[di + 3] = src[si + 3]
                    }
                }
            }
        }
        return PixelBuffer(width: width, height: height, pixels: out, colorSpace: source.colorSpace)
    }

    /// 顺时针 90°：源 (x, y) → 目标 (h-1-y, x)，目标宽高 = (h, w)
    static func rotateClockwise(_ source: PixelBuffer) -> PixelBuffer? {
        let width = source.width
        let height = source.height
        guard width > 0, height > 0 else { return nil }
        let outWidth = height
        let outHeight = width
        var out = [UInt8](repeating: 0, count: outWidth * outHeight * 4)
        source.pixels.withUnsafeBufferPointer { src in
            out.withUnsafeMutableBufferPointer { dst in
                for y in 0..<height {
                    let row = y * width * 4
                    for x in 0..<width {
                        let si = row + x * 4
                        let di = (x * outWidth + (height - 1 - y)) * 4
                        dst[di] = src[si]
                        dst[di + 1] = src[si + 1]
                        dst[di + 2] = src[si + 2]
                        dst[di + 3] = src[si + 3]
                    }
                }
            }
        }
        return PixelBuffer(width: outWidth, height: outHeight, pixels: out, colorSpace: source.colorSpace)
    }

    // MARK: - 预览状态提示（角标文案）

    /// 遮罩预览上的状态角标文案（nil = 没有变换，不显示角标）。
    /// 按「先水平翻转、再顺时针旋转 k×90°」的口径说人话；两个翻转组合出的状态直接用「垂直翻转」表述。
    var badgeText: String? {
        switch (quarterTurns, flippedHorizontally) {
        case (0, false):
            return nil
        case (0, true):
            return L10n.t("水平翻转", "Flipped horizontally")
        case (2, true):
            return L10n.t("垂直翻转", "Flipped vertically")
        case (let turns, false):
            return L10n.t("旋转 %@°", "Rotated %@°", String(describing: (turns * 90)))
        case (let turns, true):
            return L10n.t("水平翻转 + 旋转 %@°", "Flipped horizontally + rotated %@°", String(describing: (turns * 90)))
        }
    }
}
