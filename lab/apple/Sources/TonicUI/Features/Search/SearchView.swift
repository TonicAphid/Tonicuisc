import Foundation
import SwiftUI
import TonicCore
import TonicDesign

/// 搜索页：复用 `TonicFlowLayout` 与 `TonicPillBadge`，保持极简杂志秩序。
struct SearchView: View {
    @Environment(AppSession.self) private var session
    @FocusState private var searchFocused: Bool
    var useNativeSearchBar: Bool = false

    var body: some View {
        @Bindable var search = session.search

        if useNativeSearchBar {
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
                TonicHairline()
                content(search)
            }
            .background(TonicColor.canvas)
            .navigationTitle("搜索")
            .tonicInlineTitle()
        }
    }

    private func searchBar(text: Binding<String>) -> some View {
        HStack(spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(TonicColor.inkTertiary)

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
                            .foregroundStyle(TonicColor.inkTertiary)
                    }
                    .buttonStyle(TonicPressableButtonStyle(pressedScale: 0.82))
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background {
                RoundedRectangle(cornerRadius: TonicMetrics.smallRadius + 2, style: .continuous)
                    .fill(TonicColor.surface)
                    .overlay {
                        RoundedRectangle(cornerRadius: TonicMetrics.smallRadius + 2, style: .continuous)
                            .strokeBorder(TonicColor.hairline, lineWidth: 0.5)
                    }
            }

            Button("搜索") { session.runSearch() }
                .tonicPrimaryButton()
                .controlSize(.small)
                .disabled(text.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .padding(.horizontal, TonicMetrics.pagePadding)
        .padding(.vertical, 10)
        .contentShape(Rectangle())
        .onTapGesture { searchFocused = true }
    }

    @ViewBuilder
    private func nativeContent(_ search: SearchModel) -> some View {
        switch search.phase {
        case .idle:
            nativeIdleContent
        case .searching:
            LoadingRowsView(count: 5)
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
                symbol: "magnifyingglass",
                title: "搜点什么",
                message: "歌名、歌手、专辑都能搜。"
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
            LoadingRowsView(count: 5)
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
                ScrollView {
                    resultRows(search)
                }
            }
        }
    }

    @ViewBuilder
    private var idleContent: some View {
        let history = session.preferences.recentSearches

        if history.isEmpty {
            StateHintView(
                symbol: "magnifyingglass",
                title: "搜点什么",
                message: "歌名、歌手、专辑都能搜。"
            )
        } else {
            ScrollView {
                recentSearchesBlock(history)
            }
        }
    }

    private func recentSearchesBlock(_ history: [String]) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            TonicSectionHeader(eyebrow: "HISTORY", title: "最近搜索") {
                Button("清空") {
                    TonicHaptics.tap()
                    session.clearSearchHistory()
                }
                .buttonStyle(TonicPressableButtonStyle(pressedScale: 0.92))
                .font(.caption.weight(.medium))
                .foregroundStyle(TonicColor.inkSecondary)
            }

            TonicFlowLayout(horizontalSpacing: 8, verticalSpacing: 8) {
                ForEach(history, id: \.self) { keyword in
                    Button {
                        TonicHaptics.tap()
                        session.runSearch(keyword)
                    } label: {
                        TonicPillBadge(keyword)
                    }
                    .buttonStyle(TonicPressableButtonStyle(pressedScale: 0.94))
                }
            }

            Spacer(minLength: 0)
        }
        .padding(TonicMetrics.pagePadding)
        .tonicReadableWidth()
    }

    private func resultRows(_ search: SearchModel) -> some View {
        LazyVStack(spacing: 0) {
            HStack(spacing: 6) {
                Text("\(search.total) TRACKS")
                Text("·")
                Text(String(format: "%.2fs", search.elapsed))
                Spacer()
            }
            .tonicEyebrowStyle(color: TonicColor.inkTertiary)
            .padding(.top, 12)
            .padding(.bottom, 8)

            ForEach(Array(search.results.enumerated()), id: \.element.id) { index, song in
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
                if index < search.results.count - 1 {
                    TonicHairline(leadingInset: TonicMetrics.coverSize + TonicMetrics.rowSpacing)
                }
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
                    .padding(.vertical, 14)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(TonicColor.inkSecondary)
                .onAppear { search.loadMore() }
            }
        }
        .padding(.horizontal, TonicMetrics.pagePadding)
        .padding(.bottom, 16)
        .tonicReadableWidth()
    }
}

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
