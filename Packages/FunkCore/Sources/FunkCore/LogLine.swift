import Foundation

/// What a line of the system log says about the mobile network.
public enum ModemEvent: Equatable {
    /// `complete` = the line also lists the neighbours. Empty = no reception.
    case cells(slot: Int?, [Cell], complete: Bool)
    case signal(slot: Int?, Signal)
    /// iOS hides the contents: Apple's logging profile is missing or has expired.
    case hidden
    /// A message that is of no use here, with its name for the diagnosis.
    case other(String)
}

public enum LogLine {
    /// The text iOS itself writes when cells change, or a packet from or to the modem.
    public static func parse(_ message: String) -> ModemEvent? {
        if let start = message.range(of: "Bin=[") {
            return packet(message[start.upperBound...], head: message[..<start.lowerBound])
        }
        if message.contains("CellInfo"), let start = message.range(of: "info=(") {
            return cellText(String(message[start.upperBound...]), head: message[..<start.lowerBound])
        }
        return nil
    }

    private static func packet(_ rest: Substring, head: Substring) -> ModemEvent? {
        guard let end = rest.firstIndex(of: "]") else { return nil }
        let text = rest[..<end]
        if text == "<private>" { return .hidden }
        guard let data = Data(base64Encoded: String(text)), let packet = ModemPacket(data) else { return .other("unlesbar") }
        let slot = packet.slot ?? head.range(of: "Sim=").flatMap { Int(head[$0.upperBound...].prefix { $0.isNumber }) }
        if let cells = packet.cells { return .cells(slot: slot, cells, complete: false) }
        if let signal = packet.signal { return .signal(slot: slot, signal) }
        return .other(packet.name)
    }

    // MARK: Diagnosis

    /// What a line looks like, without anything that tells a person or a place: to find out why a
    /// value is missing on an iPhone that is not at hand.
    public static func outline(_ message: String) -> String {
        if let start = message.range(of: "Bin=[") {
            let text = message[start.upperBound...].prefix { $0 != "]" }
            if text == "<private>" { return "Paket verborgen" }
            guard let data = Data(base64Encoded: String(text)) else { return "Paket unlesbar" }
            return ModemPacket(data)?.outline ?? "Paket unbekannt, \(data.count) Bytes, beginnt mit \(data.prefix(4).map { String(format: "%02x", $0) }.joined())"
        }
        if message.contains("CellInfo"), let start = message.range(of: "info=(") {
            let open = ["rat", "type", "neighbortype", "cellradioaccesstechnology", "celltype", "rsrp", "rsrq", "deploymenttype", "scs"]
            let cells = blocks(String(message[start.upperBound...])).map { values in
                values.keys.sorted().map { open.contains($0) ? "\($0)=\(values[$0]!)" : $0 }.joined(separator: " ")
            }
            return "Text: " + (cells.isEmpty ? "leer" : cells.joined(separator: " | "))
        }
        return "Zeile: " + masked(message)
    }

    /// Keeps plain words and small negative numbers (measurements). Everything in quotes and
    /// everything else with a digit could be a phone number, an ID or a place.
    static func masked(_ message: String) -> String {
        var out = "", word = "", quoted = false
        func keep(_ word: String) -> String {
            guard word.contains(where: \.isNumber) else { return word }
            return word.hasPrefix("-") && word.count <= 4 && Int(word) != nil ? word : "#"
        }
        for c in message {
            if c == "\"" {
                out += quoted ? "…\"" : keep(word) + "\""
                word = ""
                quoted.toggle()
            } else if quoted {
                continue
            } else if c.isLetter || c.isNumber || "-_.+@".contains(c) {
                word.append(c)
            } else {
                out += keep(word) + String(c)
                word = ""
            }
        }
        return String((out + keep(word)).split(whereSeparator: \.isWhitespace).joined(separator: " ").prefix(300))
    }

    // MARK: Text

    /// A list of { key = value; } blocks. Up to iOS 18 the keys have a long prefix.
    private static func cellText(_ body: String, head: Substring) -> ModemEvent? {
        if body.hasPrefix("<private>") { return .hidden }
        return .cells(slot: slot(head), blocks(body).compactMap(cell), complete: true)
    }

    private static func blocks(_ body: String) -> [[String: String]] {
        body.split(separator: "{").dropFirst().map { block in
            var values: [String: String] = [:]
            for entry in (block.split(separator: "}", omittingEmptySubsequences: false).first ?? "").split(separator: ";") {
                let pair = entry.split(separator: "=", maxSplits: 1)
                guard pair.count == 2 else { continue }
                let key = clean(pair[0]).lowercased()
                values[key] = clean(pair[1])
            }
            return values
        }
    }

    private static func clean(_ text: Substring) -> String {
        text.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\"")))
            .replacingOccurrences(of: "kCTCellMonitor", with: "")
    }

    private static func slot(_ head: Substring) -> Int? {
        let text = head.lowercased()
        if text.contains("slotid=ctsubscriptionslotone") || text.contains("id=one") { return 1 }
        if text.contains("slotid=ctsubscriptionslottwo") || text.contains("id=two") { return 2 }
        return nil
    }

    private static func cell(_ v: [String: String]) -> Cell? {
        func number(_ keys: String...) -> Int? { keys.lazy.compactMap { v[$0] }.first.flatMap { Int($0) } }
        func measured(_ key: String) -> Double? {
            // 0 stands for "not measured".
            v[key].flatMap(Double.init).flatMap { $0 < 0 && $0 > -200 ? $0 : nil }
        }

        let technology: Technology
        switch (v["cellradioaccesstechnology"] ?? v["rat"] ?? "").replacingOccurrences(of: "RadioAccessTechnology", with: "") {
        case "GSM": technology = .gsm
        case "UMTS", "UTRAN", "TDSCDMA": technology = .umts
        case "LTE": technology = .lte
        case let name where name.hasPrefix("NR"): technology = .nr // also "NRNSA" and the like
        default: return nil
        }
        let type = (v["celltype"] ?? v["type"] ?? "").lowercased().replacingOccurrences(of: "celltype", with: "")
        let mcc = number("mcc").flatMap { (200...999).contains($0) ? $0 : nil }
        let channel = technology == .nr ? number("nrarfcn", "arfcn", "uarfcn") : number("uarfcn", "earfcn", "arfcn")
        return Cell(technology: technology,
                    role: type.hasPrefix("neighbo") ? .neighbor : mcc == nil ? .secondary : .serving,
                    mcc: mcc, mnc: mcc == nil ? nil : number("mnc"), area: positive(number("tac", "lac")),
                    cellID: positive(number("cellid")).map(Int64.init), physicalID: number("pid", "pci"),
                    band: positive(number("bandinfo", "band")), channel: channel,
                    bandwidthRaw: positive(number("bandwidth")), subcarrierRaw: number("scs"),
                    rsrp: measured("rsrp"), rsrq: measured("rsrq"))
    }

    private static func positive(_ value: Int?) -> Int? { value.flatMap { $0 > 0 ? $0 : nil } }
}
