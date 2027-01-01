import Foundation

public enum Technology: String, Codable, CaseIterable, Sendable {
    case gsm = "2G", umts = "3G", lte = "LTE", nr = "5G"
}

/// One radio cell as the modem describes it. Values the modem does not know are nil.
public struct Cell: Codable, Equatable, Sendable {
    public enum Role: String, Codable, Sendable {
        /// The cell the iPhone is registered with.
        case serving
        /// A 5G cell next to the LTE one (5G NSA). The modem names no cell ID for it.
        case secondary
        case neighbor
    }

    public var technology: Technology
    public var role: Role
    public var mcc: Int?
    public var mnc: Int?
    /// TAC, in 2G and 3G the LAC.
    public var area: Int?
    public var cellID: Int64?
    /// PCI, only LTE and 5G.
    public var physicalID: Int?
    public var band: Int?
    /// ARFCN, UARFCN, EARFCN or NR-ARFCN.
    public var channel: Int?
    /// As the modem writes it, see `bandwidthMHz`.
    public var bandwidthRaw: Int?
    public var subcarrierRaw: Int?
    public var rsrp: Double?
    public var rsrq: Double?

    public init(technology: Technology, role: Role, mcc: Int? = nil, mnc: Int? = nil, area: Int? = nil,
                cellID: Int64? = nil, physicalID: Int? = nil, band: Int? = nil, channel: Int? = nil,
                bandwidthRaw: Int? = nil, subcarrierRaw: Int? = nil, rsrp: Double? = nil, rsrq: Double? = nil) {
        self.technology = technology
        self.role = role
        self.mcc = mcc
        self.mnc = mnc
        self.area = area
        self.cellID = cellID
        self.physicalID = physicalID
        self.band = band
        self.channel = channel
        self.bandwidthRaw = bandwidthRaw
        self.subcarrierRaw = subcarrierRaw
        self.rsrp = rsrp
        self.rsrq = rsrq
    }

    /// "B20" or "n78". For LTE the channel gives the band away, neighbours come without one.
    public var bandName: String? {
        (band ?? (technology == .lte ? channel.flatMap { Spectrum.lteBand(channel: $0)?.number } : nil)).map { technology == .nr ? "n\($0)" : "B\($0)" }
    }

    public var downlinkMHz: Double? {
        channel.flatMap { Spectrum.downlinkMHz(technology: technology, channel: $0) }
    }

    public var uplinkMHz: Double? {
        guard technology == .lte, let channel else { return nil }
        return Spectrum.lteUplinkMHz(channel: channel)
    }

    public var bandwidthMHz: Double? {
        guard let raw = bandwidthRaw else { return nil }
        switch technology {
        case .lte: return Spectrum.lteBandwidthMHz(raw)
        case .nr: return Spectrum.nrBandwidthMHz(raw, subcarrier: subcarrierRaw)
        case .umts: return 5
        case .gsm: return 0.2
        }
    }

    /// Number of the base station (eNodeB), only LTE: 5G operators choose how the ID is split.
    public var stationID: Int64? {
        technology == .lte ? cellID.map { $0 >> 8 } : nil
    }

    public var sector: Int64? {
        technology == .lte ? cellID.map { $0 & 0xff } : nil
    }

    public var operatorName: String? { Operators.name(mcc: mcc, mnc: mnc) }

    /// Tells cells apart in the statistics. Without an ID the channel and PCI have to do.
    public var key: String {
        if let cellID { return "\(technology.rawValue) \(mcc ?? 0)-\(mnc ?? 0)-\(area ?? 0)-\(cellID)" }
        return "\(technology.rawValue) pci \(physicalID ?? -1)@\(channel ?? -1)"
    }
}

/// What the modem reports about reception.
public struct Signal: Codable, Equatable, Sendable {
    public struct Values: Codable, Equatable, Sendable {
        /// Strength of the cell in dBm.
        public var rsrp: Double?
        /// Quality in dB.
        public var rsrq: Double?
        /// Distance to the noise in dB.
        public var sinr: Double?
        /// Everything on the channel together, in dBm.
        public var rssi: Double?

        public init(rsrp: Double? = nil, rsrq: Double? = nil, sinr: Double? = nil, rssi: Double? = nil) {
            self.rsrp = rsrp
            self.rsrq = rsrq
            self.sinr = sinr
            self.rssi = rssi
        }
    }

    public var gsm: Values?
    public var lte: Values?
    public var nr: Values?
    /// What iOS tells its own services about the connection, without saying if it is LTE or 5G.
    public var system: Values?
    /// Apple's and Intel's modems only give a share of the best value (0...1).
    public var relativeStrength: Double?
    public var relativeQuality: Double?

    public init(gsm: Values? = nil, lte: Values? = nil, nr: Values? = nil, system: Values? = nil,
                relativeStrength: Double? = nil, relativeQuality: Double? = nil) {
        self.gsm = gsm
        self.lte = lte
        self.nr = nr
        self.system = system
        self.relativeStrength = relativeStrength
        self.relativeQuality = relativeQuality
    }

    public func values(for technology: Technology) -> Values? {
        switch technology {
        case .gsm: return gsm
        case .umts: return nil
        case .lte: return lte
        case .nr: return nr
        }
    }
}

public enum SignalLevel: Int, CaseIterable, Comparable, Sendable {
    case none, weak, fair, good, excellent

    public init(rsrp: Double) {
        switch rsrp {
        case (-80)...: self = .excellent
        case (-90)...: self = .good
        case (-100)...: self = .fair
        case (-110)...: self = .weak
        default: self = .none
        }
    }

    public var title: String {
        switch self {
        case .none: return "Sehr schwach"
        case .weak: return "Schwach"
        case .fair: return "Mittel"
        case .good: return "Gut"
        case .excellent: return "Sehr gut"
        }
    }

    public static func < (a: SignalLevel, b: SignalLevel) -> Bool { a.rawValue < b.rawValue }
}
