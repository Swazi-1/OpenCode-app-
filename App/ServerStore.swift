import Foundation
import Observation
import Security

/// The saved server. The password is not in here: it lives in the Keychain.
struct Server: Codable, Hashable {
    var home: URL
    /// Optional second address, used when the first one does not answer.
    var away: URL?
    var username: String
}

@Observable
final class ServerStore {
    private(set) var server: Server?
    private let defaults: UserDefaults
    private static let key = "server"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        // Lets the tests begin at the first screen.
        if ProcessInfo.processInfo.arguments.contains("-reset") {
            defaults.removeObject(forKey: Self.key)
            Keychain.password = nil
        }
        if let data = defaults.data(forKey: Self.key) {
            server = try? JSONDecoder().decode(Server.self, from: data)
        }
    }

    func save(_ server: Server, password: String) {
        Keychain.password = password
        defaults.set(try? JSONEncoder().encode(server), forKey: Self.key)
        self.server = server
    }

    func forget() {
        Keychain.password = nil
        defaults.removeObject(forKey: Self.key)
        server = nil
    }
}

enum Keychain {
    private static let query: [CFString: Any] = [
        kSecClass: kSecClassGenericPassword,
        kSecAttrService: "opencode-server",
        kSecAttrAccount: "password",
    ]

    static var password: String? {
        get {
            var item: CFTypeRef?
            let read = query.merging([kSecReturnData: true]) { $1 }
            guard SecItemCopyMatching(read as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return nil }
            return String(data: data, encoding: .utf8)
        }
        set {
            SecItemDelete(query as CFDictionary)
            guard let newValue else { return }
            let add = query.merging([
                kSecValueData: Data(newValue.utf8),
                // Readable only on this phone, never copied to another one through a backup.
                kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
            ]) { $1 }
            SecItemAdd(add as CFDictionary, nil)
        }
    }
}
