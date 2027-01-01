import Foundation

enum Settings {
    private static let store = UserDefaults.standard

    /// Under this address LocalDevVPN mirrors the iPhone.
    static let standardIP = "10.7.0.1"
    static var deviceIP: String { store.string(forKey: "deviceIP").flatMap { $0.isEmpty ? nil : $0 } ?? standardIP }
    /// Port of the remotepairing service; 0 = automatic.
    static var rpPort: UInt16 { UInt16(clamping: store.integer(forKey: "rpPort")) }
    /// Store where a sample was taken.
    static var savesPlaces: Bool { store.object(forKey: "savesPlaces") as? Bool ?? true }
    /// Open LocalDevVPN when it is off.
    static var autoVPN: Bool { store.object(forKey: "autoVPN") as? Bool ?? true }

    /// Recording was on, so continue after iOS restarted the app.
    static var recording: Bool {
        get { store.bool(forKey: "recording") }
        set { store.set(newValue, forKey: "recording") }
    }
    static var hasRecorded: Bool { store.object(forKey: "recording") != nil }

    /// Up to this version the person has seen what is new.
    static var seenVersion: String? {
        get { store.string(forKey: "seenVersion") }
        set { store.set(newValue, forKey: "seenVersion") }
    }
}

/// Stores the pairing with this iPhone inside the app's Documents folder.
enum PairingStore {
    private static let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("pairingFile.plist")

    /// nil when not paired.
    static func load() -> Data? {
        guard let data = try? Data(contentsOf: url), (try? validate(data)) != nil else { return nil }
        return data
    }

    static func save(_ data: Data) throws {
        try validate(data)
        try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    static func remove() { try? FileManager.default.removeItem(at: url) }

    private static func validate(_ data: Data) throws {
        guard !data.isEmpty else { throw DeviceError(message: "Leere Kopplungsdaten", code: -1) }
        try DeviceLink.withPairing(data) { p, n in
            try DeviceLink.call { err, len in rs_pairing_check(p, n, err, len) }
        }
    }
}
