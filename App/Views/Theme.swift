import SwiftUI
import UIKit

/// The same colours as the website.
enum Theme {
    static let page = color(0x1F1F1F, 0xF5F4EF)
    static let side = color(0x191919, 0xEFEDE6)
    static let box = color(0x2B2B2B, 0xFFFFFF)
    static let bubble = color(0x303030, 0xE9E6DC)
    static let code = color(0x191919, 0xFDFCF9)
    static let line = color(0x404040, 0xDAD7CC)
    static let text = color(0xEFEFEF, 0x1F1E1C)
    static let soft = color(0xB0B0B0, 0x6B6A65)
    static let accent = color(0xD97757, 0xC6613F)
    static let codeText = color(0xE58F6F, 0xB3512F)
    static let link = color(0x6AABF1, 0x2B6CB8)
    static let good = color(0x7FB069, 0x4F7A36)
    static let bad = color(0xE5786D, 0xB3423A)
    static let string = color(0xA3C585, 0x4F7A36)
    static let number = color(0xE0A84E, 0xA86A12)

    private static func color(_ dark: UInt32, _ light: UInt32) -> Color {
        Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? UIColor(hex: dark) : UIColor(hex: light) })
    }

    static let reading = Font.system(.body, design: .serif)
    static let mono = Font.system(.footnote, design: .monospaced)
}

extension UIColor {
    convenience init(hex: UInt32) {
        self.init(red: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: 1)
    }
}

/// The little star. It turns and breathes while the AI works.
struct Spark: View {
    var size: CGFloat = 22
    var working = false
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        Group {
            if working && !still {
                TimelineView(.animation(minimumInterval: 1 / 30)) { clock in
                    let time = clock.date.timeIntervalSinceReferenceDate
                    star.rotationEffect(.degrees(time.truncatingRemainder(dividingBy: 6) * 60)).scaleEffect(0.9 + 0.1 * sin(time * 4))
                }
            } else {
                star
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }

    private var star: some View {
        ZStack {
            ForEach(0..<4, id: \.self) { arm in
                Capsule().fill(Theme.accent).frame(width: size * 0.15, height: size).rotationEffect(.degrees(Double(arm) * 45))
            }
        }
    }
}

/// A round button like the ones on top of the page.
struct RoundButton: View {
    let symbol: String
    let label: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(Theme.text)
                .frame(width: 44, height: 44)
                .contentShape(Circle())
        }
        .accessibilityLabel(label)
    }
}

/// Copies, and shows for a moment that it did.
struct CopyButton: View {
    let text: String
    @State private var copied = false

    var body: some View {
        Button {
            UIPasteboard.general.string = text
            copied = true
            Task {
                try? await Task.sleep(for: .seconds(1.5))
                copied = false
            }
        } label: {
            Image(systemName: copied ? "checkmark" : "doc.on.doc")
                .font(.footnote)
                .foregroundStyle(copied ? Theme.good : Theme.soft)
                .frame(width: 34, height: 30)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(copied ? "Copied" : "Copy")
    }
}
