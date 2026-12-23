import SwiftUI

/// The chat, with the list of chats behind it on the left.
struct RootView: View {
    @State private var app: AppModel
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityReduceMotion) private var still
    @AppStorage("letters") private var letters = Letters.plain
    @State private var open = false
    @State private var drag: CGFloat = 0
    @State private var settings = false

    init(server: Server) { _app = State(initialValue: AppModel(server: server)) }

    var body: some View {
        GeometryReader { space in
            let width = min(330, space.size.width * 0.85)
            let shift = min(max((open ? width : 0) + drag, 0), width)
            let corner = 46 * shift / width
            ZStack(alignment: .leading) {
                Sidebar(close: { move(false) }, settings: { settings = true })
                    .frame(width: width)
                    .offset(x: (shift - width) * 0.3)
                    .accessibilityHidden(!open)
                ChatPage(chat: app.current, menu: { move(true) })
                    .id(app.current.id)
                    .accessibilityHidden(open)
                    .overlay {
                        Color.black.opacity(0.3 * shift / width)
                            .ignoresSafeArea()
                            .allowsHitTesting(open)
                            .onTapGesture { move(false) }
                            .accessibilityHidden(true)
                    }
                    // Like a card that is pushed aside.
                    .mask { RoundedRectangle(cornerRadius: corner, style: .continuous).ignoresSafeArea() }
                    .overlay {
                        RoundedRectangle(cornerRadius: corner, style: .continuous)
                            .stroke(Theme.line.opacity(shift > 0 ? 1 : 0), lineWidth: 1)
                            .ignoresSafeArea()
                            .allowsHitTesting(false)
                    }
                    .offset(x: shift)
            }
            .simultaneousGesture(swipe(width))
        }
        .background(Theme.side.ignoresSafeArea())
        .environment(app)
        .tint(Theme.accent)
        .environment(\.letters, letters.design)
        .sheet(isPresented: $settings) { SettingsView().environment(app) }
        .alert("That didn't work", isPresented: Binding(get: { app.problem != nil }, set: { if !$0 { app.problem = nil } })) {
            Button("OK") {}
        } message: { Text(app.problem ?? "") }
        .task {
            app.start()
            var first = true
            for await path in NetworkChanges.paths() {
                if !first, path.status == .satisfied { app.recheck() }
                first = false
            }
        }
        .onChange(of: phase) { _, now in
            switch now {
            case .active: app.start()
            case .background: app.pause()
            default: break
            }
        }
        .onDisappear { app.pause() }
    }

    private func move(_ to: Bool) {
        if to { UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil) }
        withAnimation(still ? nil : .snappy(duration: 0.28)) {
            open = to
            drag = 0
        }
    }

    /// Opens from the left edge only, so code can still be pushed sideways.
    private func swipe(_ width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 15)
            .onChanged { value in
                guard open || value.startLocation.x < 28, abs(value.translation.width) > abs(value.translation.height) || drag != 0 else { return }
                drag = value.translation.width
            }
            .onEnded { value in
                guard drag != 0 else { return }
                let end = (open ? width : 0) + value.predictedEndTranslation.width
                move(end > width / 2)
            }
    }
}
