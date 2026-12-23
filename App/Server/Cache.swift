import Foundation

/// The chat list and the models from last time, so the app is there at once.
/// Readable only while the phone is unlocked, not in backups, and gone after signing out.
enum Cache {
    private static let folder = URL.applicationSupportDirectory.appending(path: "Cache")

    static func load<Value: Decodable>(_ name: String) -> Value? {
        (try? Data(contentsOf: folder.appending(path: name))).flatMap { try? JSONDecoder().decode(Value.self, from: $0) }
    }

    static func save<Value: Encodable>(_ value: Value, _ name: String) {
        guard let data = try? JSONEncoder().encode(value) else { return }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var place = folder, values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? place.setResourceValues(values)
        try? data.write(to: folder.appending(path: name), options: [.atomic, .completeFileProtection])
    }

    static func clear() {
        try? FileManager.default.removeItem(at: folder)
        // From the versions that showed the web page.
        try? FileManager.default.removeItem(at: URL.applicationSupportDirectory.appending(path: "LastLook"))
    }
}
