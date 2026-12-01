import SwiftUI
import TonicCore
import TonicUI

/// 播放命令。macOS 菜单栏和 iPad 外接键盘共用。
///
/// 快捷键刻意避开无修饰键的 `空格`：菜单快捷键的优先级高于文本输入，
/// 一旦占用空格，搜索框里就打不出空格了（而且不会有任何报错，只是不能输入）。
struct PlaybackCommands: Commands {
    let session: AppSession

    var body: some Commands {
        CommandMenu("播放") {
            Button(session.player.isPlaying ? "暂停" : "播放") {
                session.player.togglePlayPause()
            }
            .keyboardShortcut("p", modifiers: [.command, .shift])
            .disabled(session.player.current == nil)

            Button("上一首") {
                session.player.previous()
            }
            .keyboardShortcut(.leftArrow, modifiers: [.command, .option])
            .disabled(session.player.current == nil)

            Button("下一首") {
                session.player.next()
            }
            .keyboardShortcut(.rightArrow, modifiers: [.command, .option])
            .disabled(session.player.current == nil)

            Divider()

            Button("切换播放模式") {
                session.cyclePlaybackMode()
            }
            .keyboardShortcut("m", modifiers: [.command, .shift])
        }
    }
}
