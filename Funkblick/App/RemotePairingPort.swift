import Foundation
import Network

/// Finds the port of the iPhone's own `_remotepairing._tcp` service, which Funkblick
/// connects to. The port changes now and then. In this order: the port that worked last time,
/// Bonjour (needs a network with multicast, so not mobile data), 49152, and finally a search
/// through all possible ports of this iPhone.
final class RemotePairingPort: @unchecked Sendable {
    static let fallback: UInt16 = UInt16(RS_RP_DEFAULT_PORT)
    private static let storeKey = "lastRemotePairingPort"

    private static let cacheLock = NSCondition()
    private static var cached: UInt16?
    private static var lastSource = "noch nicht gesucht"
    /// The remembered port answered, but no connection came of it. Do not insist on it.
    private static var distrustRemembered = false
    private static var searching = false
    private static var nextSearch = Date.distantPast
    /// The network changed during the search, so finding nothing means nothing.
    private static var outdated = false

    /// Description of the last choice, for the log ("49153 (Bonjour)").
    static var lastDescription: String { locked { lastSource } }

    static var remembered: UInt16? {
        let port = UserDefaults.standard.integer(forKey: storeKey)
        return port > 0 ? UInt16(exactly: port) : nil
    }

    private static func locked<T>(_ body: () -> T) -> T {
        cacheLock.lock(); defer { cacheLock.unlock() }
        return body()
    }

    /// Blocking; call from a background queue. `manual` > 0 wins.
    static func resolve(ip: String, manual: UInt16, timeout: TimeInterval = 4) -> UInt16 {
        if manual > 0 {
            record(manual, "manuell", cache: false)
            return manual
        }
        if let port = locked({ cached }) { return port }

        let old = remembered
        if let old, !locked({ distrustRemembered }), answers(ip: ip, port: old) {
            record(old, "wie zuletzt", cache: true)
            return old
        }
        if let port = RemotePairingPort().discover(timeout: timeout) {
            record(port, "Bonjour", cache: true)
            return port
        }
        if answers(ip: ip, port: fallback) {
            record(fallback, "Standard", cache: true)
            return fallback
        }
        if let port = search(ip: ip, wait: 10) {
            record(port, "Suche", cache: true)
            return port
        }
        record(old ?? fallback, "nicht gefunden", cache: false)
        return old ?? fallback
    }

    /// A connection over this port works: remember it for when Bonjour finds nothing.
    static func confirm(_ port: UInt16) {
        locked { distrustRemembered = false }
        if remembered != port { UserDefaults.standard.set(Int(port), forKey: storeKey) }
    }

    /// Forget the cached port so the next connection looks it up again.
    static func invalidate(failed port: UInt16? = nil) {
        locked {
            cached = nil
            if let port, port == remembered { distrustRemembered = true }
        }
    }

    /// Another network or a fresh start: look everywhere again.
    static func reset() {
        locked {
            cached = nil
            distrustRemembered = false
            nextSearch = .distantPast
            outdated = searching
        }
    }

    private static func record(_ port: UInt16, _ source: String, cache: Bool) {
        locked {
            if cache { cached = port }
            lastSource = "\(port) (\(source))"
        }
    }

    // MARK: - Without Bonjour

    /// The connection code goes through the tunnel first and then the normal way, so ask both.
    private static func answers(ip: String, port: UInt16) -> Bool {
        guard rs_port_check(ip, port, 1, 1500) != RS_PORT_OK else { return true }
        return rs_port_check(ip, port, 0, 1000) == RS_PORT_OK
    }

    /// Tries the ports services get from iOS (49152 and up) on this iPhone, only through
    /// LocalDevVPN. Runs on its own, so a caller that gives up does not end the search; its
    /// result is there for the next attempt.
    static func search(ip: String, wait: TimeInterval, force: Bool = false) -> UInt16? {
        guard LocalDevVPN.isResponsible(for: ip), LocalDevVPN.isUp(ip: ip) else { return nil }
        cacheLock.lock()
        defer { cacheLock.unlock() }
        if !searching {
            guard force || Date() >= nextSearch else { return nil }
            searching = true
            cached = nil
            Thread.detachNewThread {
                let port = rs_port_find(ip, 49152, 65535, 45_000)
                locked {
                    searching = false
                    // Without a result there is no point in trying again right away.
                    nextSearch = outdated ? .distantPast : Date().addingTimeInterval(60)
                    outdated = false
                    if port != 0 { cached = port }
                    cacheLock.broadcast()
                }
            }
        }
        let end = Date().addingTimeInterval(wait)
        while searching, cacheLock.wait(until: end) {}
        return searching ? nil : cached
    }

    static func bonjourPort(timeout: TimeInterval = 4) -> UInt16? {
        RemotePairingPort().discover(timeout: timeout)
    }

    // MARK: - Discovery

    private let queue = DispatchQueue(label: "funkblick.remotepairing.discovery")
    private let done = DispatchSemaphore(value: 0)
    private var browser: NWBrowser?
    private var connection: NWConnection?
    private var selectedLoopback = false
    private var hasSelection = false
    private var port: UInt16?
    private var finished = false

    private func discover(timeout: TimeInterval) -> UInt16? {
        queue.async { self.start() }
        _ = done.wait(timeout: .now() + timeout)
        return queue.sync {
            finish()
            return port
        }
    }

    private func start() {
        guard !finished else { return }
        let parameters = NWParameters.tcp
        parameters.includePeerToPeer = true
        let browser = NWBrowser(for: .bonjour(type: "_remotepairing._tcp", domain: "local."), using: parameters)
        self.browser = browser
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            guard let self, !self.finished else { return }
            let candidates: [(NWEndpoint, Bool)] = results.compactMap { result in
                guard case .service = result.endpoint else { return nil }
                return (result.endpoint, result.interfaces.contains { $0.name.hasPrefix("lo") })
            }
            // Prefer the iPhone's own service on the loopback interface.
            guard let pick = candidates.first(where: { $0.1 }) ?? candidates.first else { return }
            if self.hasSelection && (self.selectedLoopback || !pick.1) { return }
            self.hasSelection = true
            self.selectedLoopback = pick.1
            self.connection?.cancel()
            let connection = NWConnection(to: pick.0, using: parameters)
            self.connection = connection
            connection.stateUpdateHandler = { [weak self, weak connection] state in
                guard let self, let connection, self.connection === connection, !self.finished else { return }
                switch state {
                case .ready, .waiting: self.takePort(from: connection)
                case .failed: self.finish()
                default: break
                }
            }
            connection.pathUpdateHandler = { [weak self, weak connection] path in
                guard let self, let connection, self.connection === connection, !self.finished else { return }
                if path.status == .satisfied { self.takePort(from: connection) }
            }
            connection.start(queue: self.queue)
        }
        browser.stateUpdateHandler = { [weak self] state in
            if case .failed = state { self?.finish() }
        }
        browser.start(queue: queue)
    }

    private func takePort(from connection: NWConnection) {
        guard case .hostPort(_, let p) = connection.currentPath?.remoteEndpoint, p.rawValue != 0 else { return }
        port = p.rawValue
        finish()
    }

    private func finish() {
        guard !finished else { return }
        finished = true
        browser?.cancel()
        connection?.cancel()
        done.signal()
    }
}
