import SwiftUI

/// Who stands on the message box. The same ones as on the website.
enum MascotStyle: String, CaseIterable, Identifiable {
    case snowman, plain, winter, wizard

    var id: String { rawValue }
    var outfit: String { self == .winter || self == .wizard ? rawValue : "none" }

    var name: String {
        switch self {
        case .snowman: "Claude and the snowman"
        case .plain: "Just Claude"
        case .winter: "Winter Claude"
        case .wizard: "Wizard Claude"
        }
    }

    var about: String {
        switch self {
        case .snowman: "The two of them, side by side."
        case .plain: "Only him, just standing there."
        case .winter: "A fluffy blue hat, a scarf and mittens."
        case .wizard: "A pointed hat with stars, and a long beard."
        }
    }
}

enum MascotTime: String, CaseIterable, Identifiable {
    case tap, always, surprise

    var id: String { rawValue }
    var name: String { switch self { case .tap: "Only when tapped"; case .always: "Always"; case .surprise: "Surprise me" } }

    var about: String {
        switch self {
        case .tap: "He stands still until you tap him."
        case .always: "He does it again and again, with a pause in between."
        case .surprise: "Now and then he does something random. Tap him for the one you picked above."
        }
    }
}

/// What the person picked. Kept on this phone.
struct MascotSettings: DynamicProperty {
    @AppStorage("mascot-on") var isOn = true
    @AppStorage("mascot-outfit") var outfit = "none"
    @AppStorage("mascot-snowman") var snowman = true
    @AppStorage("mascot-action") var action = "dance"
    @AppStorage("mascot-time") var time = MascotTime.tap
    @AppStorage("mascot-gap") var gap = 5

    var style: MascotStyle { MascotStyle.allCases.first { $0.outfit == outfit && (outfit != "none" || ($0 == .snowman) == snowman) } ?? .snowman }

    func pick(_ style: MascotStyle) {
        outfit = style.outfit
        snowman = style == .snowman
        isOn = true
    }
}

/// One thing he can do. A step is a picture and how long it stays.
struct MascotAction: Decodable, Identifiable {
    let id, title, about: String
    let rest, pace, idle: Int
    let steps: [[Int]]
    let loop, alone: [[Int]]?
}

/// The drawings, made from the website's by ci/mascot.cjs.
@MainActor
enum MascotReel {
    static let wide = 58, high = 52
    static let actions: [MascotAction] = read("mascot-actions") ?? []
    /// When the next surprise in a chat comes. It stays the same when another chat is opened.
    static var due: Date?
    private static var kept: [String: [[Int]]] = [:]

    static func pictures(outfit: String, snowman: Bool) -> [[Int]] {
        let name = "mascot-\(outfit)-\(snowman ? "snowman" : "alone")"
        if let known = kept[name] { return known }
        let pictures: [[Int]] = read(name) ?? []
        kept[name] = pictures
        return pictures
    }

    private static func read<Value: Decodable>(_ name: String) -> Value? {
        guard let url = Bundle.main.url(forResource: name, withExtension: "json"), let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(Value.self, from: data)
    }
}

/// One picture of him, drawn from plain blocks.
struct MascotPicture: View {
    let outfit: String
    let snowman: Bool
    var number = 0
    var scale: CGFloat = 1

    var body: some View {
        let pictures = MascotReel.pictures(outfit: outfit, snowman: snowman)
        let blocks = pictures.indices.contains(number) ? pictures[number] : []
        let size = scale
        Canvas { canvas, _ in
            for start in stride(from: 0, to: blocks.count - 4, by: 5) {
                let box = CGRect(x: CGFloat(blocks[start + 1]) * size, y: CGFloat(blocks[start + 2]) * size, width: CGFloat(blocks[start + 3]) * size, height: CGFloat(blocks[start + 4]) * size)
                canvas.fill(Path(box), with: .color(Color(uiColor: UIColor(hex: UInt32(blocks[start])))))
            }
        }
        .frame(width: CGFloat(MascotReel.wide) * scale, height: CGFloat(MascotReel.high) * scale)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Him in motion. Tap him and he does his thing.
struct Mascot: View {
    /// On his settings page he always shows what was picked.
    var isPreview = false
    var scale: CGFloat = 1
    var settings = MascotSettings()
    @Environment(\.scenePhase) private var phase
    @State private var number = 0
    @State private var isPlaying = false
    @State private var taps = 0
    @State private var seen = 0

    init(isPreview: Bool = false, scale: CGFloat = 1) {
        self.isPreview = isPreview
        self.scale = scale
    }

    private struct Plan: Equatable { var action: String; var time: MascotTime; var gap: Int; var alone: Bool; var taps: Int; var awake: Bool }

    var body: some View {
        MascotPicture(outfit: settings.outfit, snowman: settings.snowman, number: number, scale: scale)
            // Only where he stands, not the room above him for jumps.
            .overlay(alignment: .bottom) {
                Button { if !isPlaying { taps += 1 } } label: { Color.clear.frame(height: 38 * scale).contentShape(Rectangle()) }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Say hi to Claude")
                    .accessibilityIdentifier("mascot")
            }
            .task(id: Plan(action: settings.action, time: settings.time, gap: settings.gap, alone: !settings.snowman, taps: taps, awake: phase == .active)) {
                // Ends with an error when something else was picked, and then starts again with that.
                try? await live()
            }
    }

    private func live() async throws {
        let tapped = taps != seen
        seen = taps
        isPlaying = false
        guard phase == .active, let action = MascotReel.actions.first(where: { $0.id == settings.action }) ?? MascotReel.actions.first else { return }
        let repeats = settings.time == .always || (isPreview && settings.time == .tap)
        let idle = repeats ? action.idle : 0
        number = idle
        if tapped {
            try await play(action, again: false)
            number = idle
            if repeats { try await pause(action.rest) }
        } else if repeats {
            try await pause(400)
        }
        while repeats {
            try await play(action, again: true)
            number = idle
            try await pause(action.rest)
        }
        var last = ""
        while settings.time == .surprise {
            if isPreview {
                try await pause(1500)
            } else {
                let due = MascotReel.due ?? Date.now.addingTimeInterval(60 * Double.random(in: 1...Double(max(settings.gap, 2))))
                MascotReel.due = due
                try await pause(max(3000, Int(due.timeIntervalSinceNow * 1000)))
                MascotReel.due = nil
            }
            guard let next = MascotReel.actions.filter({ $0.id != "stand" && $0.id != last }).randomElement() else { return }
            last = next.id
            try await play(next, again: false)
            number = 0
        }
    }

    private func play(_ action: MascotAction, again: Bool) async throws {
        isPlaying = true
        let steps = (settings.snowman ? nil : action.alone) ?? (again ? action.loop : nil) ?? action.steps
        for step in steps where step.count == 2 {
            number = step[0]
            // Repeating is a bit slower than a tap: calmer, and less to draw.
            try await pause((again ? 150 : action.pace) * step[1])
        }
        isPlaying = false
    }

    private func pause(_ milliseconds: Int) async throws { try await Task.sleep(for: .milliseconds(milliseconds)) }
}

/// Where he is picked, and what he does.
struct MascotPage: View {
    var settings = MascotSettings()

    var body: some View {
        List {
            Section {
                VStack(spacing: 0) {
                    if settings.isOn {
                        Mascot(isPreview: true, scale: 2)
                        Rectangle().fill(Theme.line).frame(width: 180, height: 2)
                    }
                    Text(settings.isOn ? "Tap him to see it again." : "He is hidden.").font(.footnote).foregroundStyle(Theme.soft).padding(.top, 12)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
            }
            .listRowBackground(Theme.box)
            Section("Mascot") {
                ForEach(MascotStyle.allCases) { style in
                    line(style.name, style.about, on: settings.style == style) { settings.pick(style) } picture: {
                        MascotPicture(outfit: style.outfit, snowman: style == .snowman)
                    }
                }
            }
            .listRowBackground(Theme.box)
            Section("What Claude does") {
                ForEach(MascotReel.actions) { action in
                    line(action.title, action.about, on: settings.action == action.id) { settings.action = action.id } picture: { EmptyView() }
                }
            }
            .listRowBackground(Theme.box)
            Section("When") {
                ForEach(MascotTime.allCases) { time in
                    line(time.name, time.about, on: settings.time == time) { settings.time = time } picture: { EmptyView() }
                }
                if settings.time == .surprise {
                    Picker("How often", selection: settings.$gap) {
                        ForEach([2, 5, 10], id: \.self) { Text("1 to \($0) minutes").tag($0) }
                    }
                    .tint(Theme.soft)
                }
            }
            .listRowBackground(Theme.box)
            Section("Who is there") {
                Toggle("Show the mascot", isOn: settings.$isOn)
                Toggle("Show the snowman", isOn: settings.$snowman).disabled(!settings.isOn)
            }
            .tint(Theme.accent)
            .listRowBackground(Theme.box)
        }
        .scrollContentBackground(.hidden)
        .background(Theme.page)
        .navigationTitle("Mascot")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: settings.gap) { MascotReel.due = nil }
    }

    private func line<Picture: View>(_ title: String, _ about: String, on: Bool, _ pick: @escaping () -> Void, @ViewBuilder picture: () -> Picture) -> some View {
        Button(action: pick) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).foregroundStyle(Theme.text)
                    Text(about).font(.footnote).foregroundStyle(Theme.soft)
                }
                .multilineTextAlignment(.leading)
                Spacer(minLength: 0)
                picture()
                Image(systemName: "checkmark").font(.footnote.weight(.semibold)).foregroundStyle(Theme.accent).opacity(on ? 1 : 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}
