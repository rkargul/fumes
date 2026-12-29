import Foundation
import Network

/// Watches connectivity so the app can refresh when the network returns and
/// label data as offline while it is gone.
public final class NetworkMonitor: @unchecked Sendable {
    private let monitor = NWPathMonitor()
    private let queue = DispatchQueue(label: "com.fumes.network-monitor")
    private let lock = NSLock()
    private var _isOnline = true
    private var onRestored: (@Sendable () -> Void)?

    public var isOnline: Bool {
        lock.lock()
        defer { lock.unlock() }
        return _isOnline
    }

    public init() {}

    /// For tests: a monitor that is never started keeps this value.
    init(initiallyOnline: Bool) {
        _isOnline = initiallyOnline
    }

    /// - Parameter onRestored: called on the transition from offline to online
    ///   only, never on every path update.
    public func start(onRestored: @escaping @Sendable () -> Void) {
        lock.lock()
        self.onRestored = onRestored
        lock.unlock()

        monitor.pathUpdateHandler = { [weak self] path in
            self?.update(online: path.status == .satisfied)
        }
        monitor.start(queue: queue)
    }

    /// Internal so tests can take the network away and give it back.
    func update(online: Bool) {
        lock.lock()
        let wasOnline = _isOnline
        _isOnline = online
        let callback = self.onRestored
        lock.unlock()

        if online && !wasOnline {
            Log.network.info("Network restored")
            callback?()
        } else if !online && wasOnline {
            Log.network.info("Network lost")
        }
    }

    public func stop() {
        monitor.cancel()
    }
}
