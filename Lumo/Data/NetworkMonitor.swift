import Foundation
import Network

/// Whether the phone has a usable network path (NWPathMonitor), for "connect to save" vs "couldn't save".
final class NetworkMonitor: @unchecked Sendable {
    static let shared = NetworkMonitor()

    private let monitor = NWPathMonitor()
    private let lock = NSLock()
    private var satisfied = true   // optimistic until the first update

    var isOnline: Bool { lock.withLock { satisfied } }

    private init() {
        monitor.pathUpdateHandler = { [weak self] path in
            guard let self else { return }
            self.lock.withLock { self.satisfied = path.status == .satisfied }
        }
        monitor.start(queue: DispatchQueue(label: "com.syarix.lumo.network"))
    }
}
