import FunkCore
import Foundation

/// Reads the modem's messages from the live system log, on a thread of its own, and
/// reconnects until it is stopped.
final class LogStream: @unchecked Sendable {
    enum Update {
        case connecting, reading, failed(String)
        /// `outline` shows the format of the message, for the diagnosis.
        case event(ModemEvent?, outline: String)
        /// Bytes of a message about frequencies, for the diagnosis.
        case frequencies(layout: String, text: String)
    }

    /// Called on the thread of the stream.
    private let onUpdate: @Sendable (Update) -> Void
    private let lock = NSLock()
    private var stopped = false
    private var announced = false
    private var reader = SignalReader()

    init(onUpdate: @escaping @Sendable (Update) -> Void) { self.onUpdate = onUpdate }

    private var isStopped: Bool {
        lock.lock(); defer { lock.unlock() }
        return stopped
    }

    /// Returns at once, the thread ends within moments.
    func stop() {
        lock.lock(); defer { lock.unlock() }
        stopped = true
    }

    private func send(_ update: Update) {
        if !isStopped { onUpdate(update) }
    }

    func start(ip: String, port: UInt16, pairing: Data) {
        let reader = Thread { self.run(ip: ip, manual: port, pairing: pairing) }
        reader.name = "Funkblick log"
        reader.qualityOfService = .userInitiated
        reader.start()
        #if !targetEnvironment(simulator)
        let heart = Thread { self.heartbeat(ip: ip, manual: port, pairing: pairing) }
        heart.name = "Funkblick heartbeat"
        heart.qualityOfService = .utility
        heart.start()
        #endif
    }

    /// Sleeps, but not past stop().
    private func wait(_ seconds: TimeInterval) {
        let end = Date().addingTimeInterval(seconds)
        while !isStopped, Date() < end { Thread.sleep(forTimeInterval: 0.25) }
    }

    #if targetEnvironment(simulator)
    /// The simulator has no modem: made-up lines take the same way as real ones.
    private func run(ip: String, manual: UInt16, pairing: Data) {
        send(.connecting)
        wait(0.5)
        while !DemoMobileData.answers, !isStopped { wait(0.5) }
        // The tests can stay in one scene of the drive.
        let scene = UserDefaults.standard.object(forKey: "demoScene") == nil ? nil : UserDefaults.standard.integer(forKey: "demoScene")
        var step = 0
        while !isStopped {
            for line in Demo.lines(step: scene.map { $0 * 12 + step % 12 } ?? step) { line.withCString { _ = take(RS_LOG_LINE, $0) } }
            step += 1
            wait(2.5)
        }
    }
    #else
    private func run(ip: String, manual: UInt16, pairing: Data) {
        rs_bridge_init(10)
        var failures = 0.0
        while !isStopped {
            send(.connecting)
            announced = false
            let begin = Date()
            do {
                var session: OpaquePointer?
                try DeviceLink.connecting(ip: ip, manual: manual) { port in
                    try DeviceLink.withPairing(pairing) { p, n in
                        try DeviceLink.call { err, len in rs_session_open(ip, port, p, n, &session, err, len) }
                    }
                }
                defer { rs_session_close(session) }
                try DeviceLink.call { err, len in
                    rs_session_log(session, { kind, text, context in
                        guard let context else { return false }
                        return Unmanaged<LogStream>.fromOpaque(context).takeUnretainedValue().take(kind, text)
                    }, Unmanaged.passUnretained(self).toOpaque(), err, len)
                }
            } catch {
                if Date().timeIntervalSince(begin) > 60 { failures = 0 }
                failures += 1
                send(.failed(error.localizedDescription))
            }
            wait(min(30, failures * 3))
        }
    }

    /// Keeps the pairing session alive, over a connection of its own.
    private func heartbeat(ip: String, manual: UInt16, pairing: Data) {
        rs_bridge_init(10)
        var failures = 0.0
        while !isStopped {
            var heart: OpaquePointer?
            do {
                try DeviceLink.connecting(ip: ip, manual: manual) { port in
                    try DeviceLink.withPairing(pairing) { p, n in
                        try DeviceLink.call { err, len in rs_heartbeat_open(ip, port, p, n, &heart, err, len) }
                    }
                }
                failures = 0
                var interval: UInt64 = 15
                while !isStopped {
                    try DeviceLink.call { err, len in rs_heartbeat_tick(heart, &interval, err, len) }
                }
            } catch {
                failures += 1
            }
            if let heart { rs_heartbeat_close(heart) }
            wait(min(30, failures * 3))
        }
    }
    #endif

    /// Returns false to end the stream.
    private func take(_ kind: Int32, _ text: UnsafePointer<CChar>?) -> Bool {
        if !announced {
            announced = true
            send(.reading)
        }
        if kind == RS_LOG_LINE, let text {
            let message = String(cString: text)
            if let found = LogLine.frequencies(message) { send(.frequencies(layout: found.layout, text: found.text)) }
            send(.event(reader.read(message), outline: LogLine.outline(message)))
        }
        return !isStopped
    }
}
