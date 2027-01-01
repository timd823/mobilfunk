import Combine
import FunkCore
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
    /// Empty once the person has read them.
    @Published private(set) var news = Changelog.unseen(isUpdate: Settings.hasRecorded || PairingStore.load() != nil)
    private(set) lazy var pairing = PairingController(monitor: monitor) { [weak self] in self?.hasPairing = true }

    /// How to connect without Wi-Fi.
    @Published private(set) var guide = MobileDataGuide()
    @Published private(set) var guideIsStuck = false
    private var guideLoop: Task<Void, Never>?
    private var statusChange: AnyCancellable?

    init() {
        network.onChange = { [weak self] _, first in
            guard let self else { return }
            if !self.stepGuide(), !first, case .failed = self.monitor.status { self.monitor.restart() }
            self.watchGuide()
        }
        // $status comes before the change, so look afterwards.
        statusChange = monitor.$status.removeDuplicates().receive(on: DispatchQueue.main)
            .sink { [weak self] _ in MainActor.assumeIsolated { self?.watchGuide() } }
    }

    /// Goes on every second as long as there is no connection or a message is open.
    private func watchGuide() {
        guard guideLoop == nil else { return }
        guideLoop = Task { [weak self] in
            while let self, self.guide.phase != nil || self.monitor.isRunning && self.monitor.status != .reading {
                self.stepGuide()
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
            self?.stepGuide()
            self?.guideLoop = nil
        }
    }

    /// Returns true when it started a new attempt to connect.
    @discardableResult
    private func stepGuide() -> Bool {
        let kind: MobileDataGuide.Network = network.kind == .wifi ? .wifi : network.kind == .cellular || network.kind == .unknown ? .cellular : .none
        let ip = Settings.deviceIP
        let wanted = monitor.isRunning && network.kind != .unknown && LocalDevVPN.isResponsible(for: ip)
            && (AppModel.isSimulator || LocalDevVPN.isUp(ip: ip))
        var new = guide
        let again = new.step(network: kind, wanted: wanted, connected: monitor.status == .reading, at: Date())
        show(new)
        if again { monitor.restart() }
        return again
    }

    private func show(_ new: MobileDataGuide) {
        if let phase = new.phase, phase != guide.phase { monitor.note("Ohne WLAN: \(phase)") }
        if new != guide { guide = new }
        let stuck = new.isStuck(at: Date())
        if stuck != guideIsStuck { guideIsStuck = stuck }
    }

    func openGuide() {
        var new = guide
        new.open(at: Date())
        show(new)
        watchGuide()
    }

    func insistMobileDataIsOff() {
        var new = guide
        new.insist(at: Date())
        show(new)
        monitor.restart()
        watchGuide()
    }

    func closeGuide() {
        var new = guide
        new.close(at: Date())
        show(new)
    }

    func readNews() {
        Settings.seenVersion = Changelog.version
        news = []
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
    @State private var showsNews = false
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
        .overlay {
            if let phase = model.guide.phase { GuideView(phase: phase).transition(.opacity) }
        }
        .animation(.smooth, value: model.guide.phase)
        .onAppear { showsNews = !model.news.isEmpty }
        .sheet(isPresented: $showsNews, onDismiss: { model.readNews() }) { NewsView(releases: model.news) }
        // iOS drops an alert that comes while a sheet is open, so it waits.
        .alert("LocalDevVPN fehlt", isPresented: Binding(get: { vpn.showMissing && model.news.isEmpty }, set: { vpn.showMissing = $0 })) {
            Button("Im App Store ansehen") { openURL(LocalDevVPN.appStore) }
            Button("Später", role: .cancel) {}
        } message: {
            Text("Funkblick erreicht dein iPhone nur über die kostenlose App LocalDevVPN.")
        }
    }
}
