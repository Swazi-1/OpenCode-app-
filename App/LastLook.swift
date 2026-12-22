import UIKit

/// How the page looked when the app was last left. Shown at the next start until the real page is drawn.
/// It can show a chat, so the file can only be read while the phone is unlocked, and signing out deletes it.
@MainActor
enum LastLook {
    private static let folder = URL.applicationSupportDirectory.appending(path: "LastLook")
    private static var file: URL { folder.appending(path: "screen.png") }
    private static let pageKey = "lastPage", colorKey = "lastColor"

    static var picture: UIImage? { (try? Data(contentsOf: file)).flatMap { UIImage(data: $0, scale: UIScreen.main.scale) } }
    static var page: URL? { UserDefaults.standard.url(forKey: pageKey) }

    static var color: UIColor? {
        guard let parts = UserDefaults.standard.array(forKey: colorKey) as? [Double], parts.count == 3 else { return nil }
        return UIColor(red: parts[0], green: parts[1], blue: parts[2], alpha: 1)
    }

    static func save(_ picture: UIImage, page: URL?, color: UIColor?) {
        UserDefaults.standard.set(page, forKey: pageKey)
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0
        if let color, color.getRed(&red, green: &green, blue: &blue, alpha: nil) {
            UserDefaults.standard.set([Double(red), Double(green), Double(blue)], forKey: colorKey)
        }
        guard let data = picture.pngData() else { return }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? data.write(to: file, options: [.atomic, .completeFileProtection])
        // Not into backups.
        var place = folder, values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? place.setResourceValues(values)
    }

    static func forget() {
        try? FileManager.default.removeItem(at: folder)
        UserDefaults.standard.removeObject(forKey: pageKey)
        UserDefaults.standard.removeObject(forKey: colorKey)
    }
}
