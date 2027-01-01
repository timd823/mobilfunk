import Foundation
import Network
import FunkCore

/// Swift side of rs_pair_host_*: a listener on this iPhone that iOS pairs with.
final class PairHost: @unchecked Sendable {
    /// Shown in the iOS settings.
    static let name = "Funkblick"
    /// Time to find Funkblick in the settings, and to type in one code.
    static let totalSeconds: UInt32 = 600
    static let codeSeconds: UInt32 = 180

    let serviceID: String
    let port: UInt16
    let txt: [String: Data]
    private let handle: OpaquePointer

    init(deviceIP: String) throws {
        var out: OpaquePointer?
        try DeviceLink.call { err, len in
            rs_pair_host_create(Self.name, deviceIP, &out, err, len)
        }
        guard let handle = out else { throw DeviceError(message: "Koppeln konnte nicht vorbereitet werden.", code: -1) }
        var len = 0
        guard let id = rs_pair_host_service_id(handle), let bytes = rs_pair_host_txt(handle, &len),
              let txt = PairingProgress.txtRecord(fromPlist: Data(bytes: bytes, count: len)) else {
            rs_pair_host_free(handle)
            throw DeviceError(message: "Koppeln konnte nicht vorbereitet werden.", code: -1)
        }
        self.handle = handle
        self.serviceID = String(cString: id)
        self.port = rs_pair_host_port(handle)
        self.txt = txt
    }

    // run() keeps self alive, so this never happens while the C call is still using it.
    deinit { rs_pair_host_free(handle) }

    /// Any thread; makes run() return within moments.
    func cancel() { rs_pair_host_cancel(handle) }

    private final class EventBox {
        let handler: (PairingEvent) -> Void
        init(_ handler: @escaping (PairingEvent) -> Void) { self.handler = handler }
    }

    /// Blocks for up to `totalSeconds`; call on a thread of its own. `onEvent` runs there too.
    func run(onEvent: @escaping (PairingEvent) -> Void) throws -> (file: Data, deviceName: String) {
        var bytes: UnsafeMutablePointer<UInt8>?
        var len = 0
        var name = [CChar](repeating: 0, count: 128)
        let box = EventBox(onEvent)
        do {
            try withExtendedLifetime((self, box)) {
                try DeviceLink.call { err, errLen in
                    rs_pair_host_run(handle, Self.totalSeconds, Self.codeSeconds, { event, detail, context in
                        guard let context else { return }
                        let handler = Unmanaged<EventBox>.fromOpaque(context).takeUnretainedValue().handler
                        let text = detail.map { String(cString: $0) } ?? ""
                        switch event {
                        case RS_PAIR_EVENT_CONNECTED: handler(.connected)
                        case RS_PAIR_EVENT_CODE: handler(.code(text))
                        case RS_PAIR_EVENT_WRONG_CODE: handler(.wrongCode)
                        case RS_PAIR_EVENT_ATTEMPT_FAILED: handler(.attemptFailed(text))
                        case RS_PAIR_EVENT_FOREIGN: handler(.foreignDevice(text))
                        default: break
                        }
                    }, Unmanaged.passUnretained(box).toOpaque(), &bytes, &len, &name, name.count, err, errLen)
                }
            }
        } catch let error as DeviceError {
            switch error.code {
            case RS_PAIR_ERR_TIMEOUT:
                throw DeviceError(message: "Zeit abgelaufen – das iPhone hat sich nicht gekoppelt.", code: error.code)
            case RS_PAIR_ERR_TOO_MANY_CODES:
                throw DeviceError(message: "Zu oft ein falscher Code. Bitte neu starten.", code: error.code)
            default: throw error
            }
        }
        defer { rs_pair_data_free(bytes, len) }
        guard let bytes, len > 0 else { throw DeviceError(message: "Leere Kopplungsdaten erhalten.", code: -1) }
        return (Data(bytes: bytes, count: len), String(cString: name))
    }
}

/// Advertises a PairHost via Bonjour and checks that it is really visible, because iOS drops
/// the advertisement silently while the local network permission is missing.
@MainActor
final class PairingAdvertiser {
    static let type = "_remotepairing-pairable-host._tcp"

    private let host: PairHost
    private let onEvent: (PairingEvent) -> Void
    private var service: NetService?
    private var browser: NWBrowser?
    private var retry: Task<Void, Never>?
    private var visible = false

    init(host: PairHost, onEvent: @escaping (PairingEvent) -> Void) {
        self.host = host
        self.onEvent = onEvent
    }

    func start() {
        publish()
        browse()
        retry = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                guard let self, !Task.isCancelled else { return }
                // Permission just granted, or the network changed: try again.
                if !self.visible {
                    self.publish()
                    self.browse()
                }
            }
        }
    }

    func stop() {
        retry?.cancel()
        retry = nil
        browser?.cancel()
        browser = nil
        service?.stop()
        service = nil
    }

    private func publish() {
        service?.stop()
        // NetService, because it can advertise a port that is already listening.
        let s = NetService(domain: "local.", type: Self.type + ".", name: host.serviceID, port: Int32(host.port))
        s.setTXTRecord(NetService.data(fromTXTRecord: host.txt))
        s.publish()
        service = s
    }

    private func browse() {
        browser?.cancel()
        let b = NWBrowser(for: .bonjour(type: Self.type, domain: "local."), using: .tcp)
        let wanted = host.serviceID
        b.browseResultsChangedHandler = { [weak self, weak b] results, _ in
            let found = results.contains {
                if case .service(let name, _, _, _) = $0.endpoint { return name == wanted }
                return false
            }
            MainActor.assumeIsolated {
                guard let self, let b, self.browser === b else { return }
                self.visible = found
                if found { self.onEvent(.visible) }
            }
        }
        b.stateUpdateHandler = { [weak self, weak b] state in
            let error: NWError
            switch state {
            case .waiting(let e), .failed(let e): error = e
            default: return
            }
            MainActor.assumeIsolated {
                guard let self, let b, self.browser === b else { return }
                self.visible = false
                // kDNSServiceErr_PolicyDenied: no local network permission (yet).
                if case .dns(let code) = error, code == -65570 { self.onEvent(.networkDenied) }
            }
        }
        browser = b
        b.start(queue: .main)
    }
}
