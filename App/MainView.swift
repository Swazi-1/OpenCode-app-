import Network
import SwiftUI

/// The OpenCode page with a slim bar on top.
struct MainView: View {
    let server: Server
    @Environment(\.scenePhase) private var phase
    @Environment(ServerStore.self) private var store
    @State private var page = PageModel()
    @State private var editing = false
    @State private var confirmForget = false

    var body: some View {
        VStack(spacing: 0) {
            bar
            ZStack {
                PageView(model: page)
                    .opacity(page.state == .ready ? 1 : 0)
                    .ignoresSafeArea(.container, edges: [.bottom, .horizontal])
                if let picture = page.picture {
                    Image(uiImage: picture)
                        .resizable()
                        .ignoresSafeArea(.container, edges: [.bottom, .horizontal])
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
                switch page.state {
                case .ready: EmptyView()
                case .connecting where page.picture != nil: EmptyView()
                case .connecting:
                    ProgressView("Connecting…").accessibilityIdentifier("connecting")
                case let .failed(message):
                    ContentUnavailableView {
                        Label("Can't open OpenCode", systemImage: "wifi.exclamationmark")
                    } description: {
                        Text(message)
                    } actions: {
                        Button("Try again") { page.connect() }.buttonStyle(.borderedProminent)
                        Button("Change server") { editing = true }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Color(uiColor: page.color ?? .systemBackground).ignoresSafeArea())
        .preferredColorScheme(page.state == .ready || page.picture != nil ? page.scheme : nil)
        .sheet(isPresented: $editing, onDismiss: { if page.state != .ready { page.connect() } }) { ConnectView(editing: server) }
        .sheet(item: $page.shared) { ShareSheet(url: $0.url) }
        .confirmationDialog("Sign out and forget this server?", isPresented: $confirmForget, titleVisibility: .visible) {
            Button("Sign out", role: .destructive) {
                Task {
                    await PageModel.clearLogin()
                    store.forget()
                }
            }
        }
        .task {
            page.server = server
            page.showLastLook()
            page.connect()
            var first = true
            for await path in NetworkChanges.paths() {
                if !first, path.status == .satisfied { page.recheck() }
                first = false
            }
        }
        .onChange(of: phase) { old, now in
            if now == .active { page.recheck() }
            if old == .active, now == .inactive { page.saveLook() }
        }
    }

    private var bar: some View {
        HStack(spacing: 6) {
            Circle().fill(page.online ? .green : .orange).frame(width: 7, height: 7)
            Text(page.online ? (page.secure ? "Connected · encrypted" : page.current?.host() ?? "OpenCode") : "Reconnecting…")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer()
            Menu {
                if let fast = page.fast { Text(fast ? "Fast drawing: on" : "Fast drawing: off") }
                Button("Reload page", systemImage: "arrow.clockwise") { page.connect() }
                Button("Change server", systemImage: "server.rack") { editing = true }
                Button("Sign out", systemImage: "rectangle.portrait.and.arrow.right", role: .destructive) { confirmForget = true }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .frame(width: 44, height: 30)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("App menu")
            .accessibilityIdentifier("menu")
        }
        .padding(.leading, 16)
        .padding(.trailing, 6)
        .frame(height: 30)
    }
}

/// Fires when the phone moves between Wi-Fi and mobile data.
enum NetworkChanges {
    /// The current network first, then every change.
    static func paths() -> AsyncStream<NWPath> {
        AsyncStream { out in
            let monitor = NWPathMonitor()
            monitor.pathUpdateHandler = { out.yield($0) }
            out.onTermination = { _ in monitor.cancel() }
            monitor.start(queue: DispatchQueue(label: "network"))
        }
    }
}

struct ShareSheet: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [url], applicationActivities: nil)
    }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
