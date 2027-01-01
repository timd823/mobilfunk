import ActivityKit
import Foundation
import FunkCore
import UIKit
import UserNotifications

/// "Mit diesem iPhone koppeln": advertises Funkblick, shows the code wherever the user can see
/// it from the iOS settings, stores the resulting pairing and connects.
@MainActor
final class PairingController: ObservableObject {
    @Published private(set) var progress = PairingProgress()
    /// Result of the first connection with the new pairing.
    @Published private(set) var connectionResult: String?

    static var isSupported: Bool {
        ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= PairingProgress.minimumIOSVersion
    }

    private let monitor: RadioMonitor
    private let onStored: () -> Void
    private var host: PairHost?
    private var advertiser: PairingAdvertiser?
    private var runID: UUID?
    private let live = PairingLiveActivity()
    private var backgroundTask: UIBackgroundTaskIdentifier = .invalid

    init(monitor: RadioMonitor, onStored: @escaping () -> Void) {
        self.monitor = monitor
        self.onStored = onStored
    }

    func start() {
        guard Self.isSupported, runID == nil else { return }
        connectionResult = nil
        progress.start()
        let host: PairHost
        do {
            host = try PairHost(deviceIP: Settings.deviceIP)
        } catch {
            progress.apply(.failed(error.localizedDescription))
            return
        }
        let id = UUID()
        runID = id
        self.host = host
        monitor.note("Koppeln gestartet (Port \(host.port))")

        // The user leaves the app for the settings; without this iOS would suspend us.
        monitor.holdBackground(true)
        backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "Funkblick-Koppeln") { [weak self] in
            MainActor.assumeIsolated { self?.endBackgroundTask() }
        }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
        // Must be requested while the app is still in the foreground.
        if let problem = live.start(state: Self.activityState(progress)) {
            monitor.note("Live-Aktivität nicht verfügbar (\(problem)) – der Code kommt als Mitteilung.")
        }

        let advertiser = PairingAdvertiser(host: host) { [weak self] in self?.handle($0, run: id) }
        self.advertiser = advertiser
        advertiser.start()

        let thread = Thread { [weak self] in
            let result = Result {
                try host.run { event in
                    DispatchQueue.main.async { MainActor.assumeIsolated { self?.handle(event, run: id) } }
                }
            }
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.finish(result, run: id) } }
        }
        thread.name = "Funkblick pairing"
        thread.qualityOfService = .userInitiated
        thread.start()
    }

    func cancel() {
        guard runID != nil else { progress.reset(); return }
        runID = nil
        stopListening()
        live.end(state: nil)
        clearNotification()
        progress.reset()
        releaseBackground()
        monitor.note("Koppeln abgebrochen")
    }

    private func stopListening() {
        host?.cancel()
        host = nil
        advertiser?.stop()
        advertiser = nil
    }

    private func handle(_ event: PairingEvent, run id: UUID) {
        guard runID == id else { return }
        let before = progress
        progress.apply(event)
        switch event {
        case .foreignDevice(let address): monitor.note("Koppeln: fremdes Gerät \(address) abgelehnt")
        case .attemptFailed(let reason): monitor.note("Koppeln: Versuch beendet – \(reason)")
        case .wrongCode: monitor.note("Koppeln: falscher Code")
        case .connected: monitor.note("Koppeln: iPhone hat sich verbunden")
        case .networkDenied where before != progress: monitor.note("Koppeln: kein Zugriff auf das lokale Netzwerk")
        case .visible where before != progress: monitor.note("Koppeln: Funkblick ist im Netzwerk sichtbar")
        default: break
        }
        guard before != progress else { return }

        if let code = progress.code, before.code != code {
            let shown = PairingProgress.grouped(code)
            live.update(state: Self.activityState(progress), alert: ("Code: \(shown)", "Tippe ihn in den Einstellungen ein."))
            // Always as a notification too: whether a Live Activity really appears cannot be
            // known (re-signing may drop the extension), and without the code nothing works.
            notify(title: "Code: \(shown)", body: "Tippe diesen Code in den Einstellungen ein, um Funkblick zu koppeln.",
                   sound: !live.isActive)
        } else {
            let retry = progress.phase == .waiting ? progress.note : nil
            live.update(state: Self.activityState(progress), alert: retry.map { ("Funkblick koppeln", $0) })
            if progress.code == nil { clearNotification() }
            if let retry, !live.isActive { notify(title: "Funkblick koppeln", body: retry, sound: false) }
        }
    }

    private func finish(_ result: Result<(file: Data, deviceName: String), Error>, run id: UUID) {
        guard runID == id else { return }
        stopListening()
        clearNotification()
        do {
            let (file, name) = try result.get()
            try PairingStore.save(file)
            progress.apply(.paired(deviceName: name))
            monitor.note("Gekoppelt mit \(name.isEmpty ? "diesem iPhone" : name)")
            live.end(state: Self.activityState(progress), alert: ("Funkblick ist gekoppelt", "Du kannst zu Funkblick zurückkehren."))
            if !live.wasShown {
                notify(title: "Funkblick ist gekoppelt", body: "Du kannst zu Funkblick zurückkehren.", sound: true)
            }
            onStored()
            connectionResult = "Verbindung wird getestet…"
            Task {
                let text = await monitor.connectAfterPairing()
                if runID == id {
                    connectionResult = text
                    runID = nil
                    releaseBackground()
                }
            }
        } catch {
            runID = nil
            monitor.note("Koppeln fehlgeschlagen: \(error.localizedDescription)")
            progress.apply(.failed(error.localizedDescription))
            live.end(state: Self.activityState(progress), alert: ("Koppeln fehlgeschlagen", error.localizedDescription))
            if !live.wasShown { notify(title: "Koppeln fehlgeschlagen", body: error.localizedDescription, sound: true) }
            releaseBackground()
        }
    }

    private func releaseBackground() {
        monitor.holdBackground(false)
        endBackgroundTask()
    }

    private func endBackgroundTask() {
        guard backgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTask)
        backgroundTask = .invalid
    }

    private static func activityState(_ progress: PairingProgress) -> PairingActivityAttributes.ContentState {
        switch progress.phase {
        case .code(let code):
            return .init(step: .code, code: PairingProgress.grouped(code), text: "Diesen Code in den Einstellungen eintippen")
        case .connecting:
            return .init(step: .connecting, text: "Verbinde…")
        case .paired:
            return .init(step: .done, text: "Gekoppelt – zurück zu Funkblick")
        case .failed(let message):
            return .init(step: .failed, text: message)
        case .idle, .preparing, .waiting:
            return .init(step: .waiting, text: progress.note ?? "Datenschutz & Sicherheit › Entwicklermodus › „Funkblick“ antippen")
        }
    }

    // MARK: Notification

    private static let notificationID = "funkblick.pairing"

    private func notify(title: String, body: String, sound: Bool) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        if sound { content.sound = .default }
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: Self.notificationID, content: content, trigger: nil))
    }

    private func clearNotification() {
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [Self.notificationID])
        center.removeDeliveredNotifications(withIdentifiers: [Self.notificationID])
    }
}

/// Wraps the Live Activity; every call is safe when none could be started.
@MainActor
final class PairingLiveActivity {
    typealias State = PairingActivityAttributes.ContentState
    private typealias SystemActivity = ActivityKit.Activity<PairingActivityAttributes>

    private var activity: SystemActivity?
    /// Updates run one after another, otherwise an old state could win.
    private var tail: Task<Void, Never>?
    var isActive: Bool { activity != nil }
    /// Whether the last run had a Live Activity, still valid after end().
    private(set) var wasShown = false

    /// Removes leftovers of a run that ended with the app.
    static func endAll() {
        for a in SystemActivity.activities {
            Task { await a.end(nil, dismissalPolicy: .immediate) }
        }
    }

    /// Returns why no Live Activity is available, or nil when it was started.
    func start(state: State) -> String? {
        Self.endAll()
        activity = nil
        wasShown = false
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return "in den Einstellungen ausgeschaltet" }
        // Some sideloading tools remove extensions when signing.
        let plugIns = Bundle.main.builtInPlugInsURL.flatMap { try? FileManager.default.contentsOfDirectory(atPath: $0.path) } ?? []
        guard plugIns.contains(where: { $0.hasSuffix(".appex") }) else { return "Erweiterung fehlt in der Installation" }
        do {
            activity = try SystemActivity.request(attributes: PairingActivityAttributes(), content: makeContent(state), pushType: nil)
            wasShown = true
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    private func makeContent(_ state: State) -> ActivityContent<State> {
        ActivityContent(state: state, staleDate: Date().addingTimeInterval(TimeInterval(PairHost.totalSeconds)))
    }

    private func makeAlert(_ alert: (title: String, body: String)?) -> AlertConfiguration? {
        alert.map { AlertConfiguration(title: "\($0.title)", body: "\($0.body)", sound: .default) }
    }

    func update(state: State, alert: (title: String, body: String)? = nil) {
        guard let activity else { return }
        let content = makeContent(state), alertConfig = makeAlert(alert), previous = tail
        tail = Task {
            await previous?.value
            await activity.update(content, alertConfiguration: alertConfig)
        }
    }

    /// `state` nil removes it at once, otherwise the result stays visible for a moment.
    func end(state: State?, alert: (title: String, body: String)? = nil) {
        guard let activity else { return }
        self.activity = nil
        let content = state.map { makeContent($0) }, alertConfig = makeAlert(alert), previous = tail
        tail = Task {
            await previous?.value
            if let content {
                await activity.update(content, alertConfiguration: alertConfig)
                await activity.end(content, dismissalPolicy: .after(Date().addingTimeInterval(15)))
            } else {
                await activity.end(nil, dismissalPolicy: .immediate)
            }
        }
    }
}
