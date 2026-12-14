import SwiftUI
import CoreImage
import UIKit

/// 视频 / 直播没铺满时黑边怎么填。耗电从低到高：纯黑 < 封面取色 ≈ 封面模糊 < 省电环境光 < 实时环境光。
/// - 封面两种：每条只处理一次封面小图，之后一帧都不取，屏幕上是一张静止的图
/// - 省电环境光：每秒取 2 帧、16px 小图、单层显示（压暗直接烘进图里），不叠遮罩、不做黑边延展、不淡入淡出
/// - 实时环境光：原来那套（每秒 12 帧、光晕 + 黑边延展 / 倒影，多层叠加）
enum DYLetterboxFill: Int, CaseIterable, Identifiable {
    case black = 0, coverTint = 1, coverBlur = 2, lowPower = 3, realtime = 4

    static let key = "douyin_letterbox_fill_v1"
    var id: Int { rawValue }

    var title: String {
        switch self {
        case .black: "纯黑"
        case .coverTint: "封面取色"
        case .coverBlur: "封面模糊"
        case .lowPower: "省电环境光"
        case .realtime: "实时环境光"
        }
    }

    var note: String {
        switch self {
        case .black: "不填充，最省电"
        case .coverTint: "取封面上下边缘的颜色渐变，静止不耗电"
        case .coverBlur: "封面模糊铺底，静止不耗电"
        case .lowPower: "跟随画面变色，每秒 2 次，较省电"
        case .realtime: "跟随画面实时变色，最耗电、容易发热"
        }
    }

    /// 要从播放器取帧的两种
    var followsVideo: Bool { self == .lowPower || self == .realtime }

    /// 没存过新设置时沿用旧的环境光开关：开着 = 实时环境光，关了 = 纯黑
    static var defaultRaw: Int {
        let old = UserDefaults.standard.object(forKey: DYVideoAmbient.key) as? Int ?? DYVideoAmbient.defaultLevel
        return (old > 0 ? realtime : black).rawValue
    }

    static func from(_ raw: Int) -> DYLetterboxFill { DYLetterboxFill(rawValue: raw) ?? .black }
    static var current: DYLetterboxFill { from(UserDefaults.standard.object(forKey: key) as? Int ?? defaultRaw) }

    /// 封面类的静态样式；不是封面类返回 nil
    var coverStyle: DYCoverBackdrop.Style? {
        switch self {
        case .coverBlur: .blur
        case .coverTint: .tint
        default: nil
        }
    }
}

/// 封面一次性处理出来的两样东西：模糊小图、四边和中间的平均色
final class DYCoverArt {
    let blurred: CGImage?
    let top: SIMD3<Double>, bottom: SIMD3<Double>, left: SIMD3<Double>, right: SIMD3<Double>, mid: SIMD3<Double>
    init(blurred: CGImage?, top: SIMD3<Double>, bottom: SIMD3<Double>, left: SIMD3<Double>, right: SIMD3<Double>, mid: SIMD3<Double>) {
        self.blurred = blurred; self.top = top; self.bottom = bottom; self.left = left; self.right = right; self.mid = mid
    }

    private static let cache: NSCache<NSURL, DYCoverArt> = { let c = NSCache<NSURL, DYCoverArt>(); c.countLimit = 120; return c }()
    private static let ci = CIContext(options: [.cacheIntermediates: false])
    /// 封面模糊铺底的亮度（宁暗勿亮）
    static let blurBrightness: Double = 0.38

    static func cached(_ url: URL?) -> DYCoverArt? { url.flatMap { cache.object(forKey: $0 as NSURL) } }

    static func load(_ url: URL?) async -> DYCoverArt? {
        guard let url else { return nil }
        if let hit = cache.object(forKey: url as NSURL) { return hit }
        guard let img = await ImageCache.shared.loadThumb(url, maxPixel: 96), let cg = img.cgImage else { return nil }
        let art = await Task.detached(priority: .utility) { make(cg) }.value
        if let art { cache.setObject(art, forKey: url as NSURL) }
        return art
    }

    private static func make(_ cg: CGImage) -> DYCoverArt? {
        // 平均色：缩到 16×16，取外圈 3 行 / 列
        let n = 16
        var px = [UInt8](repeating: 0, count: n * n * 4)
        let cs = CGColorSpaceCreateDeviceRGB()
        let ok: Bool = px.withUnsafeMutableBytes { buf in
            guard let ctx = CGContext(data: buf.baseAddress, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4,
                                      space: cs, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
            ctx.interpolationQuality = .medium
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: n, height: n))
            return true
        }
        guard ok else { return nil }
        func avg(_ rows: Range<Int>, _ cols: Range<Int>) -> SIMD3<Double> {
            var s = SIMD3<Double>(0, 0, 0); var c = 0.0
            for y in rows { for x in cols {
                let i = (y * n + x) * 4
                s += SIMD3(Double(px[i]), Double(px[i + 1]), Double(px[i + 2])) / 255; c += 1
            } }
            return c > 0 ? s / c : s
        }
        let top = avg(0..<3, 0..<n), bottom = avg((n - 3)..<n, 0..<n)
        let left = avg(0..<n, 0..<3), right = avg(0..<n, (n - 3)..<n), mid = avg(0..<n, 0..<n)
        // 模糊：48px 宽，σ6，压暗后出一张小图，放大铺满（本来就是糊的，放大看不出颗粒）
        let src = CIImage(cgImage: cg)
        let k = 48 / max(src.extent.width, 1)
        let small = src.transformed(by: CGAffineTransform(scaleX: k, y: k))
        let ext = small.extent
        let b = blurBrightness
        let out = small.clampedToExtent().applyingGaussianBlur(sigma: 6).cropped(to: ext)
            .applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: b, y: 0, z: 0, w: 0),
                "inputGVector": CIVector(x: 0, y: b, z: 0, w: 0),
                "inputBVector": CIVector(x: 0, y: 0, z: b, w: 0)])
        let blurred = ci.createCGImage(out, from: ext)
        return DYCoverArt(blurred: blurred, top: top, bottom: bottom, left: left, right: right, mid: mid)
    }
}

/// 黑边静态填充：封面只处理一次，之后不取帧、不换图
struct DYCoverBackdrop: View {
    enum Style { case blur, tint }
    let url: URL?
    let style: Style
    /// 画面宽高比（宽 / 高）；未知传 0，按横屏视频放竖屏算
    var videoAspect: Double
    var fillWidth: Bool
    @State private var art: DYCoverArt?

    init(url: URL?, style: Style, videoAspect: Double, fillWidth: Bool) {
        self.url = url; self.style = style; self.videoAspect = videoAspect; self.fillWidth = fillWidth
        _art = State(initialValue: DYCoverArt.cached(url))
    }

    var body: some View {
        GeometryReader { g in
            ZStack {
                Color.black
                if let art {
                    switch style {
                    case .blur:
                        if let cg = art.blurred {
                            Image(decorative: cg, scale: 1).resizable().interpolation(.medium).scaledToFill()
                                .frame(width: g.size.width, height: g.size.height).clipped()
                        }
                    case .tint:
                        tint(art, size: g.size)
                    }
                }
            }
        }
        .task(id: url) {
            // 已预热的同步拿到（init 里），没预热的现算；不做淡入，免得划过来还要等一下
            if let hit = DYCoverArt.cached(url) { if hit !== art { art = hit }; return }
            art = nil
            art = await DYCoverArt.load(url)
        }
    }

    /// 封面上沿的颜色铺上方黑边、下沿的铺下方（左右留边同理），越往屏幕边越暗
    private func tint(_ a: DYCoverArt, size: CGSize) -> some View {
        let aspect = videoAspect > 0 ? videoAspect : 16.0 / 9.0
        let screen = size.width / max(size.height, 1)
        let sideways = aspect < screen
        let fitted = DYVideoFit.contentSize(container: size, videoAspect: aspect, fillWidth: fillWidth)
        let gap = sideways ? max(0, (size.width - fitted.width) / 2) / max(size.width, 1)
                           : max(0, (size.height - fitted.height) / 2) / max(size.height, 1)
        let g = min(max(gap, 0.05), 0.45)
        let near = sideways ? a.left : a.top, far = sideways ? a.right : a.bottom
        func c(_ v: SIMD3<Double>, _ k: Double) -> Color { Color(.sRGB, red: v.x * k, green: v.y * k, blue: v.z * k, opacity: 1) }
        let stops: [Gradient.Stop] = [
            .init(color: c(near, 0.18), location: 0),
            .init(color: c(near, 0.5), location: g),
            .init(color: c(a.mid, 0.4), location: 0.5),
            .init(color: c(far, 0.5), location: 1 - g),
            .init(color: c(far, 0.18), location: 1)]
        return LinearGradient(stops: stops,
                              startPoint: sideways ? .leading : .top,
                              endPoint: sideways ? .trailing : .bottom)
    }
}
