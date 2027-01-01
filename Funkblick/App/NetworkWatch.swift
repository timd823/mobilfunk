import Foundation
import Network

#if targetEnvironment(simulator)
/// For the tests: an iPhone on the road whose owner turns mobile data off and on again.
enum DemoMobileData {
    static let isOn = UserDefaults.standard.bool(forKey: "demoMobileData")
    private static let begin = Date()
    private static var seconds: TimeInterval { Date().timeIntervalSince(begin) }
    static var isOff: Bool { isOn && (20..<40).contains(seconds) }
    /// The service answers from here on.
    static var answers: Bool { !isOn || seconds > 27 }
}
#endif

/// Knows whether the iPhone is online over Wi-Fi or mobile data (LocalDevVPN itself does not count).
@MainActor
final class NetworkWatch: ObservableObject {
    enum Kind: Equatable {
        case unknown, wifi, cellular, offline, other

        var title: String {
            switch self {
            case .unknown: return "Unbekannt"
            case .wifi: return "WLAN"
            case .cellular: return "Mobile Daten"
            case .offline: return "Offline"
            case .other: return "Anderes Netz"
            }
        }
    }

    @Published private(set) var kind = Kind.unknown
    /// "Mobile Daten" is switched off for Funkblick in the iOS settings.
    @Published private(set) var cellularDenied = false
    /// The second value is true when the network is known for the first time.
    var onChange: ((Kind, Bool) -> Void)?

    private let monitor = NWPathMonitor()

    init() {
        #if targetEnvironment(simulator)
        if DemoMobileData.isOn {
            let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.update(DemoMobileData.isOff ? .offline : .cellular, denied: false) }
            }
            RunLoop.main.add(timer, forMode: .common)
            return
        }
        #endif
        monitor.pathUpdateHandler = { [weak self] path in
            let kind: Kind
            if path.status != .satisfied {
                kind = .offline
            } else if path.usesInterfaceType(.wifi) {
                kind = .wifi
            } else if path.usesInterfaceType(.cellular) {
                kind = .cellular
            } else {
                kind = .other
            }
            let denied = path.status != .satisfied && path.unsatisfiedReason == .cellularDenied
            Task { @MainActor in self?.update(kind, denied: denied) }
        }
        monitor.start(queue: DispatchQueue(label: "funkblick.network"))
    }

    deinit { monitor.cancel() }

    private func update(_ new: Kind, denied: Bool) {
        if cellularDenied != denied { cellularDenied = denied }
        guard new != kind else { return }
        let first = kind == .unknown
        kind = new
        onChange?(new, first)
    }
}
