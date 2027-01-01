import SwiftUI

@MainActor
final class AppModel: ObservableObject {
    static let isSimulator: Bool = {
        #if targetEnvironment(simulator)
        return true
        #else
        return false
        #endif
    }()

    let monitor = RadioMonitor()
    let vpn = LocalDevVPN()
    let network = NetworkWatch()
    @Published private(set) var hasPairing = isSimulator || PairingStore.load() != nil
    private(set) lazy var pairing = PairingController(monitor: monitor) { [weak self] in self?.hasPairing = true }

    init() {
        network.onChange = { [weak self] _, first in
            guard let self, !first, case .failed = self.monitor.status else { return }
            self.monitor.restart()
        }
    }

    func removePairing() {
        monitor.stop()
        PairingStore.remove()
        hasPairing = false
    }

    func startRecording() {
        monitor.start()
        turnOnVPN()
    }

    /// Opens LocalDevVPN if it is off. It connects and returns to Funkblick by itself.
    func turnOnVPN(force: Bool = false) {
        guard force || (Settings.autoVPN && hasPairing && !Self.isSimulator) else { return }
        vpn.turnOn(ip: Settings.deviceIP) { monitor.note($0) }
    }

    func becameActive() {
        vpn.refresh(ip: Settings.deviceIP)
        let returned = vpn.cameBack()
        if returned {
            if monitor.status != .reading { monitor.restart() }
        } else if monitor.isRunning, monitor.status != .reading {
            turnOnVPN()
        }
    }
}

@main
struct FunkblickApp: App {
    @StateObject private var model = AppModel()
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(model)
                .environmentObject(model.monitor)
                .environmentObject(model.vpn)
                .environment(\.locale, Style.locale)
                .onOpenURL { _ in } // LocalDevVPN's way back; becoming active does the rest
                .task {
                    PairingLiveActivity.endAll()
                    await DemoData.seed()
                    if Settings.recording || AppModel.isSimulator { model.startRecording() }
                }
        }
        .onChange(of: phase) { _, new in
            if new == .active { model.becameActive() }
        }
    }
}

struct ContentView: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var monitor: RadioMonitor
    @EnvironmentObject var vpn: LocalDevVPN
    @Environment(\.openURL) private var openURL
    @State private var tab = Tab.live
    enum Tab { case live, statistics, map, connection }

    private var hasProblem: Bool {
        if case .failed = monitor.status { return true }
        return !model.hasPairing || monitor.diagnosis.needsProfile
    }

    var body: some View {
        TabView(selection: $tab) {
            LiveView(showConnection: { tab = .connection })
                .tabItem { Label("Live", systemImage: "cellularbars") }.tag(Tab.live)
            StatisticsView()
                .tabItem { Label("Statistik", systemImage: "chart.bar.fill") }.tag(Tab.statistics)
            MapScreen()
                .tabItem { Label("Karte", systemImage: "map") }.tag(Tab.map)
            ConnectionView()
                .tabItem { Label("Verbindung", systemImage: hasProblem ? "exclamationmark.triangle" : "iphone.radiowaves.left.and.right") }
                .tag(Tab.connection)
        }
        .tint(Style.accent)
        .alert("LocalDevVPN fehlt", isPresented: $vpn.showMissing) {
            Button("Im App Store ansehen") { openURL(LocalDevVPN.appStore) }
            Button("Später", role: .cancel) {}
        } message: {
            Text("Funkblick erreicht dein iPhone nur über die kostenlose App LocalDevVPN.")
        }
    }
}
