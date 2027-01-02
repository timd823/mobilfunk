import CoreTelephony
import FunkCore
import Foundation

/// Connects to the iPhone's log, keeps the state of each SIM and records samples.
@MainActor
final class RadioMonitor: ObservableObject {
    enum Status: Equatable {
        case off, connecting, reading, failed(String)
    }

    /// One moment in the chart.
    struct Point: Identifiable, Equatable {
        let id: Int
        let time: Date
        let mode: RadioMode
        let band: String?
        let rsrp: Double?
        /// Share of the best value, from modems that give no dBm.
        let share: Double?
    }

    struct Diagnosis {
        /// Messages with cells or reception.
        var useful = 0
        /// Messages whose contents iOS hides.
        var hidden = 0
        /// How often each format of message came.
        var formats: [String: Int] = [:]
        /// The newest message about frequencies for each connection and layout.
        var frequencies: [String: (time: Date, text: String)] = [:]
        fileprivate(set) var lastUseful: Date?
        fileprivate(set) var lastHidden: Date?
        fileprivate(set) var readingSince: Date?

        /// Without Apple's logging profile the contents are missing.
        var needsProfile: Bool {
            guard let readingSince else { return false }
            if let lastHidden { return lastUseful.map { lastHidden.timeIntervalSince($0) > 60 } ?? true }
            return lastUseful == nil && readingSince.timeIntervalSinceNow < -60
        }
    }

    @Published private(set) var status = Status.off
    @Published private(set) var states: [Int: RadioState] = [:]
    @Published private(set) var history: [Int: [Point]] = [:]
    /// Renewed every few seconds.
    @Published private(set) var diagnosis = Diagnosis()
    @Published private(set) var messages: [String] = []
    @Published private(set) var lastError: String?

    private var stream: LogStream?
    private var counting = Diagnosis()
    private var recorder = Recorder()
    private var timer: Timer?
    private let keeper = BackgroundKeeper()
    private var pairingHolds = false
    private var lastSlot = 1
    private var interrupted: Date?
    private var pointID = 0

    /// 15 minutes.
    private static let historyLength = Int(900 / Recorder.interval)

    var isRunning: Bool { stream != nil }
    var placesDenied: Bool { Settings.savesPlaces && keeper.isDenied }
    /// What was measured but is not stored yet.
    var unsaved: [Sample] { recorder.current }

    /// SIM slots that iOS shows 5G NSA for. The names of the services end with the number of the slot.
    private static var nsaSlots: Set<Int> {
        let names = CTTelephonyNetworkInfo().serviceCurrentRadioAccessTechnology ?? [:]
        return Set(names.filter { $0.value == CTRadioAccessTechnologyNRNSA }.compactMap { $0.key.last?.wholeNumberValue })
    }

    /// What iOS tells every app: only the technology, without band or cell.
    static var publicTechnology: String? {
        let names = CTTelephonyNetworkInfo().serviceCurrentRadioAccessTechnology ?? [:]
        return names.sorted { $0.key < $1.key }.map { entry -> String in
            switch entry.value {
            case CTRadioAccessTechnologyNR: return "5G SA"
            case CTRadioAccessTechnologyNRNSA: return "5G NSA"
            case CTRadioAccessTechnologyLTE: return "LTE"
            case CTRadioAccessTechnologyGPRS, CTRadioAccessTechnologyEdge: return "2G"
            default: return "3G"
            }
        }.first
    }

    // MARK: - Start and stop

    func start() {
        guard stream == nil else { return }
        #if targetEnvironment(simulator)
        let pairing = Data()
        #else
        guard let pairing = PairingStore.load() else { return }
        #endif
        Settings.recording = true
        counting = Diagnosis()
        diagnosis = counting
        states = [:]
        history = [:]
        lastError = nil
        status = .connecting
        let stream = LogStream { [weak self] update in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.take(update) } }
        }
        self.stream = stream
        updateKeeper()
        stream.start(ip: Settings.deviceIP, port: Settings.rpPort, pairing: pairing)
        timer = Timer.scheduledTimer(withTimeInterval: Recorder.interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        note("Aufzeichnung gestartet")
    }

    func stop() {
        guard let stream else { return }
        stream.stop()
        self.stream = nil
        timer?.invalidate()
        timer = nil
        Settings.recording = false
        status = .off
        save(recorder.finish())
        updateKeeper()
        note("Aufzeichnung beendet")
    }

    /// For new settings or another network.
    func restart() {
        guard isRunning else { return }
        RemotePairingPort.reset()
        stop()
        start()
    }

    func holdBackground(_ on: Bool) {
        pairingHolds = on
        updateKeeper()
    }

    func updateKeeper() {
        if isRunning || pairingHolds { keeper.start(precise: isRunning && Settings.savesPlaces) } else { keeper.stop() }
    }

    /// Starts and waits for the connection. Returns what went wrong, or a friendly line (nil if `quiet`).
    func connectAfterPairing(quiet: Bool = false) async -> String? {
        // An earlier failure says nothing about now.
        if quiet, case .failed = status { restart() }
        if !quiet { stop() }
        start()
        let end = Date().addingTimeInterval(60)
        while Date() < end {
            switch status {
            case .reading: return quiet ? nil : "Verbunden. Funkblick liest jetzt das Protokoll des Modems."
            case .failed(let message): return quiet ? message : "Gekoppelt, aber noch nicht verbunden: \(message)"
            case .off: return "Aufzeichnung ist aus"
            case .connecting: try? await Task.sleep(nanoseconds: 300_000_000)
            }
        }
        return "Keine Antwort vom iPhone"
    }

    /// For the log in the app. Must not contain places or phone numbers.
    func note(_ text: String) {
        messages.append("\(Date().formatted(date: .omitted, time: .standard))  \(text)")
        if messages.count > 200 { messages.removeFirst(50) }
    }

    // MARK: - Messages

    private func take(_ update: LogStream.Update) {
        guard isRunning else { return }
        switch update {
        case .connecting:
            if case .failed = status { return } // keep showing why, until it works again
            if status != .connecting { status = .connecting }
        case .reading:
            status = .reading
            lastError = nil
            counting.readingSince = Date()
            // What was true before a long break need not be true any more.
            if let interrupted, interrupted.timeIntervalSinceNow < -30 { states = [:] }
            interrupted = nil
            note("Verbunden, Port \(RemotePairingPort.lastDescription)")
        case .failed(let message):
            status = .failed(message)
            if interrupted == nil { interrupted = Date() }
            if lastError != message { note("Verbindung: \(message)") }
            lastError = message
        case .event(let event, let outline):
            if counting.formats.count < 200 || counting.formats[outline] != nil { counting.formats[outline, default: 0] += 1 }
            if let event { apply(event) }
        case .frequencies(let layout, let text):
            // The same while on LTE and on 5G, to see what 5G adds.
            let now = connections, key = "\(now) \(layout)"
            if counting.frequencies.count < 60 || counting.frequencies[key] != nil { counting.frequencies[key] = (Date(), "[\(now)] \(text)") }
        }
    }

    /// "1: 5G NSA B1 2142.5/20 MHz" for each SIM: no cell, no operator.
    var connections: String {
        states.sorted { $0.key < $1.key }.map { slot, state in
            var words = ["\(slot):", state.mode.rawValue]
            for cell in state.active {
                if let band = cell.bandName { words.append("\(band) \(cell.downlinkMHz ?? 0)/\(cell.bandwidthMHz ?? 0) MHz") }
            }
            if state.signal.lte != nil { words.append("LTE-Werte") }
            if state.signal.nr != nil { words.append("5G-Werte") }
            return words.joined(separator: " ")
        }.joined(separator: ", ")
    }

    private func apply(_ event: ModemEvent) {
        let slot: Int?
        switch event {
        case .cells(let s, _, _), .signal(let s, _):
            slot = s
            counting.useful += 1
            counting.lastUseful = Date()
        case .hidden:
            counting.hidden += 1
            counting.lastHidden = Date()
            return
        case .other:
            return
        }
        lastSlot = slot ?? lastSlot
        var state = states[lastSlot] ?? RadioState()
        state.apply(event, at: Date())
        state.systemSaysNSA = Self.nsaSlots.contains(lastSlot)
        states[lastSlot] = state
        // The chart should not stay empty for the first seconds.
        if history[lastSlot] == nil { addPoint(lastSlot, state) }
    }

    private func addPoint(_ slot: Int, _ state: RadioState) {
        pointID += 1
        let point = Point(id: pointID, time: Date(), mode: state.mode, band: state.serving?.bandName,
                          rsrp: state.mode == .none ? nil : state.values?.rsrp,
                          share: state.mode == .none ? nil : state.signal.relativeStrength)
        history[slot, default: []].append(point)
        if history[slot]!.count > Self.historyLength { history[slot]!.removeFirst() }
    }

    private func tick() {
        diagnosis = counting
        let nsa = Self.nsaSlots
        for (slot, state) in states where state.systemSaysNSA != nsa.contains(slot) { states[slot]!.systemSaysNSA.toggle() }
        guard status == .reading, !diagnosis.needsProfile else { return }
        let place = Settings.savesPlaces ? keeper.place : nil
        var done: [Sample] = []
        for (slot, state) in states {
            // An iPhone at rest reports little, but after a quarter of an hour the state is a guess.
            guard let updated = state.updated, updated.timeIntervalSinceNow > -900 else { continue }
            addPoint(slot, state)
            recorder.tick(Sample(start: Date(), slot: slot, state: state, latitude: place?.latitude, longitude: place?.longitude))
                .map { done.append($0) }
        }
        save(done)
    }

    private func save(_ samples: [Sample]) {
        guard !samples.isEmpty else { return }
        Task {
            do {
                try await SampleStore.shared.append(samples)
            } catch {
                note("Speichern fehlgeschlagen: \(error.localizedDescription)")
            }
        }
    }
}
