import Foundation
import SwiftUI
import TonicCore
import TonicDesign

/// 搜索页。
///
/// 不再是独立 tab：从「推荐」页右上角的放大镜以 sheet 形式打开。
struct SearchView: View {
    @Environment(AppSession.self) private var session
    @FocusState private var searchFocused: Bool
    /// iOS 26+ 底部搜索 Tab 使用系统原生 `.searchable`，自动承载底部液态玻璃搜索框变形动画。
    var useNativeSearchBar: Bool = false

    var body: some View {
        @Bindable var search = session.search

        if useNativeSearchBar {
            // 单一常驻 ScrollView：切换空态 / 加载 / 结果时绝不销毁重建底层 UIScrollView，
            // 避免 iOS 26 底部液态玻璃搜索栏及右侧「×」取消按钮在状态切换时出现渲染闪烁或裁切。
            ScrollView {
                nativeContent(search)
                    .frame(maxWidth: .infinity)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(TonicColor.canvas.ignoresSafeArea())
            .modifier(NativeSearchBottomInset())
            .navigationTitle("搜索")
            .tonicLargeTitle()
            .onChange(of: search.query) { _, newValue in
                if newValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                   session.search.phase != .idle {
                    session.search.reset()
                }
            }
        } else {
            VStack(spacing: 0) {
                searchBar(text: $search.query)
                Divider().opacity(0.35)
                content(search)
            }
            .background(TonicColor.canvas)
            .navigationTitle("搜索")
            .tonicInlineTitle()
        }
    }

    // MARK: - 搜索框

    private func searchBar(text: Binding<String>) -> some View {
        HStack(spacing: 8) {
            HStack(spacing: 7) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)

                TextField("搜索歌曲、歌手、专辑", text: text)
                    .textFieldStyle(.plain)
                    .focused($searchFocused)
                    .tonicPlainInput()
                    .tonicSearchSubmitLabel()
                    .onSubmit { session.runSearch() }

                if !text.wrappedValue.isEmpty {
                    Button {
                        text.wrappedValue = ""
                        session.search.reset()
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 13))
                            .foregroundStyle(.tertiary)
                    }
                    .buttonStyle(TonicPressableButtonStyle(pressedScale: 0.82))
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: TonicMetrics.smallRadius, style: .continuous)
                    .fill(TonicColor.surface)
            )
            .overlay(
                RoundedRectangle(cornerRadius: TonicMetrics.smallRadius, style: .continuous)
                    .strokeBorder(TonicColor.separator.opacity(0.55), lineWidth: 0.5)
            )

            Button("搜索") { session.runSearch() }
                .tonicPrimaryButton()
                .disabled(text.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .padding(.horizontal, TonicMetrics.pagePadding)
        .padding(.vertical, 10)
        .contentShape(Rectangle())
        .onTapGesture { searchFocused = true }
    }

    // MARK: - 内容

    /// iOS 26 原生搜索页专用内容区：直接落在外层常驻 `ScrollView` 中，不再嵌套第二层 `ScrollView`。
    @ViewBuilder
    private func nativeContent(_ search: SearchModel) -> some View {
        switch search.phase {
        case .idle:
            nativeIdleContent
        case .searching:
            LoadingRowsView(count: 4)
                .padding(.top, 12)
        case .failed(let message):
            StateHintView(
                symbol: "wifi.exclamationmark",
                title: "搜索失败",
                message: message,
                actionTitle: "重试"
            ) {
                session.runSearch()
            }
            .padding(.top, 80)
        case .loaded:
            if search.results.isEmpty {
                StateHintView(
                    symbol: "magnifyingglass",
                    title: "没有找到结果",
                    message: "换个关键词试试，或者只搜歌名的一部分。"
                )
                .padding(.top, 80)
            } else {
                resultRows(search)
            }
        }
    }

    @ViewBuilder
    private var nativeIdleContent: some View {
        let history = session.preferences.recentSearches

        if history.isEmpty {
            StateHintView(
                symbol: "music.note.list",
                title: "搜点什么",
                message: "歌名、歌手、专辑都能搜。搜索走的是你自己搭的服务端，音源默认酷我。"
            )
            .padding(.top, 80)
        } else {
            recentSearchesBlock(history)
        }
    }

    @ViewBuilder
    private func content(_ search: SearchModel) -> some View {
        switch search.phase {
        case .idle:
            idleContent
        case .searching:
            LoadingRowsView(count: 4)
        case .failed(let message):
            StateHintView(
                symbol: "wifi.exclamationmark",
                title: "搜索失败",
                message: message,
                actionTitle: "重试"
            ) {
                session.runSearch()
            }
        case .loaded:
            if search.results.isEmpty {
                StateHintView(
                    symbol: "magnifyingglass",
                    title: "没有找到结果",
                    message: "换个关键词试试，或者只搜歌名的一部分。"
                )
            } else {
                resultList(search)
            }
        }
    }

    @ViewBuilder
    private var idleContent: some View {
        let history = session.preferences.recentSearches

        if history.isEmpty {
            StateHintView(
                symbol: "music.note.list",
                title: "搜点什么",
                message: "歌名、歌手、专辑都能搜。搜索走的是你自己搭的服务端，音源默认酷我。"
            )
        } else {
            ScrollView {
                recentSearchesBlock(history)
            }
        }
    }

    private func recentSearchesBlock(_ history: [String]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("最近搜索")
                    .font(TonicFont.sectionTitle)
                Spacer()
                Button("清空") { session.clearSearchHistory() }
                    .buttonStyle(TonicPressableButtonStyle(pressedScale: 0.92))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            SearchTagFlowLayout(horizontalSpacing: 8, verticalSpacing: 8) {
                ForEach(history, id: \.self) { keyword in
                    Button {
                        session.runSearch(keyword)
                    } label: {
                        Text(keyword)
                            .font(.callout)
                            .lineLimit(1)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .background(TonicColor.surface, in: Capsule())
                            .overlay(
                                Capsule()
                                    .strokeBorder(TonicColor.separator.opacity(0.6), lineWidth: 0.5)
                            )
                    }
                    .buttonStyle(TonicPressableButtonStyle(pressedScale: 0.94))
                }
            }
            .padding(.vertical, 2)

            Spacer(minLength: 0)
        }
        .padding(TonicMetrics.pagePadding)
        .tonicReadableWidth()
    }

    private func resultList(_ search: SearchModel) -> some View {
        ScrollView {
            resultRows(search)
        }
    }

    private func resultRows(_ search: SearchModel) -> some View {
        LazyVStack(spacing: 0) {
                HStack(spacing: 6) {
                    Text("\(search.total) 首")
                    Text("·")
                    Text(String(format: "用时 %.2f 秒", search.elapsed))
                    Spacer()
                }
                .font(TonicFont.caption)
                .foregroundStyle(.secondary)
                .padding(.top, 10)
                .padding(.bottom, 4)

                ForEach(search.results) { song in
                    SongRow(
                        song: song,
                        isCurrent: session.player.current?.id == song.id,
                        isPlaying: session.player.isPlaying,
                        isLiked: session.library.isLiked(song),
                        onPlay: { session.player.play(song, in: search.results) },
                        onToggleLike: {
                            Task { await session.library.toggle(.like, song: song) }
                        }
                    )
                    Divider()
                        .opacity(0.3)
                        .padding(.leading, TonicMetrics.coverSize + TonicMetrics.rowSpacing)
                }

                if search.hasMore {
                    Button {
                        search.loadMore()
                    } label: {
                        HStack(spacing: 6) {
                            if search.isLoadingMore {
                                ProgressView().controlSize(.small)
                            }
                            Text(search.isLoadingMore ? "加载中…" : "加载更多")
                                .font(TonicFont.caption)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    // 滚到这个按钮就自动续页，少一次点击
                    .onAppear { search.loadMore() }
                }
            }
        .padding(.horizontal, TonicMetrics.pagePadding)
        .padding(.bottom, 12)
        .tonicReadableWidth()
    }
}

/// iOS 26.1+ 的迷你播放器已由 `TabView` 原生 `.tabViewBottomAccessory` 承接；
/// 搜索页不再额外叠加 `.safeAreaInset(edge: .bottom)`，避免干扰底部液态玻璃搜索栏及取消按钮渲染。
private struct NativeSearchBottomInset: ViewModifier {
    func body(content: Content) -> some View {
        #if os(iOS) && compiler(>=6.2)
        if #available(iOS 26.1, *) {
            content
        } else {
            content.playerBarInset()
        }
        #else
        content.playerBarInset()
        #endif
    }
}

/// 最近搜索标签的自动换行流式布局。
private struct SearchTagFlowLayout: Layout {
    var horizontalSpacing: CGFloat = 8
    var verticalSpacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        var totalWidth: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0, x + size.width > maxWidth {
                y += rowHeight + verticalSpacing
                x = 0
                rowHeight = 0
            }
            totalWidth = max(totalWidth, x + size.width)
            rowHeight = max(rowHeight, size.height)
            x += size.width + horizontalSpacing
        }

        return CGSize(
            width: maxWidth.isFinite ? maxWidth : totalWidth,
            height: y + rowHeight
        )
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        var y = bounds.minY
        var rowHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > bounds.minX, x + size.width > bounds.maxX {
                y += rowHeight + verticalSpacing
                x = bounds.minX
                rowHeight = 0
            }
            subview.place(
                at: CGPoint(x: x, y: y),
                anchor: .topLeading,
                proposal: ProposedViewSize(size)
            )
            rowHeight = max(rowHeight, size.height)
            x += size.width + horizontalSpacing
        }
    }
}
