import Foundation
import Network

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
