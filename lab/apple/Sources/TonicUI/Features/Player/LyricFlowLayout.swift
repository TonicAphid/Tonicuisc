import SwiftUI

// MARK: - 换行布局

struct LyricFlowInfo: Sendable {
    var spaceAfter = false
    var breakAfter = true
}

struct LyricFlowItem: LayoutValueKey {
    static let defaultValue = LyricFlowInfo()
}

/// 逐字歌词的换行布局。
///
/// 每个字是一个独立的视图（才能各自带遮罩和上浮），所以不能交给 `Text` 自己排版，
/// 这里自己做：不可断的单元（一个英文单词的几个音节）整体换行，中文每个字后面都可以断，
/// 单词之间补一个固定宽度的空格。
struct LyricFlowLayout: Layout {
    var spaceWidth: CGFloat = 8
    var lineSpacing: CGFloat = 8
    var alignment: HorizontalAlignment = .leading
    /// 当外部切换影响子视图尺寸但数量不变的状态（如逐字拼音开关）时改变此签名，强制重新测量。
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
        // 120Hz 扫光只变 progress，不改字号和文字内容；仅在 token 数量或版式签名（如拼音开关）变化时重新量尺寸。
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

        // 先按视觉行分组，再统一做基线对齐与对唱右对齐
        struct PlacedToken {
            let index: Int
            let x: CGFloat
            let width: CGFloat
            let height: CGFloat
            let baseline: CGFloat
        }
        struct VisualRow {
            var tokens: [PlacedToken]
            var contentWidth: CGFloat
            var ascent: CGFloat
            var descent: CGFloat
            var height: CGFloat { ascent + descent }
        }

        var visualRows: [VisualRow] = []
        var currentTokens: [PlacedToken] = []
        var x: CGFloat = 0
        var rowContentWidth: CGFloat = 0
        var rowAscent: CGFloat = 0
        var rowDescent: CGFloat = 0
        var maxX: CGFloat = 0
        var index = 0

        func flushRow() {
            guard !currentTokens.isEmpty else { return }
            visualRows.append(VisualRow(
                tokens: currentTokens,
                contentWidth: rowContentWidth,
                ascent: rowAscent,
                descent: rowDescent
            ))
            maxX = max(maxX, rowContentWidth)
            currentTokens.removeAll(keepingCapacity: true)
            x = 0
            rowContentWidth = 0
            rowAscent = 0
            rowDescent = 0
        }

        while index < subviews.count {
            // 收集一个不可断的单元：从 index 一直到第一个允许换行的位置
            var end = index
            var unitWidth: CGFloat = 0
            while true {
                unitWidth += sizes[end].width
                if subviews[end][LyricFlowItem.self].breakAfter || end == subviews.count - 1 { break }
                end += 1
            }
            let trailing = subviews[end][LyricFlowItem.self].spaceAfter ? spaceWidth : 0

            if x > 0, x + unitWidth > limit + 0.5 {
                flushRow()
            }

            // 超长无空格单词兜底：按比例压缩到行宽以内，配合 minimumScaleFactor 防止右侧裁切
            let scale: CGFloat = (limit.isFinite && unitWidth > limit && unitWidth > 0)
                ? (limit / unitWidth)
                : 1

            var cursor = x
            for i in index...end {
                let tokenWidth = sizes[i].width * scale
                let tokenHeight = sizes[i].height
                let baseline = baselines[i]
                currentTokens.append(PlacedToken(
                    index: i,
                    x: cursor,
                    width: tokenWidth,
                    height: tokenHeight,
                    baseline: baseline
                ))
                cursor += tokenWidth
                rowAscent = max(rowAscent, baseline)
                rowDescent = max(rowDescent, max(tokenHeight - baseline, 0))
            }
            rowContentWidth = cursor
            x = cursor + trailing
            index = end + 1
        }
        flushRow()

        let totalWidth = limit.isFinite ? limit : maxX
        var y: CGFloat = 0
        for (rowIdx, row) in visualRows.enumerated() {
            let offsetX: CGFloat = (alignment == .trailing && limit.isFinite)
                ? max(totalWidth - row.contentWidth, 0)
                : 0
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
        cache.lastSignature = layoutSignature
        cache.cachedSize = finalSize
        cache.cachedFrames = frames
        return (finalSize, frames)
    }
}
