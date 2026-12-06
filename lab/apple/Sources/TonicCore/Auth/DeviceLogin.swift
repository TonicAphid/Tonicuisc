import Foundation
import Observation

/// 设备码登录的客户端状态机。
///
/// 流程（对应后端 `auth/device_flow.py`）：
/// 1. 本机生成 `user_code` + `poll_secret`（后者只有本机知道）；
/// 2. `POST /api/device/start` 登记，拿到有效期；
/// 3. 用户去 `/login` 输入码并在网页上批准；
/// 4. 本机轮询 `POST /api/device/status`，`approved` 时**一次性**取回 API Key。
///
/// 把轮询放在这里而不是 View 里：页面切走 / 重组时不该中断登录，
/// 而且「过期倒计时」「429 退避」这类逻辑放在 View 里必然写错。
@MainActor
@Observable
public final class DeviceLogin {
    public enum Phase: Equatable, Sendable {
        case idle
        case starting
        case awaiting(DeviceChallenge)
        case authorized(DeviceCredentials)
        case failed(String)
    }

    public private(set) var phase: Phase = .idle
    /// 登录码还剩多少秒。
    public private(set) var remainingSeconds: Int = 0

    /// 换服务器 / 登录后换 Key 时由 AppSession 更新。
    public var api: TonicAPI

    private let credentials: any CredentialStore
    private let pollInterval: TimeInterval
    private var polling: Task<Void, Never>?
    private var countdown: Task<Void, Never>?

    public init(api: TonicAPI, credentials: any CredentialStore, pollInterval: TimeInterval = 2) {
        self.api = api
        self.credentials = credentials
        self.pollInterval = pollInterval
    }

    public var isBusy: Bool {
        switch phase {
        case .starting, .awaiting:
            return true
        default:
            return false
        }
    }

    /// 发起登录。`deviceName` 会显示在网页的「批准设备」列表里。
    public func begin(deviceName: String) {
        cancel()
        phase = .starting
        let handshake = DeviceHandshake(
            userCode: DeviceCodeGenerator.userCode(),
            pollSecret: DeviceCodeGenerator.pollSecret(),
            name: deviceName,
            deviceID: credentials.load()?.deviceID
        )
        polling = Task { [weak self] in
            await self?.run(handshake)
        }
    }

    public func cancel() {
        polling?.cancel()
        polling = nil
        countdown?.cancel()
        countdown = nil
        if case .awaiting = phase {
            phase = .idle
        }
    }

    /// 取走凭证之后调用，把状态清干净（凭证本身由 AppSession 保存）。
    public func reset() {
        cancel()
        phase = .idle
        remainingSeconds = 0
    }

    // MARK: - 内部

    private func run(_ handshake: DeviceHandshake) async {
        do {
            let challenge = try await api.startDeviceHandshake(handshake)
            guard !Task.isCancelled else { return }
            phase = .awaiting(challenge)
            startCountdown(seconds: challenge.expiresIn)
            Log.auth.info("设备码已生成，等待网页批准")

            var transientFailures = 0
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(pollInterval))
                guard !Task.isCancelled else { return }

                let result: DeviceAuthResult
                do {
                    result = try await api.pollDevice(challenge)
                    transientFailures = 0
                } catch let error as APIError {
                    switch error {
                    case .rateLimited(let retryAfter):
                        // 429：按服务端给的时间退避，别当成登录失败
                        try? await Task.sleep(for: .seconds(min(max(retryAfter, pollInterval), 30)))
                        continue
                    case .transport, .server(status: 500..., message: _):
                        // 一次网络抖动 / 5xx 不该让整个登录作废；连续失败太多次才放弃
                        transientFailures += 1
                        if transientFailures >= 5 { throw error }
                        try? await Task.sleep(for: .seconds(min(pollInterval * Double(transientFailures), 10)))
                        continue
                    default:
                        throw error
                    }
                }
                switch result.status {
                case .pending:
                    continue
                case .approved:
                    guard let apiKey = result.apiKey, let deviceID = result.deviceID else {
                        // approved 却拿不到 key：可能已经被别的进程领走了
                        finish(.failed("服务端没有返回设备密钥，请重新登录"))
                        return
                    }
                    Log.auth.info("设备已批准，拿到 API Key")
                    finish(.authorized(DeviceCredentials(apiKey: apiKey, deviceID: deviceID, username: result.username)))
                    return
                case .denied:
                    finish(.failed("已在网页上拒绝授权"))
                    return
                case .expired:
                    finish(.failed("登录码已过期，请重新生成"))
                    return
                case .claimed:
                    finish(.failed("这把密钥已经取走了，请重新登录"))
                    return
                case .unknown:
                    finish(.failed("服务端返回了未知的登录状态"))
                    return
                }
            }
        } catch let error as APIError where error == .cancelled {
            return
        } catch {
            finish(.failed(error.localizedDescription))
        }
    }

    private func finish(_ phase: Phase) {
        countdown?.cancel()
        countdown = nil
        polling = nil
        self.phase = phase
        remainingSeconds = 0
    }

    private func startCountdown(seconds: Int) {
        countdown?.cancel()
        remainingSeconds = max(seconds, 0)
        countdown = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard let self, !Task.isCancelled else { return }
                if self.remainingSeconds > 0 {
                    self.remainingSeconds -= 1
                }
            }
        }
    }
}
