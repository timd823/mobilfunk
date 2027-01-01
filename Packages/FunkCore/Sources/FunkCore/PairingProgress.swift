import Foundation

/// What happens while the iPhone pairs with Funkblick by code.
public enum PairingEvent: Equatable {
    /// Our Bonjour service is really visible on this iPhone.
    case visible
    /// iOS refuses Bonjour because the local network permission is missing.
    case networkDenied
    case connected
    case code(String)
    case wrongCode
    /// Associated value: technical reason, for the log.
    case attemptFailed(String)
    case foreignDevice(String)
    case paired(deviceName: String)
    case failed(String)
}

/// State of the pairing, independent of UI, Live Activity and notification.
public struct PairingProgress: Equatable {
    public enum Phase: Equatable {
        case idle
        /// Bonjour advertising has started, iOS does not list us yet.
        case preparing
        /// "Funkblick" can be tapped in the settings.
        case waiting
        case connecting
        case code(String)
        case paired(deviceName: String)
        case failed(String)
    }

    public private(set) var phase: Phase = .idle
    /// Extra hint from the last attempt, e.g. after a wrong code.
    public private(set) var note: String?

    public init() {}

    public var isRunning: Bool {
        switch phase {
        case .preparing, .waiting, .connecting, .code: return true
        case .idle, .paired, .failed: return false
        }
    }

    public var code: String? {
        if case .code(let c) = phase { return c }
        return nil
    }

    public mutating func start() {
        phase = .preparing
        note = nil
    }

    public mutating func reset() {
        phase = .idle
        note = nil
    }

    /// Late events of a finished or cancelled run are ignored.
    public mutating func apply(_ event: PairingEvent) {
        guard isRunning else { return }
        switch event {
        case .visible:
            guard phase == .preparing else { return }
            phase = .waiting
            note = nil
        case .networkDenied:
            guard phase == .preparing else { return }
            note = "Funkblick darf noch nicht auf das lokale Netzwerk zugreifen. Bitte erlauben: Einstellungen › Datenschutz & Sicherheit › Lokales Netzwerk › Funkblick."
        case .connected:
            phase = .connecting
            note = nil
        case .code(let code):
            phase = .code(code)
            note = nil
        case .wrongCode:
            phase = .waiting
            note = "Der Code war falsch. Tippe in den Einstellungen noch einmal auf Funkblick, dann kommt ein neuer Code."
        case .attemptFailed:
            phase = .waiting
            note = "Das Koppeln wurde unterbrochen. Tippe in den Einstellungen noch einmal auf Funkblick."
        case .foreignDevice(let address):
            note = "Ein anderes Gerät (\(address)) wollte koppeln und wurde abgelehnt. Bitte nur dieses iPhone koppeln."
        case .paired(let name):
            phase = .paired(deviceName: name)
            note = nil
        case .failed(let message):
            phase = .failed(message)
            note = nil
        }
    }

    /// "123456" → "123 456"
    public static func grouped(_ code: String) -> String {
        guard code.count == 6 else { return code }
        return "\(code.prefix(3)) \(code.suffix(3))"
    }

    /// iOS can start a pairing itself from version 27 on.
    public static let minimumIOSVersion = 27

    /// The TXT record idevice prepared (a property list of strings) for NetService.
    public static func txtRecord(fromPlist data: Data) -> [String: Data]? {
        guard let dict = (try? PropertyListSerialization.propertyList(from: data, options: [], format: nil)) as? [String: String],
              !dict.isEmpty else { return nil }
        return dict.mapValues { Data($0.utf8) }
    }
}
