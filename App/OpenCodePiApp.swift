import SwiftUI

@main
struct OpenCodePiApp: App {
    @State private var store = ServerStore()

    var body: some Scene {
        WindowGroup {
            if let server = store.server {
                RootView(server: server).id(server)
            } else {
                ConnectView()
            }
        }
        .environment(store)
    }
}
