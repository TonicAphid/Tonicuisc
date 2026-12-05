import CarPlay

/// CarPlay 场景。
///
/// 音频 App 在车机上主要就两件事：现在播放（封面 / 第一行标题 / 第二行歌词）和控制键。
/// 这两样都不是这个类提供的——
/// - 标题与歌词走 `MPNowPlayingInfoCenter`（见 `AudioPlayer.updateNowPlaying`）；
/// - 播放 / 上一首 / 下一首走 `MPRemoteCommandCenter`（见 `NowPlayingCenter`）。
///
/// 所以这里只要把 `CPNowPlayingTemplate` 立成根模板，车机渲染的就是同一份元数据。
///
/// ⚠️ 真车要连上，必须由 Apple 授予 `com.apple.developer.carplay-audio` 权限并配上
/// 对应的 provisioning profile；拿不到这个权限时这段代码不会被执行，但也无害。
final class CarPlaySceneDelegate: UIResponder, CPTemplateApplicationSceneDelegate {
    private var interfaceController: CPInterfaceController?

    func templateApplicationScene(
        _ templateApplicationScene: CPTemplateApplicationScene,
        didConnect interfaceController: CPInterfaceController
    ) {
        self.interfaceController = interfaceController
        interfaceController.setRootTemplate(CPNowPlayingTemplate.shared, animated: false)
    }

    func templateApplicationScene(
        _ templateApplicationScene: CPTemplateApplicationScene,
        didDisconnectInterfaceController interfaceController: CPInterfaceController
    ) {
        self.interfaceController = nil
    }
}
