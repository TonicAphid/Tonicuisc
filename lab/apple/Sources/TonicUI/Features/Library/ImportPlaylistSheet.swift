import SwiftUI
import TonicCore
import TonicDesign

#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// 「从其他 App 导入歌单」面板（当前支持 QQ 音乐公开歌单）。
///
/// 服务端把导入拆成「提交任务 + 轮询进度」：逐首搜索匹配要一两分钟，不能一次请求
/// 干等。这里负责提交、轮询、取消，并把没匹配上的歌单独列出来——不静默丢歌。
struct ImportPlaylistSheet: View {
    @Environment(AppSession.self) private var session
    @Environment(\.dismiss) private var dismiss

    @State private var url = ""
    @State private var isPublic = false
    @State private var job: ImportJob?
    @State private var recent: [ImportJob] = []
    @State private var isLoadingRecent = false
    @State private var isSubmitting = false
    @State private var isCancelling = false
    @State private var errorMessage: String?

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider().opacity(0.4)

            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if let job {
                        jobSection(job)
                    } else {
                        formSection
                        if !recent.isEmpty {
                            recentSection
                        }
                    }

                    if let errorMessage {
                        Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(16)
            }
        }
        .frame(minWidth: 360, minHeight: 460)
        .background(TonicColor.canvas)
        .task { await loadRecent() }
        // 任务 id 变了才重启轮询；同一次任务里更新进度不会把 task 打断
        .task(id: job?.id) { await watch() }
    }

    // MARK: - 头部

    private var header: some View {
        HStack(spacing: 10) {
            Image(systemName: "square.and.arrow.down")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(TonicColor.accent)
            Text("导入歌单")
                .font(TonicFont.sectionTitle)
            Spacer()
            Button("完成") { dismiss() }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
        }
        .padding(16)
    }

    // MARK: - 新建导入

    private var formSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("把 QQ 音乐公开歌单的分享链接（或纯数字歌单 id）粘进来。服务端会拉取整张歌单，逐首匹配到可用音源后建成一个新歌单。")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 8) {
                TextField("https://y.qq.com/n/ryqq_v2/playlist/…", text: $url)
                    .textFieldStyle(.roundedBorder)
                    .tonicPlainInput()
                Button("粘贴") { pasteLink() }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }

            Toggle("导入后公开歌单", isOn: $isPublic)
                .font(.callout)

            Text("默认私密，只有自己能看到。匹配不到的曲目会单独列出来，不会静默丢歌；同一首歌也不会重复写入。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Button {
                Task { await submit() }
            } label: {
                HStack(spacing: 6) {
                    if isSubmitting {
                        ProgressView().controlSize(.small)
                    }
                    Text(isSubmitting ? "正在提交…" : "开始导入")
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(TonicColor.accent)
            .controlSize(.large)
            .disabled(isSubmitting || trimmedURL.isEmpty)
        }
    }

    // MARK: - 最近导入（服务端任务表里的）

    private var recentSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("最近导入")
                    .font(TonicFont.sectionTitle)
                if isLoadingRecent {
                    ProgressView().controlSize(.small)
                }
                Spacer()
            }

            VStack(spacing: 0) {
                ForEach(recent) { item in
                    Button {
                        open(item)
                    } label: {
                        recentRow(item)
                    }
                    .buttonStyle(.plain)

                    if item.id != recent.last?.id {
                        Divider().opacity(0.3)
                    }
                }
            }
        }
    }

    private func recentRow(_ item: ImportJob) -> some View {
        HStack(spacing: 10) {
            stateBadge(item)

            VStack(alignment: .leading, spacing: 2) {
                Text(item.sourceName.isEmpty ? "QQ 歌单 \(item.disstid)" : item.sourceName)
                    .font(.callout)
                    .lineLimit(1)
                Text(recentSubtitle(item))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            Image(systemName: "chevron.right")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.tertiary)
        }
        .padding(.vertical, 9)
        .contentShape(Rectangle())
    }

    private func recentSubtitle(_ item: ImportJob) -> String {
        if item.state == "done" {
            return "已导入 \(item.matched) / \(item.total) 首"
        }
        if item.isTerminal {
            return item.message.isEmpty ? item.stateTitle : item.message
        }
        return item.total > 0 ? "已匹配 \(item.matched) / \(item.total) 首" : "正在拉取歌单…"
    }

    // MARK: - 当前任务

    private func jobSection(_ job: ImportJob) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                AsyncCover(url: coverURL(job), size: 52)

                VStack(alignment: .leading, spacing: 3) {
                    Text(job.sourceName.isEmpty ? "正在拉取歌单…" : job.sourceName)
                        .font(.headline)
                        .lineLimit(2)
                    Text(job.url)
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                }

                Spacer(minLength: 8)

                stateBadge(job)
            }

            progressBlock(job)

            if job.state == "done" && job.matched > 0 {
                Label("已导入 \(job.matched) 首到「\(job.sourceName)」", systemImage: "checkmark.circle.fill")
                    .font(.callout)
                    .foregroundStyle(.green)
                    .fixedSize(horizontal: false, vertical: true)
            } else if !job.message.isEmpty {
                Text(job.message)
                    .font(.callout)
                    .foregroundStyle(job.state == "failed" ? .orange : .secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if !job.unmatched.isEmpty {
                unmatchedBlock(job)
            }

            actions(job)
        }
    }

    private func progressBlock(_ job: ImportJob) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ProgressView(value: job.progress)
                .tint(job.state == "failed" ? .orange : TonicColor.accent)

            HStack(spacing: 8) {
                Text(progressText(job))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 4)
                if job.total > 0 {
                    Text("\(Int((job.progress * 100).rounded()))%")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func progressText(_ job: ImportJob) -> String {
        guard job.total > 0 else {
            return job.state == "queued" ? "排队中…" : "正在拉取歌单…"
        }

        var text = "已处理 \(job.completed) / \(job.total) 首"
        if job.matched > 0 {
            text += " · 匹配 \(job.matched) 首"
        }
        if !job.unmatched.isEmpty {
            text += " · 没匹配 \(job.unmatched.count) 首"
        }
        return text
    }

    private func unmatchedBlock(_ job: ImportJob) -> some View {
        DisclosureGroup {
            VStack(alignment: .leading, spacing: 7) {
                ForEach(Array(job.unmatched.prefix(100).enumerated()), id: \.offset) { _, item in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(item.title)
                                .font(.caption)
                                .lineLimit(1)
                            if !item.artists.isEmpty {
                                Text(item.artists)
                                    .font(.caption2)
                                    .foregroundStyle(.tertiary)
                                    .lineLimit(1)
                            }
                        }

                        Spacer(minLength: 6)

                        Text(item.reason)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }

                if job.unmatched.count > 100 {
                    Text("还有 \(job.unmatched.count - 100) 首没列出来…")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }
            .padding(.top, 8)
        } label: {
            Text("没匹配到的歌（\(job.unmatched.count)）")
                .font(.callout.weight(.medium))
        }
        .tint(.secondary)
    }

    @ViewBuilder
    private func actions(_ job: ImportJob) -> some View {
        HStack(spacing: 10) {
            if job.isActive {
                Button(role: .destructive) {
                    Task { await cancel(job) }
                } label: {
                    HStack(spacing: 6) {
                        if isCancelling {
                            ProgressView().controlSize(.small)
                        }
                        Text(isCancelling ? "正在取消…" : "取消导入")
                    }
                }
                .buttonStyle(.bordered)
                .disabled(isCancelling)
            } else {
                Button("再导入一个") {
                    resetForm()
                }
                .buttonStyle(.bordered)

                Button("完成") {
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .tint(TonicColor.accent)
            }

            Spacer()
        }
    }

    private func stateBadge(_ item: ImportJob) -> some View {
        Text(item.stateTitle)
            .font(.caption2.weight(.medium))
            .foregroundStyle(stateColor(item))
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(stateColor(item).opacity(0.12), in: Capsule())
    }

    private func stateColor(_ item: ImportJob) -> Color {
        switch item.state {
        case "done":
            return .green
        case "failed":
            return .orange
        case "cancelled":
            return .secondary
        default:
            return TonicColor.accent
        }
    }

    // MARK: - 动作

    private var trimmedURL: String {
        url.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func pasteLink() {
        #if os(macOS)
        if let text = NSPasteboard.general.string(forType: .string) {
            url = text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        #else
        if let text = UIPasteboard.general.string {
            url = text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        #endif
    }

    private func submit() async {
        guard !trimmedURL.isEmpty else {
            errorMessage = "先粘贴 QQ 音乐歌单链接或歌单 id"
            return
        }

        isSubmitting = true
        errorMessage = nil
        defer { isSubmitting = false }

        do {
            job = try await session.api.importPlaylist(url: trimmedURL, isPublic: isPublic)
        } catch let error as APIError where error == .cancelled {
            return
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func cancel(_ job: ImportJob) async {
        guard !isCancelling else { return }

        isCancelling = true
        errorMessage = nil
        defer { isCancelling = false }

        do {
            self.job = try await session.api.cancelImport(id: job.id)
        } catch let error as APIError where error == .cancelled {
            return
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func open(_ item: ImportJob) {
        errorMessage = nil
        job = item
    }

    private func resetForm() {
        job = nil
        errorMessage = nil
        Task { await loadRecent() }
    }

    private func loadRecent() async {
        isLoadingRecent = true
        defer { isLoadingRecent = false }

        do {
            recent = try await session.api.recentImports(limit: 8)
            // 上次关掉面板时任务还在跑：重新打开直接接着看进度
            if job == nil, let running = recent.first(where: { $0.isActive }) {
                job = running
            }
        } catch let error as APIError where error == .cancelled {
            return
        } catch {
            // 「最近导入」只是辅助信息，拉不到不打扰用户
            Log.library.error("最近导入任务加载失败：\(error.localizedDescription, privacy: .public)")
        }
    }

    /// 轮询进度。服务端每处理完一首就更新任务，1.2 秒问一次足够。
    private func watch() async {
        guard let id = job?.id else { return }

        while !Task.isCancelled {
            guard let current = job, !current.isTerminal else { return }

            do {
                try await Task.sleep(for: .seconds(1.2))
            } catch {
                return
            }
            guard !Task.isCancelled else { return }

            do {
                job = try await session.api.importJob(id: id)
            } catch let error as APIError where error == .cancelled {
                return
            } catch {
                errorMessage = "查询导入进度失败：\(error.localizedDescription)"
                return
            }
        }
    }

    private func coverURL(_ job: ImportJob) -> URL? {
        guard !job.sourceCover.isEmpty,
              let url = URL(string: job.sourceCover),
              url.scheme != nil else { return nil }
        return url
    }
}
