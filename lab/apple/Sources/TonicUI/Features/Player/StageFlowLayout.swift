import CoreGraphics
import CoreText
import SwiftUI
import TonicDesign

// MARK: - 独立舞台歌词排版布局（与原版普通滚动 LyricFlowLayout 彻底解耦）

struct StageFlowInfo: Sendable {
    var spaceAfter = false
    var breakAfter = true
}

struct StageFlowItem: LayoutValueKey {
    static let defaultValue = StageFlowInfo()
}

/// 专用于 11 套舞台动态歌词的平衡折行与居中布局。
///
/// 相比原版仅支持左/右对齐的 `LyricFlowLayout`，这里提供：
/// - 真正的 `.center` / `.leading` / `.trailing` 逐视觉行对齐；
/// - 多行折行时二分查找均衡行宽（避免长句拆成「9字 + 1个落单字」）；
/// - 混合字号基线对齐（确保实时PV 1.3× 关键词与正文处于同一基线）。
struct StageFlowLayout: Layout {
    var spaceWidth: CGFloat = 8
    var lineSpacing: CGFloat = 12
    var alignment: HorizontalAlignment = .center
    var balanceMultiLine: Bool = true
    var layoutSignature: Int = 0

    struct Cache {
        var sizes: [CGSize] = []
        var baselines: [CGFloat] = []
        var lastWidth: CGFloat?
        var lastAlignment: HorizontalAlignment?
        var lastLineSpacing: CGFloat?
        var lastSignature: Int?
        var cachedSize: CGSize = .zero
        var cachedFrames: [CGRect] = []
    }

    func makeCache(subviews: Subviews) -> Cache {
        var cache = Cache()
        measure(subviews: subviews, into: &cache)
        return cache
    }

    func updateCache(_ cache: inout Cache, subviews: Subviews) {
        if cache.sizes.count != subviews.count || cache.lastSignature != layoutSignature {
            measure(subviews: subviews, into: &cache)
            cache.lastWidth = nil
            cache.lastSignature = layoutSignature
        }
    }

    private func measure(subviews: Subviews, into cache: inout Cache) {
        var sizes: [CGSize] = []
        var baselines: [CGFloat] = []
        sizes.reserveCapacity(subviews.count)
        baselines.reserveCapacity(subviews.count)
        for subview in subviews {
            let dims = subview.dimensions(in: .unspecified)
            sizes.append(CGSize(width: dims.width, height: dims.height))
            baselines.append(dims[.firstTextBaseline])
        }
        cache.sizes = sizes
        cache.baselines = baselines
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize {
        arrange(width: proposal.width, subviews: subviews, cache: &cache).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) {
        let result = arrange(width: bounds.width, subviews: subviews, cache: &cache)
        for (index, frame) in result.frames.enumerated() where index < subviews.count {
            subviews[index].place(
                at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                anchor: .topLeading,
                proposal: ProposedViewSize(frame.size)
            )
        }
    }

    private struct PlacedToken {
        let index: Int
        let x: CGFloat
        let width: CGFloat
        let height: CGFloat
        let baseline: CGFloat
    }

    private struct VisualRow {
        var tokens: [PlacedToken]
        var contentWidth: CGFloat
        var ascent: CGFloat
        var descent: CGFloat
        var height: CGFloat { ascent + descent }
    }

    private func buildRows(limit: CGFloat, subviews: Subviews, sizes: [CGSize], baselines: [CGFloat]) -> [VisualRow] {
        var visualRows: [VisualRow] = []
        var currentTokens: [PlacedToken] = []
        var x: CGFloat = 0
        var rowContentWidth: CGFloat = 0
        var rowAscent: CGFloat = 0
        var rowDescent: CGFloat = 0

        func flushRow() {
            guard !currentTokens.isEmpty else { return }
            visualRows.append(
                VisualRow(
                    tokens: currentTokens,
                    contentWidth: rowContentWidth,
                    ascent: rowAscent,
                    descent: rowDescent
                )
            )
            currentTokens = []
            x = 0
            rowContentWidth = 0
            rowAscent = 0
            rowDescent = 0
        }

        var index = 0
        while index < subviews.count {
            var end = index
            while end + 1 < subviews.count, !subviews[end][StageFlowItem.self].breakAfter {
                end += 1
            }

            var groupWidth: CGFloat = 0
            for i in index...end {
                groupWidth += sizes[i].width
                if i < end, subviews[i][StageFlowItem.self].spaceAfter {
                    groupWidth += spaceWidth
                }
            }
            let trailing: CGFloat = subviews[end][StageFlowItem.self].spaceAfter ? spaceWidth : 0

            if x > 0 && x + groupWidth > limit {
                flushRow()
            }

            var cursor = x
            for i in index...end {
                let sz = sizes[i]
                let rawBaseline = baselines[i]
                let baseline = (rawBaseline > 0 && rawBaseline <= sz.height) ? rawBaseline : sz.height * 0.82
                currentTokens.append(
                    PlacedToken(
                        index: i,
                        x: cursor,
                        width: sz.width,
                        height: sz.height,
                        baseline: baseline
                    )
                )
                cursor += sz.width
                if i < end, subviews[i][StageFlowItem.self].spaceAfter {
                    cursor += spaceWidth
                }
                rowAscent = max(rowAscent, baseline)
                rowDescent = max(rowDescent, max(sz.height - baseline, 0))
            }
            rowContentWidth = cursor
            x = cursor + trailing
            index = end + 1
        }
        flushRow()
        return visualRows
    }

    private func arrange(width: CGFloat?, subviews: Subviews, cache: inout Cache) -> (size: CGSize, frames: [CGRect]) {
        if cache.sizes.count != subviews.count || cache.lastSignature != layoutSignature {
            measure(subviews: subviews, into: &cache)
            cache.lastWidth = nil
            cache.lastSignature = layoutSignature
        }

        if let lastW = cache.lastWidth,
           cache.lastAlignment == alignment,
           cache.lastLineSpacing == lineSpacing,
           cache.cachedFrames.count == subviews.count,
           (width == nil && !lastW.isFinite) || (width != nil && abs((width ?? 0) - lastW) < 0.5) {
            return (cache.cachedSize, cache.cachedFrames)
        }

        let limit = width ?? .infinity
        let sizes = cache.sizes
        let baselines = cache.baselines
        var frames = Array(repeating: CGRect.zero, count: subviews.count)

        var visualRows = buildRows(limit: limit, subviews: subviews, sizes: sizes, baselines: baselines)

        // 多行均衡折行：二分寻找能保持同样行数的最小宽度（对照 da3.o / v83.java）
        if balanceMultiLine && visualRows.count > 1 && limit.isFinite {
            let targetCount = visualRows.count
            var lo: CGFloat = 0
            var hi: CGFloat = limit
            for _ in 0..<12 {
                let mid = (lo + hi) * 0.5
                let trial = buildRows(limit: mid, subviews: subviews, sizes: sizes, baselines: baselines)
                if trial.count <= targetCount {
                    hi = mid
                } else {
                    lo = mid
                }
            }
            visualRows = buildRows(limit: hi, subviews: subviews, sizes: sizes, baselines: baselines)
        }

        let maxRowWidth = visualRows.map(\.contentWidth).max() ?? 0
        let totalWidth = limit.isFinite ? limit : maxRowWidth

        var y: CGFloat = 0
        for (rowIdx, row) in visualRows.enumerated() {
            let offsetX: CGFloat
            if !limit.isFinite {
                offsetX = 0
            } else if alignment == .center {
                offsetX = max((totalWidth - row.contentWidth) * 0.5, 0)
            } else if alignment == .trailing {
                offsetX = max(totalWidth - row.contentWidth, 0)
            } else {
                offsetX = 0
            }

            for item in row.tokens {
                let itemY = y + (row.ascent - item.baseline)
                frames[item.index] = CGRect(
                    x: offsetX + item.x,
                    y: itemY,
                    width: item.width,
                    height: item.height
                )
            }
            y += row.height
            if rowIdx + 1 < visualRows.count {
                y += lineSpacing
            }
        }

        let finalSize = CGSize(width: totalWidth, height: y)
        cache.lastWidth = limit
        cache.lastAlignment = alignment
        cache.lastLineSpacing = lineSpacing
        cache.cachedSize = finalSize
        cache.cachedFrames = frames
        return (finalSize, frames)
    }
}

// MARK: - CoreGraphics 真实字形像素采样器（专供流沙 SAND 真字形粒子风吹散失）

struct SandGrain: Sendable {
    /// 归一化坐标 [0, 1]，对应字符实际笔画像素位置
    let nx: Double
    let ny: Double
    /// 确定性随机种子参数
    let windX: Double
    let windY: Double
    let speed: Double
    let radius: Double
    let warmMix: Double
}

@MainActor
enum SandGlyphSampler {
    private final class Box: NSObject {
        let grains: [SandGrain]
        init(_ grains: [SandGrain]) { self.grains = grains }
    }

    private static let cache: NSCache<NSString, Box> = {
        let c = NSCache<NSString, Box>()
        c.countLimit = 400
        return c
    }()

    static func grains(for text: String, fontSize: CGFloat) -> [SandGrain] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        let key = "\(Int(fontSize)):\(trimmed)" as NSString
        if let hit = cache.object(forKey: key) {
            return hit.grains
        }

        let font = CTFontCreateWithName("PingFangSC-Semibold" as CFString, fontSize, nil)
        let white = CGColor(gray: 1.0, alpha: 1.0)
        let attrs: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): white,
        ]
        let attrStr = NSAttributedString(string: trimmed, attributes: attrs)
        let ctLine = CTLineCreateWithAttributedString(attrStr)
        let bounds = CTLineGetBoundsWithOptions(ctLine, .useGlyphPathBounds)

        let w = min(max(Int(ceil(bounds.width)) + 4, 4), 260)
        let h = min(max(Int(ceil(bounds.height)) + 4, 4), 96)
        var pixels = [UInt8](repeating: 0, count: w * h)
        let colorSpace = CGColorSpaceCreateDeviceGray()

        let rendered: Bool = pixels.withUnsafeMutableBytes { buf in
            guard let base = buf.baseAddress,
                  let ctx = CGContext(
                    data: base,
                    width: w,
                    height: h,
                    bitsPerComponent: 8,
                    bytesPerRow: w,
                    space: colorSpace,
                    bitmapInfo: CGImageAlphaInfo.none.rawValue
                  )
            else { return false }

            ctx.setFillColor(gray: 0.0, alpha: 1.0)
            ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
            ctx.textPosition = CGPoint(x: -bounds.minX + 2.0, y: -bounds.minY + 2.0)
            CTLineDraw(ctLine, ctx)
            return true
        }

        guard rendered else { return [] }

        var rawPoints: [(Double, Double)] = []
        rawPoints.reserveCapacity(240)
        let step = 2
        var py = 0
        while py < h {
            var px = 0
            while px < w {
                let alpha = pixels[py * w + px]
                if alpha > 85 {
                    let nx = Double(px) / Double(w)
                    // CGContext 原点在左下角，翻转到 SwiftUI 顶部为 0
                    let ny = 1.0 - Double(py) / Double(h)
                    rawPoints.append((nx, ny))
                }
                px += step
            }
            py += step
        }

        let maxGrains = 135
        let strideStep = max(1, rawPoints.count / maxGrains)
        var result: [SandGrain] = []
        result.reserveCapacity(min(rawPoints.count, maxGrains))

        var idx = 0
        var seedCounter: Int64 = Int64(trimmed.hashValue)
        while idx < rawPoints.count && result.count < maxGrains {
            let pt = rawPoints[idx]
            seedCounter &+= 2654435761
            let r1 = hashSigned(seedCounter ^ 0x11)
            let r2 = hashSigned(seedCounter ^ 0x37)
            let r3 = hashSigned(seedCounter ^ 0x7F)
            let r4 = hashSigned(seedCounter ^ 0xC3)
            let r5 = hashSigned(seedCounter ^ 0x91)

            result.append(
                SandGrain(
                    nx: pt.0,
                    ny: pt.1,
                    windX: 18.0 + (r1 + 1.0) * 28.0,
                    windY: r2 * 20.0 - 4.0,
                    speed: 0.72 + (r3 + 1.0) * 0.34,
                    radius: 0.85 + (r4 + 1.0) * 0.75,
                    warmMix: (r5 + 1.0) * 0.5
                )
            )
            idx += strideStep
        }

        cache.setObject(Box(result), forKey: key)
        return result
    }

    private static func hashSigned(_ seed: Int64) -> Double {
        var x = UInt64(bitPattern: seed)
        x ^= x >> 33
        x &*= 0xff51afd7ed558ccd
        x ^= x >> 33
        x &*= 0xc4ceb9fe1a85ec53
        x ^= x >> 33
        return Double(x & 0xFFFF) / 32767.5 - 1.0
    }
}

// MARK: - 11 套舞台模式专属加载动画（替代原生菊花转圈）

struct StageLyricsLoadingView: View {
    let style: LyricVisualStyle

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60.0)) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            VStack(spacing: 18) {
                HStack(spacing: 7) {
                    ForEach(0..<5, id: \.self) { i in
                        let wave = 0.35 + 0.65 * (0.5 + 0.5 * sin(t * 4.4 - Double(i) * 0.65))
                        RoundedRectangle(cornerRadius: 2, style: .continuous)
                            .fill(i == 2 ? TonicColor.accent : Color.white.opacity(0.85))
                            .frame(width: 4, height: CGFloat(10.0 + 22.0 * wave))
                            .opacity(0.45 + 0.55 * wave)
                    }
                }
                .frame(height: 36)

                Text(style.title)
                    .font(.caption.weight(.semibold))
                    .tracking(2.2)
                    .foregroundStyle(Color.white.opacity(0.42))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.bottom, 60)
        }
    }
}
