import SwiftUI
import TonicCore
import TonicDesign

/// 选择一个歌单并把指定歌曲加入其中。
struct AddToPlaylistSheet: View {
    @Environment(AppSession.self) private var session
    @Environment(\.dismiss) private var dismiss

    let song: Song

    @State private var playlists: [Playlist] = []
    @State private var loading = true
    @State private var errorMessage: String?
    @State private var actionError: String?
    @State private var busyID: String?

    var body: some View {
        NavigationStack {
            Group {
                if !session.isAuthenticated {
                    StateHintView(
                        symbol: "lock",
                        title: "请先登录",
                        message: "登录后就可以把喜欢的歌收进自己的歌单。"
                    )
                } else if loading && playlists.isEmpty {
                    LoadingRowsView(count: 4)
                } else if let errorMessage, playlists.isEmpty {
                    StateHintView(
                        symbol: "wifi.exclamationmark",
                        title: "歌单加载失败",
                        message: errorMessage,
                        actionTitle: "重试"
                    ) {
                        Task { await load() }
                    }
                } else if playlists.isEmpty {
                    StateHintView(
                        symbol: "music.note.list",
                        title: "还没有歌单",
                        message: "先去「列表」页点右上角「+」新建一个歌单吧。"
                    )
                } else {
                    List(playlists) { playlist in
                        Button {
                            Task { await add(to: playlist) }
                        } label: {
                            HStack(spacing: 12) {
                                AsyncCover(url: playlist.coverURL, size: 46)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(playlist.displayName)
                                        .font(.body.weight(.medium))
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                    Text("\(playlist.count) 首歌曲")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                if busyID == playlist.id {
                                    ProgressView().controlSize(.small)
                                } else {
                                    Image(systemName: "plus.circle")
                                        .foregroundStyle(TonicColor.accent)
                                }
                            }
                            .padding(.vertical, 4)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(busyID != nil)
                        .listRowBackground(Color.clear)
                    }
                    .listStyle(.plain)
                    .scrollContentBackground(.hidden)
                }
            }
            .background(TonicColor.canvas)
            .navigationTitle("加入歌单")
            .tonicInlineTitle()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
            .task { await load() }
            .alert("添加失败", isPresented: Binding(
                get: { actionError != nil },
                set: { if !$0 { actionError = nil } }
            )) {
                Button("知道了", role: .cancel) { actionError = nil }
            } message: {
                Text(actionError ?? "")
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func load() async {
        guard session.isAuthenticated else {
            loading = false
            return
        }
        loading = true
        errorMessage = nil
        do {
            playlists = try await session.api.myPlaylists()
        } catch {
            errorMessage = error.localizedDescription
        }
        loading = false
    }

    private func add(to playlist: Playlist) async {
        busyID = playlist.id
        do {
            _ = try await session.api.addToPlaylist(playlistID: playlist.id, songID: song.id)
            TonicHaptics.tap()
            dismiss()
        } catch {
            actionError = error.localizedDescription
            busyID = nil
        }
    }
}
