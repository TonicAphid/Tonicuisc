import Foundation
import Network

/// 当前网络是不是「计费」的：蜂窝、个人热点，或者用户开了「低数据模式」。
///
/// 缓存会把整首歌拉下来，而用户在蜂窝网络下可能只听了十几秒就切走——
/// 计费网络下默认不缓存，只按需流式播放，流量花在听的那部分上。
public final class NetworkCondition: @unchecked Sendable {
    private let monitor = NWPathMonitor()
    private let lock = NSLock()
    private var metered = false

    public init() {
        monitor.pathUpdateHandler = { [weak self] path in
            self?.update(path)
        }
        monitor.start(queue: DispatchQueue(label: "com.tonicuisc.network-condition"))
    }

    deinit {
        monitor.cancel()
    }

    public var isMetered: Bool {
        // 直接读当前路径：回调还没来得及触发的启动瞬间，缓存的 `metered` 还是初始值 false，
        // 蜂窝网络下第一首歌会被当成「不计费」而整首缓存。
        let path = monitor.currentPath
        return path.isExpensive || path.isConstrained
    }

    private func update(_ path: NWPath) {
        lock.lock()
        metered = path.isExpensive || path.isConstrained
        lock.unlock()
    }
}
