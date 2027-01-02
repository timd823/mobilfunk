import Foundation

/// Reads little-endian numbers and never runs past the end.
struct Bytes {
    private let data: [UInt8]
    init(_ data: some Sequence<UInt8>) { self.data = Array(data) }

    var count: Int { data.count }
    var isZero: Bool { data.allSatisfy { $0 == 0 } }

    func hex(longest: Int) -> String {
        data.prefix(longest).map { String(format: "%02x", $0) }.joined() + (data.count > longest ? "…" : "")
    }

    func slice(_ start: Int, _ length: Int) -> Bytes? {
        guard start >= 0, length >= 0, start + length <= data.count else { return nil }
        return Bytes(data[start..<start + length])
    }

    func uint(_ at: Int, _ size: Int) -> UInt64? {
        guard at >= 0, at + size <= data.count else { return nil }
        return (0..<size).reduce(0) { $0 | UInt64(data[at + $1]) << (8 * UInt64($1)) }
    }

    /// nil also for "all bits set", which is how the modems write "unknown".
    func number(_ at: Int, _ size: Int) -> Int? {
        guard let value = uint(at, size), value != UInt64.max >> UInt64(64 - 8 * size) else { return nil }
        return Int(value)
    }

    func int8(_ at: Int) -> Int? { uint(at, 1).map { Int(Int8(truncatingIfNeeded: $0)) } }
    func int16(_ at: Int) -> Int? { uint(at, 2).map { Int(Int16(truncatingIfNeeded: $0)) } }
}

private func positive(_ value: Int?) -> Int? { value.flatMap { $0 > 0 ? $0 : nil } }

/// A message between iOS and the modem: QMI (Qualcomm) or ARI (Intel and Apple's C1).
/// The layouts were found out by the SEEMOO Lab of TU Darmstadt for CellGuard; signal values
/// follow libqmi.
public struct ModemPacket {
    public enum Kind: String, Sendable { case qmi = "QMI", ari = "ARI" }

    public let kind: Kind
    /// Service (QMI) or group (ARI).
    public let service: Int
    public let message: Int
    /// From iOS to the modem. Those carry no measurements.
    public let isRequest: Bool
    let fields: [(type: Int, value: Bytes)]

    /// "QMI 03/0051", for the diagnosis.
    public var name: String { String(format: "%@ %02x/%04x", kind.rawValue, service, message) }

    /// `cut` = the log line ended early, then the fields that are whole count.
    public init?(_ data: Data, cut: Bool = false) {
        let b = Bytes(data)
        if b.uint(0, 1) == 0x01 { self.init(qmi: b, cut: cut) } else { self.init(ari: b, cut: cut) }
    }

    private init?(qmi b: Bytes, cut: Bool) {
        // QMUX header (6), transaction (service 0: 2, else 3), message ID and length (4)
        func fits(_ size: UInt64, _ there: Int) -> Bool { Int(size) == there || cut && Int(size) > there }
        guard let length = b.uint(1, 2), fits(length, b.count - 1), let service = b.uint(4, 1) else { return nil }
        let transaction = service == 0 ? 2 : 3
        guard let flags = b.uint(6, 1), let message = b.uint(6 + transaction, 2),
              let size = b.uint(8 + transaction, 2), fits(size, b.count - 10 - transaction) else { return nil }
        kind = .qmi
        self.service = Int(service)
        self.message = Int(message)
        isRequest = flags & (service == 0 ? 0b11 : 0b110) == 0
        var fields: [(Int, Bytes)] = []
        var at = 10 + transaction
        while at < b.count {
            guard let type = b.uint(at, 1), let n = b.uint(at + 1, 2), let value = b.slice(at + 3, Int(n)) else {
                if cut { break }
                return nil
            }
            fields.append((Int(type), value))
            at += 3 + Int(n)
        }
        self.fields = fields
    }

    private init?(ari b: Bytes, cut: Bool) {
        // The fields of the 12 byte header are packed without regard to byte borders.
        guard b.uint(0, 4) == 0xAB7E_C0DE, let word1 = b.uint(4, 4), let word2 = b.uint(8, 2),
              Int(word1 >> 17) == b.count - 12 || cut && Int(word1 >> 17) > b.count - 12 else { return nil }
        kind = .ari
        service = Int(word1 >> 3 & 0x3f)
        message = Int(word2 >> 6)
        isRequest = message < 0x200
        var fields: [(Int, Bytes)] = []
        var at = 12
        while at < b.count {
            guard let head = b.uint(at, 4), let value = b.slice(at + 4, Int(head >> 18)) else {
                if cut { break }
                return nil
            }
            let n = Int(head >> 18)
            fields.append((Int(head >> 1 & 0xfff), value))
            at += 4 + n
        }
        self.fields = fields
    }

    /// Name, and the type and size of each field: shows which layout a modem uses, without any value.
    /// Only for messages about the network, the others have too many shapes.
    public var outline: String {
        guard (kind == .qmi ? [3, 0x22, 0x2a] : [9]).contains(service), !isRequest else { return name + (isRequest ? " Anfrage" : "") }
        return ([name] + fields.map { String(format: "%02x:%d%@", $0.type, $0.value.count, $0.value.isZero ? "-" : "") }).joined(separator: " ")
    }

    /// On which frequencies the modem works right now: its "Frequency Report" (NAS 0x555B), and what
    /// it tells the Wi-Fi chip so that the two do not disturb each other (COEX 0x21 and 0x22).
    /// The layout of the 5G part is not published, so the diagnosis shows the bytes.
    /// They hold frequencies and bandwidths, but no cell ID, place or phone number.
    public var frequencyBytes: String? {
        guard kind == .qmi, !isRequest, service == 3 && message == 0x555b || service == 0x22 && [0x21, 0x22].contains(message) else { return nil }
        return fields.filter { !$0.value.isZero }.map { String(format: "%02x:", $0.type) + $0.value.hex(longest: 124) }.joined(separator: " ")
    }

    private func field(_ type: Int) -> Bytes? { fields.first { $0.type == type }?.value }

    /// SIM slot (1 or 2). QMI has it in the log line instead.
    public var slot: Int? {
        guard kind == .ari, service == 9, let value = field(1)?.uint(0, 4) else { return nil }
        return value == 0 ? 1 : 2
    }

    // MARK: Cells

    /// The cells of a cell info message, nil for every other message. Empty = no reception.
    public var cells: [Cell]? {
        guard !isRequest else { return nil }
        var found: [Cell]
        switch (kind, service, message) {
        case (.qmi, 0x03, 0x5556): found = qmiCells
        case (.ari, 9, 0x207), (.ari, 9, 0x209), (.ari, 9, 0x307), (.ari, 9, 0x308): found = ariCells
        default: return nil
        }
        // 5G without an identity of its own next to LTE is what 5G NSA looks like.
        for i in found.indices where found[i].mcc == nil && found[i].role == .serving { found[i].role = .secondary }
        return found
    }

    /// Takes the newest layout that is there.
    private func first(_ layouts: [(type: Int, size: Int)], prefix: Int, _ read: (Bytes, Int) -> Cell?) -> [Cell] {
        for layout in layouts {
            guard let value = field(layout.type), !value.isZero, value.count > prefix else { continue }
            var size = layout.size
            if (value.count - prefix) % size != 0 {
                // A newer iOS may have added something at the end of each entry.
                let count = prefix == 1 ? value.number(0, 1) ?? 0 : 1
                guard count > 0, (value.count - prefix) % count == 0, (value.count - prefix) / count > size else { continue }
                size = (value.count - prefix) / count
            }
            let cells = stride(from: prefix, to: value.count, by: size).enumerated().compactMap { i, start -> Cell? in
                guard let entry = value.slice(start, layout.size), !entry.isZero, var cell = read(entry, layout.type),
                      cell.channel != nil || cell.cellID != nil else { return nil }
                if i > 0 && cell.technology != .nr { cell.role = .neighbor }
                return cell
            }
            if !cells.isEmpty { return cells }
        }
        return []
    }

    private func identity(_ b: Bytes, _ at: Int) -> (mcc: Int?, mnc: Int?) {
        guard let mcc = b.number(at, 2), (200...999).contains(mcc) else { return (nil, nil) }
        return (mcc, b.number(at + 2, 2))
    }

    private var qmiCells: [Cell] {
        // Every value starts with the number of cells (1 byte).
        let gsm = first([(0xb8, 21)], prefix: 1) { b, _ in
            let id = identity(b, 2)
            return Cell(technology: .gsm, role: .serving, mcc: id.mcc, mnc: id.mnc, area: positive(b.number(7, 2)),
                        cellID: positive(b.number(9, 2)).map(Int64.init), channel: b.number(11, 2))
        }
        let umts = first([(0xb7, 25)], prefix: 1) { b, _ in
            let id = identity(b, 2)
            return Cell(technology: .umts, role: .serving, mcc: id.mcc, mnc: id.mnc, area: positive(b.number(7, 2)),
                        cellID: positive(b.number(9, 4)).map(Int64.init), band: b.number(6, 1).map { $0 + 1 },
                        channel: positive(b.number(13, 2)))
        }
        let lte = first([(0xd3, 50), (0xd2, 31), (0xbc, 28), (0xbb, 26)], prefix: 1) { b, type in
            let id = identity(b, 2)
            let areaSize = type >= 0xd2 ? 4 : 2, channelSize = type == 0xbb ? 2 : 4
            let cell = 7 + areaSize, channel = cell + 4, pci = channel + channelSize
            return Cell(technology: .lte, role: .serving, mcc: id.mcc, mnc: id.mnc, area: positive(b.number(7, areaSize)),
                        cellID: positive(b.number(cell, 4)).map(Int64.init), physicalID: b.number(pci, 2),
                        band: b.number(6, 1).map { $0 + 1 }, channel: b.number(channel, channelSize),
                        bandwidthRaw: positive(b.number(pci + 10, 1)))
        }
        let nr = first([(0xe4, 56), (0xe2, 41), (0xe0, 37)], prefix: 1) { b, type in
            let id = identity(b, 2)
            let cellSize = type == 0xe0 ? 4 : 8
            let channel = 12 + cellSize
            return Cell(technology: .nr, role: .serving, mcc: id.mcc, mnc: id.mnc, area: positive(b.number(8, 4)),
                        cellID: positive(b.number(12, cellSize)).map(Int64.init), physicalID: b.number(channel + 4, 2),
                        band: positive(b.number(6, 2)), channel: positive(b.number(channel, 4)),
                        bandwidthRaw: positive(b.number(channel + 14, 2)), subcarrierRaw: b.number(channel + 16, 1))
        }
        return nr + lte + umts + gsm
    }

    private var ariCells: [Cell] {
        let gsmType = [0x207: 13, 0x209: 9, 0x307: 11, 0x308: 7][message] ?? -1
        let umtsType = [0x207: 10, 0x209: 7, 0x307: 8, 0x308: 5][message] ?? -1
        let lteTypes: [(Int, Int)] = [
            0x207: [(57, 52), (52, 36), (50, 36), (16, 32)], 0x209: [(28, 36), (11, 32)],
            0x307: [(49, 52), (44, 36), (42, 36), (14, 32)], 0x308: [(26, 36), (9, 32)],
        ][message] ?? []
        let nrTypes: [(Int, Int)] = [0x207: [(59, 60), (54, 52)], 0x307: [(51, 60), (46, 52)]][message] ?? []

        let gsm = first([(gsmType, 24)], prefix: 0) { b, _ in
            let id = identity(b, 2)
            return Cell(technology: .gsm, role: .serving, mcc: id.mcc, mnc: id.mnc, area: positive(b.number(8, 2)),
                        cellID: positive(b.number(10, 2)).map(Int64.init), channel: b.number(12, 2))
        }
        let umts = first([(umtsType, 28)], prefix: 0) { b, _ in
            let id = identity(b, 2)
            return Cell(technology: .umts, role: .serving, mcc: id.mcc, mnc: id.mnc, area: positive(b.number(8, 2)),
                        cellID: positive(b.number(12, 4)).map(Int64.init), band: positive(b.number(6, 2)),
                        channel: positive(b.number(16, 2)))
        }
        let lte = first(lteTypes, prefix: 0) { b, _ in
            let id = identity(b, 2)
            let wide = b.count > 32
            return Cell(technology: .lte, role: .serving, mcc: id.mcc, mnc: id.mnc, area: positive(b.number(8, 4)),
                        cellID: positive(b.number(12, 4)).map(Int64.init),
                        physicalID: wide ? b.number(20, 4) : b.number(18, 2), band: positive(b.number(6, 2)),
                        channel: wide ? b.number(16, 4) : b.number(16, 2),
                        bandwidthRaw: positive(b.number(wide ? 32 : 28, 1)))
        }
        let nr = first(nrTypes, prefix: 0) { b, _ in
            let id = identity(b, 4)
            return Cell(technology: .nr, role: .serving, mcc: id.mcc, mnc: id.mnc, area: positive(b.number(12, 4)),
                        cellID: positive(b.number(16, 8)).map(Int64.init), physicalID: b.number(28, 4),
                        band: positive(b.number(8, 4)), channel: positive(b.number(24, 4)),
                        bandwidthRaw: positive(b.number(40, 2)), subcarrierRaw: b.number(42, 2))
        }
        return nr + lte + umts + gsm
    }

    // MARK: Signal

    public var signal: Signal? {
        guard !isRequest else { return nil }
        switch (kind, service, message) {
        case (.qmi, 0x03, 0x0051), (.qmi, 0x03, 0x004f): return qmiSignal
        case (.ari, 9, 0x304): return ariSignal
        default: return nil
        }
    }

    private var qmiSignal: Signal? {
        var signal = Signal()
        signal.gsm = field(0x12)?.int8(0).map { .init(rssi: Double($0)) }
        if let b = field(0x14), let rssi = b.int8(0), let rsrq = b.int8(1), let rsrp = b.int16(2), let snr = b.int16(4),
           (-160 ... -20).contains(rsrp) {
            signal.lte = .init(rsrp: Double(rsrp), rsrq: Double(rsrq), sinr: Double(snr) / 10, rssi: Double(rssi))
        }
        if let b = field(0x17), let rsrp = b.int16(0), (-160 ... -20).contains(rsrp) {
            let unknown = Int(Int16.min)
            signal.nr = .init(rsrp: Double(rsrp),
                              rsrq: field(0x18)?.int16(0).flatMap { $0 == unknown ? nil : Double($0) },
                              sinr: b.int16(2).flatMap { $0 == unknown ? nil : Double($0) / 10 })
        }
        return signal == Signal() ? nil : signal
    }

    private var ariSignal: Signal? {
        func share(_ value: Int, of best: Int) -> Double? {
            guard let v = field(value)?.int8(0), let max = field(best)?.uint(0, 4), max > 0, max <= 127,
                  v >= 0, v <= Int(max) else { return nil }
            return Double(v) / Double(max)
        }
        let strength = share(2, of: 4), quality = share(3, of: 5)
        return strength == nil && quality == nil ? nil : Signal(relativeStrength: strength, relativeQuality: quality)
    }
}
