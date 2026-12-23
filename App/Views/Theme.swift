import SwiftUI
import UIKit

/// Claude's colours.
enum Theme {
    static let page = color(0x1A1A1A, 0xF5F4EF)
    static let side = color(0x151515, 0xEFEDE6)
    static let box = color(0x262626, 0xFFFFFF)
    static let bubble = color(0x2B2B2B, 0xE9E6DC)
    /// The message box and what sits in it.
    static let field = color(0x0F0F0F, 0xFFFFFF)
    static let chip = color(0x242424, 0xF0EEE6)
    static let code = color(0x141414, 0xFDFCF9)
    static let line = color(0x383838, 0xDAD7CC)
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

/// Light, dark, or as the phone is set.
enum Look: String, CaseIterable {
    case system, light, dark
    var name: String { switch self { case .system: "Automatic"; case .light: "Light"; case .dark: "Dark" } }

    /// Set on the whole window, so open sheets, menus and the keyboard change with it.
    @MainActor
    static func apply(_ look: Look, animated: Bool = false) {
        let style: UIUserInterfaceStyle = switch look { case .system: .unspecified; case .light: .light; case .dark: .dark }
        let windows = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows)
        for window in windows where window.overrideUserInterfaceStyle != style {
            if animated {
                UIView.transition(with: window, duration: 0.25, options: .transitionCrossDissolve) { window.overrideUserInterfaceStyle = style }
            } else {
                window.overrideUserInterfaceStyle = style
            }
        }
    }
}

/// The letters answers are written in.
enum Letters: String, CaseIterable {
    case plain, book
    var name: String { self == .plain ? "Standard" : "Book" }
    var design: Font.Design { self == .plain ? .default : .serif }
}

extension EnvironmentValues {
    @Entry var letters = Font.Design.default
}

/// The two uneven lines that open the chat list.
struct MenuIcon: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Capsule().frame(width: 18, height: 2)
            Capsule().frame(width: 12, height: 2)
        }
        .foregroundStyle(Theme.text)
    }
}

/// A round button like the ones on top of the page.
struct RoundButton<Icon: View>: View {
    let label: String
    let action: () -> Void
    @ViewBuilder let icon: Icon

    var body: some View {
        Button(action: action) { icon.frame(width: 44, height: 44).contentShape(Circle()) }
            .buttonStyle(Press())
            .background(Theme.field.opacity(0.55), in: Circle())
            .overlay { Circle().stroke(Theme.line.opacity(0.7), lineWidth: 0.5) }
            .accessibilityLabel(label)
    }
}

extension RoundButton where Icon == AnyView {
    init(symbol: String, label: String, action: @escaping () -> Void) {
        self.init(label: label, action: action) {
            AnyView(Image(systemName: symbol).font(.system(size: 17, weight: .regular)).foregroundStyle(Theme.text))
        }
    }
}

/// Gives a little under the finger.
struct Press: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.6 : 1)
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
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
            Image(systemName: copied ? "checkmark" : "square.on.square")
                .font(.system(size: 15))
                .foregroundStyle(copied ? Theme.good : Theme.soft)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 38, height: 34)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(copied ? "Copied" : "Copy")
    }
}
