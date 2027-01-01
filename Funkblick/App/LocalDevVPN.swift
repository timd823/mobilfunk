import Foundation
import UIKit

/// Turns on LocalDevVPN through its link. It comes back to Funkblick by itself once connected.
@MainActor
final class LocalDevVPN: ObservableObject {
    static let scheme = "funkblick"
    static let appStore = URL(string: "https://apps.apple.com/app/localdevvpn/id6755608044")!
    private static let app = URL(string: "localdevvpn://")!
    private static let enable = URL(string: "localdevvpn://enable?scheme=\(scheme)")!

    @Published var showMissing = false
    @Published private(set) var isOn = false
    /// LocalDevVPN was opened; the next time Funkblick is in front is the way back.
    private var away = false

    var isInstalled: Bool { UIApplication.shared.canOpenURL(Self.app) }

    func refresh(ip: String) {
        let now = Self.isUp(ip: ip)
        if now != isOn { isOn = now }
    }

    /// Opens LocalDevVPN when it is needed and off.
    func turnOn(ip: String, log: (String) -> Void) {
        refresh(ip: ip)
        guard !isOn, Self.isResponsible(for: ip), UIApplication.shared.applicationState == .active else { return }
        guard isInstalled else {
            showMissing = true
            return
        }
        away = true
        log("LocalDevVPN ist aus, wird geöffnet")
        UIApplication.shared.open(Self.enable) { [weak self] ok in
            if !ok { Task { @MainActor in self?.away = false } }
        }
    }

    /// True once after coming back from LocalDevVPN. Then it is not opened again right away,
    /// otherwise a VPN that fails to start would keep the user out of Funkblick.
    func cameBack() -> Bool {
        defer { away = false }
        return away
    }

    /// Other addresses (e.g. in the Wi-Fi) do not go through LocalDevVPN.
    nonisolated static func isResponsible(for ip: String) -> Bool { ip.hasPrefix("10.") }

    /// Looks for a tunnel interface in the network of the device address.
    nonisolated static func isUp(ip: String) -> Bool { interface(for: ip) != nil }

    nonisolated static func interface(for ip: String) -> (name: String, address: String)? {
        let network = ip.split(separator: ".").prefix(2)
        guard network.count == 2 else { return nil }
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0 else { return nil }
        defer { freeifaddrs(list) }
        var next = list
        while let entry = next?.pointee {
            next = entry.ifa_next
            guard entry.ifa_flags & UInt32(IFF_UP) != 0, let address = entry.ifa_addr,
                  address.pointee.sa_family == UInt8(AF_INET),
                  String(cString: entry.ifa_name).hasPrefix("utun") else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(address, socklen_t(address.pointee.sa_len), &host, socklen_t(host.count),
                              nil, 0, NI_NUMERICHOST) == 0 else { continue }
            let own = String(cString: host)
            if own.split(separator: ".").prefix(2) == network { return (String(cString: entry.ifa_name), own) }
        }
        return nil
    }
}
