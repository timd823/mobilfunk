import Foundation

/// Time-weighted mean with the extremes.
public struct Spread: Equatable, Sendable {
    public private(set) var minimum = Double.infinity
    public private(set) var maximum = -Double.infinity
    private var sum = 0.0
    private var weight = 0.0

    mutating func add(_ value: Double?, weight w: Double) {
        guard let value, w > 0 else { return }
        minimum = min(minimum, value)
        maximum = max(maximum, value)
        sum += value * w
        weight += w
    }

    public var mean: Double? { weight > 0 ? sum / weight : nil }
}

public struct Statistics: Sendable {
    public struct Band: Identifiable, Equatable, Sendable {
        public let id: String
        public let technology: Technology
        public let number: Int
        public internal(set) var seconds: TimeInterval = 0
        public internal(set) var rsrp = Spread()
        public internal(set) var sinr = Spread()
        public internal(set) var cells: Set<String> = []
        public var frequencyName: String? { Spectrum.name(technology: technology, band: number) }
    }

    public struct CellUse: Identifiable, Equatable, Sendable {
        public var id: String { cell.key }
        public internal(set) var cell: Cell
        public internal(set) var seconds: TimeInterval = 0
        public internal(set) var rsrp = Spread()
        public internal(set) var lastSeen: Date
    }

    /// Recorded time, including the time without a network.
    public private(set) var seconds: TimeInterval = 0
    /// Longest used first. With 5G NSA two bands are in use at once, so the shares can add up
    /// to more than 100 %.
    public private(set) var bands: [Band] = []
    public private(set) var modes: [(mode: RadioMode, seconds: TimeInterval)] = []
    public private(set) var cells: [CellUse] = []
    public private(set) var rsrp = Spread()
    public private(set) var sinr = Spread()
    /// How often the serving cell changed.
    public private(set) var changes = 0

    public init(_ samples: some Sequence<Sample>) {
        var bands: [String: Band] = [:], modes: [RadioMode: TimeInterval] = [:], cells: [String: CellUse] = [:]
        var last: [Int: Sample] = [:]
        for sample in samples.sorted(by: { $0.start < $1.start }) {
            let time = sample.duration
            seconds += time
            modes[sample.mode, default: 0] += time
            rsrp.add(sample.values?.rsrp, weight: time)
            sinr.add(sample.values?.sinr, weight: time)
            if let before = last[sample.slot], let a = before.serving?.key, let b = sample.serving?.key,
               a != b, sample.start.timeIntervalSince(before.end) < 30 { changes += 1 }
            last[sample.slot] = sample

            var counted: Set<String> = []
            for cell in sample.cells {
                let values = sample.values(of: cell)
                var use = cells[cell.key] ?? CellUse(cell: cell, lastSeen: sample.end)
                use.cell = cell
                use.seconds += time
                use.rsrp.add(values?.rsrp, weight: time)
                use.lastSeen = sample.end
                cells[cell.key] = use

                guard let name = cell.bandName, let number = cell.band else { continue }
                var band = bands[name] ?? Band(id: name, technology: cell.technology, number: number)
                if counted.insert(name).inserted { band.seconds += time }
                band.rsrp.add(values?.rsrp, weight: time)
                band.sinr.add(values?.sinr, weight: time)
                band.cells.insert(cell.key)
                bands[name] = band
            }
        }
        self.bands = bands.values.sorted { ($1.seconds, $0.id) < ($0.seconds, $1.id) }
        self.modes = RadioMode.allCases.reversed().compactMap { mode in modes[mode].map { (mode, $0) } }
        self.cells = cells.values.sorted { ($1.seconds, $0.id) < ($0.seconds, $1.id) }
    }

    public func share(_ time: TimeInterval) -> Double { seconds > 0 ? time / seconds : 0 }
    public var changesPerHour: Double? { seconds >= 600 ? Double(changes) * 3600 / seconds : nil }
}

/// One line per cell in use, for spreadsheets.
public enum CSV {
    public static func export(_ samples: [Sample]) -> String {
        let time = ISO8601DateFormatter()
        var lines = ["zeit;dauer_s;sim;verbindung;technik;rolle;betreiber;mcc;mnc;band;kanal;frequenz_mhz;bandbreite_mhz;bereich;zelle;pci;rsrp_dbm;rsrq_db;sinr_db;staerke_modem_prozent;breite;laenge"]
        func text(_ value: (some LosslessStringConvertible)?) -> String { value.map { String($0) } ?? "" }
        for s in samples {
            for cell in s.cells.map(Optional.some) + (s.cells.isEmpty ? [nil] : []) {
                let v = cell.flatMap { s.values(of: $0) }
                let columns: [String] = [
                    time.string(from: s.start), String(Int(s.duration.rounded())), String(s.slot), s.mode.rawValue,
                    cell?.technology.rawValue ?? "", cell?.role.rawValue ?? "", cell?.operatorName ?? "",
                    text(cell?.mcc), text(cell?.mnc), cell?.bandName ?? "", text(cell?.channel),
                    cell?.downlinkMHz.map { String(format: "%.2f", $0) } ?? "", text(cell?.bandwidthMHz),
                    text(cell?.area), text(cell?.cellID), text(cell?.physicalID),
                    text(v?.rsrp), text(v?.rsrq), text(v?.sinr), text(s.share.map { Int($0 * 100) }),
                    text(s.latitude), text(s.longitude),
                ]
                lines.append(columns.joined(separator: ";"))
            }
        }
        return lines.joined(separator: "\n") + "\n"
    }
}
