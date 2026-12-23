import SwiftUI

@main
struct OpenCodePiApp: App {
    @State private var store = ServerStore()
    @AppStorage("look") private var look = Look.system
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            Group {
                if let server = store.server {
                    RootView(server: server).id(server)
                } else {
                    ConnectView()
                }
            }
            .onAppear { Look.apply(look) }
            .onChange(of: look) { Look.apply(look, animated: true) }
            .onChange(of: phase) { Look.apply(look) }
        }
        .environment(store)
    }
}
