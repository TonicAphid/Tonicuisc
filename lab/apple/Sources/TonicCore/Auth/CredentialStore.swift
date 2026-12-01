import Foundation
import Security

/// 凭证存储。
///
/// 抽出协议是为了两件事：**预览 / 单测**能塞内存实现，以及以后想换成
/// 「iCloud 钥匙串同步」时不用改调用方。
public protocol CredentialStore: Sendable {
    func load() -> DeviceCredentials?
    func save(_ credentials: DeviceCredentials)
    func clear()
}

/// Keychain 实现。
///
/// API Key 是长期凭证，**只能放钥匙串**：UserDefaults 是明文 plist，越狱/备份都能翻出来。
public struct KeychainCredentialStore: CredentialStore {
    private let service: String
    private let account: String

    public init(service: String = "com.tonicuisc.app.credentials", account: String = "device") {
        self.service = service
        self.account = account
    }

    public func load() -> DeviceCredentials? {
        var query = baseQuery
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess, let data = item as? Data else { return nil }
        return try? JSONDecoder().decode(DeviceCredentials.self, from: data)
    }

    public func save(_ credentials: DeviceCredentials) {
        guard let data = try? JSONEncoder().encode(credentials) else {
            Log.auth.error("凭证编码失败，未写入钥匙串")
            return
        }

        let attributes: [String: Any] = [kSecValueData as String: data]
        let updateStatus = SecItemUpdate(baseQuery as CFDictionary, attributes as CFDictionary)
        guard updateStatus == errSecItemNotFound else {
            if updateStatus != errSecSuccess {
                Log.auth.error("更新钥匙串失败：\(updateStatus)")
            }
            return
        }

        var insert = baseQuery
        insert[kSecValueData as String] = data
        #if os(iOS)
        // 「首次解锁后可读」：后台播放 / 锁屏时也要能拿到 key。
        insert[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        #endif
        let addStatus = SecItemAdd(insert as CFDictionary, nil)
        if addStatus != errSecSuccess {
            Log.auth.error("写入钥匙串失败：\(addStatus)")
        }
    }

    public func clear() {
        let status = SecItemDelete(baseQuery as CFDictionary)
        if status != errSecSuccess && status != errSecItemNotFound {
            Log.auth.error("清除钥匙串失败：\(status)")
        }
    }

    private var baseQuery: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
    }
}

/// 只在预览和单元测试里用。
public final class InMemoryCredentialStore: CredentialStore, @unchecked Sendable {
    private let lock = NSLock()
    private var credentials: DeviceCredentials?

    public init(_ credentials: DeviceCredentials? = nil) {
        self.credentials = credentials
    }

    public func load() -> DeviceCredentials? {
        lock.lock()
        defer { lock.unlock() }
        return credentials
    }

    public func save(_ credentials: DeviceCredentials) {
        lock.lock()
        defer { lock.unlock() }
        self.credentials = credentials
    }

    public func clear() {
        lock.lock()
        defer { lock.unlock() }
        credentials = nil
    }
}
