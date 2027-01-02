import Foundation

/// How the iPhone is connected, in the words people use.
public enum RadioMode: String, Codable, CaseIterable, Sendable {
    case none = "Kein Netz", gsm = "2G", umts = "3G", lte = "LTE", nsa = "5G NSA", sa = "5G SA"
}

/// Everything known about one SIM right now, put together from single events.
public struct RadioState: Equatable, Sendable {
    /// Cells in use: the serving one first, with 5G NSA also the 5G one.
    public private(set) var active: [Cell] = []
    public private(set) var neighbors: [Cell] = []
    public private(set) var signal = Signal()
    public private(set) var updated: Date?
    /// iOS itself says the 5G symbol stands for 5G NSA. It tells every app that much, and sometimes
    /// it is all there is: not every message about LTE mentions the 5G cell next to it.
    public var systemSaysNSA = false

    /// Neighbours come rarely, and most messages leave them out. So they stay for a while.
    static let neighborLife: TimeInterval = 120
    private var neighborSeen: [String: Date] = [:]
    private var fromPacket = false
    /// The 5G cell next to LTE, as the packets and as the text report it. One may know it and the other not.
    private var packetNR: [Cell] = []
    private var textNR: [Cell] = []
    /// When a message named only the 5G cell. Then the ones about LTE say nothing about it.
    private var separateNR: Date?

    public init() {}

    public mutating func apply(_ event: ModemEvent, at time: Date) {
        switch event {
        case .cells(_, let cells, let complete):
            updated = time
            if cells.isEmpty { neighbors = [] } // no network at all
            keepNeighbors(cells.filter { $0.role == .neighbor }, inUse: cells.filter { $0.role != .neighbor }, at: time)
            let secondary = cells.filter { $0.role == .secondary }
            let new = cells.first { $0.role == .serving }
            if new == nil, !secondary.isEmpty, let serving, serving.technology == .lte {
                separateNR = time
                if complete { textNR = secondary } else { packetNR = secondary }
                active = [serving] + secondary
                return
            }
            if new?.key != serving?.key {
                // Values of the cell before must not stick to the new one.
                signal = Signal()
                (packetNR, textNR, separateNR, fromPacket) = ([], [], nil, false)
            }
            let separate = separateNR.map { time.timeIntervalSince($0) < 60 } ?? false
            if complete {
                if !(separate && secondary.isEmpty) { textNR = secondary }
            } else if !(separate && secondary.isEmpty) {
                // The packets saw 5G end, so an older text is out of date.
                if secondary.isEmpty, !packetNR.isEmpty { textNR = [] }
                packetNR = secondary
            }
            // The text knows less about the cell in use than the packet.
            let main = complete && fromPacket && new != nil ? serving : new
            if !complete { fromPacket = true }
            active = (main.map { [$0] } ?? []) + (packetNR.isEmpty ? textNR : packetNR)
        case .signal(_, let new):
            if new == Signal(system: new.system) {
                signal.system = new.system
            } else {
                let system = new.system ?? signal.system
                signal = new
                signal.system = system
            }
            updated = time
        case .hidden, .other:
            break
        }
    }

    private mutating func keepNeighbors(_ new: [Cell], inUse: [Cell], at time: Date) {
        for cell in new {
            neighborSeen[cell.key] = time
            if let i = neighbors.firstIndex(where: { $0.key == cell.key }) { neighbors[i] = cell } else { neighbors.append(cell) }
        }
        let used = Set(inUse.map(\.key))
        neighbors.removeAll { used.contains($0.key) || time.timeIntervalSince(neighborSeen[$0.key] ?? .distantPast) > Self.neighborLife }
        neighborSeen = neighborSeen.filter { entry in neighbors.contains { $0.key == entry.key } }
    }

    public var serving: Cell? { active.first { $0.role == .serving } }
    public var secondary: Cell? { active.first { $0.role == .secondary } }

    public var mode: RadioMode {
        guard let serving else { return .none }
        switch serving.technology {
        case .gsm: return .gsm
        case .umts: return .umts
        case .lte: return secondary?.technology == .nr || signal.nr != nil || systemSaysNSA ? .nsa : .lte
        case .nr: return .sa
        }
    }

    /// Reception of the serving cell.
    public var values: Signal.Values? {
        guard let serving else { return nil }
        if let values = signal.values(for: serving.technology) ?? signal.system { return values }
        return serving.rsrp.map { .init(rsrp: $0, rsrq: serving.rsrq) }
    }

    public var level: SignalLevel? {
        SignalLevel(rsrp: values?.rsrp, share: signal.relativeStrength)
    }
}

extension SignalLevel {
    public init?(rsrp: Double?, share: Double?) {
        if let rsrp {
            self.init(rsrp: rsrp)
        } else if let share {
            self = Self(rawValue: min(4, max(0, Int(share * 5)))) ?? .none
        } else {
            return nil
        }
    }
}

/// A stretch of time in which nothing important changed.
public struct Sample: Codable, Equatable, Sendable {
    public var start: Date
    public var duration: TimeInterval
    public var slot: Int
    public var mode: RadioMode
    public var cells: [Cell]
    public var values: Signal.Values?
    /// The 5G part of 5G NSA.
    public var secondaryValues: Signal.Values?
    public var share: Double?
    public var latitude: Double?
    public var longitude: Double?

    public init(start: Date, duration: TimeInterval = 0, slot: Int, state: RadioState,
                latitude: Double? = nil, longitude: Double? = nil) {
        self.start = start
        self.duration = duration
        self.slot = slot
        mode = state.mode
        cells = state.active
        values = state.values
        secondaryValues = state.mode == .nsa ? state.signal.nr : nil
        share = state.signal.relativeStrength
        self.latitude = latitude
        self.longitude = longitude
    }

    public var end: Date { start.addingTimeInterval(duration) }
    public var serving: Cell? { cells.first { $0.role == .serving } }
    public var level: SignalLevel? { mode == .none ? nil : SignalLevel(rsrp: values?.rsrp, share: share) }

    /// Values of one of the cells.
    func values(of cell: Cell) -> Signal.Values? { cell.role == .secondary ? secondaryValues : values }
}

/// Turns the changing state into samples. Equal ones in a row become one longer sample.
public struct Recorder {
    public static let interval: TimeInterval = 5
    static let longest: TimeInterval = 60
    private var open: [Int: Sample] = [:]

    public init() {}

    /// Call every `interval` seconds while connected. Returns a sample that is finished.
    public mutating func tick(_ now: Sample) -> Sample? {
        guard var last = open[now.slot] else {
            open[now.slot] = now
            return nil
        }
        let gap = now.start.timeIntervalSince(last.start)
        // After a pause (app suspended, connection lost) the time in between is unknown.
        guard gap >= 0, gap - last.duration <= Self.interval * 3 else {
            open[now.slot] = now
            return last
        }
        last.duration = gap
        if gap < Self.longest && Self.same(last, now) {
            open[now.slot] = last
            return nil
        }
        open[now.slot] = now
        return last
    }

    /// The samples that are still open, when recording ends or the app goes to the background.
    public mutating func finish() -> [Sample] {
        defer { open = [:] }
        return open.values.filter { $0.duration > 0 }.sorted { $0.start < $1.start }
    }

    /// What is being recorded right now, for statistics up to this moment.
    public var current: [Sample] { open.values.filter { $0.duration > 0 }.sorted { $0.slot < $1.slot } }

    private static func same(_ a: Sample, _ b: Sample) -> Bool {
        guard a.mode == b.mode, a.cells.map(\.key) == b.cells.map(\.key),
              abs((a.values?.rsrp ?? 0) - (b.values?.rsrp ?? 0)) < 3, abs((a.share ?? 0) - (b.share ?? 0)) < 0.1 else { return false }
        guard let lat = a.latitude, let lon = a.longitude, let lat2 = b.latitude, let lon2 = b.longitude else {
            return (a.latitude == nil) == (b.latitude == nil)
        }
        let north = (lat - lat2) * 111_000, east = (lon - lon2) * 111_000 * cos(lat * .pi / 180)
        return north * north + east * east < 25 * 25
    }
}
