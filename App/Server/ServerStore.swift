import Foundation
import Observation
import Security

/// The saved server. The password is not in here: it lives in the Keychain.
struct Server: Codable, Hashable {
    var home: URL
    var username: String
}

@Observable
final class ServerStore {
    private(set) var server: Server?
    private let defaults: UserDefaults
    private static let key = "server"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        // The Keychain outlives a deleted app, so a fresh install starts clean.
        // Lets the tests begin at the first screen.
        if ProcessInfo.processInfo.arguments.contains("-reset") || defaults.data(forKey: Self.key) == nil {
            defaults.removeObject(forKey: Self.key)
            Keychain.clear()
            Cache.clear()
        }
        if let data = defaults.data(forKey: Self.key) {
            server = try? JSONDecoder().decode(Server.self, from: data)
        }
    }

    func save(_ server: Server, password: String, pass: OutsidePass?) {
        if server != self.server { Self.forgetChats() }
        Keychain.password = password
        Keychain.outside = pass
        defaults.set(try? JSONEncoder().encode(server), forKey: Self.key)
        self.server = server
    }

    func forget() {
        Keychain.clear()
        Self.forgetChats()
        defaults.removeObject(forKey: Self.key)
        server = nil
    }

    /// Another server has other chats and models.
    private static func forgetChats() {
        Cache.clear()
        for key in ["model", "recentModels"] { UserDefaults.standard.removeObject(forKey: key) }
    }
}

enum Keychain {
    static var password: String? {
        get { self["password"].flatMap { String(data: $0, encoding: .utf8) } }
        set { self["password"] = newValue.map { Data($0.utf8) } }
    }

    static var outside: OutsidePass? {
        get { self["outside"].flatMap { try? JSONDecoder().decode(OutsidePass.self, from: $0) } }
        set { self["outside"] = newValue.flatMap { try? JSONEncoder().encode($0) } }
    }

    static func clear() {
        password = nil
        outside = nil
    }

    private static func query(_ account: String) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: "opencode-server", kSecAttrAccount: account]
    }

    private static subscript(account: String) -> Data? {
        get {
            var item: CFTypeRef?
            let read = query(account).merging([kSecReturnData: true]) { $1 }
            guard SecItemCopyMatching(read as CFDictionary, &item) == errSecSuccess else { return nil }
            return item as? Data
        }
        set {
            SecItemDelete(query(account) as CFDictionary)
            guard let newValue else { return }
            let add = query(account).merging([
                kSecValueData: newValue,
                // Readable only on this phone, never copied to another one through a backup.
                kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
            ]) { $1 }
            SecItemAdd(add as CFDictionary, nil)
        }
    }
}
