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
        if rest.hasPrefix("<private>") { return .hidden }
        guard let packet = decode(rest) else { return .other("unlesbar") }
        let slot = packet.slot ?? head.range(of: "Sim=").flatMap { Int(head[$0.upperBound...].prefix { $0.isNumber }) }
        if let cells = packet.cells { return .cells(slot: slot, cells, complete: false) }
        if let signal = packet.signal { return .signal(slot: slot, signal) }
        return .other(packet.name)
    }

    /// The bytes after "Bin=[". In log files they are base64, the live log may spell them
    /// differently: the spelling that gives a whole packet is the right one.
    static func decode(_ rest: Substring) -> ModemPacket? {
        let end = rest.firstIndex(of: "]")
        let text = rest[..<(end ?? rest.endIndex)].trimmingCharacters(in: CharacterSet(charactersIn: " \n<>'\"{}()"))
        let spellings = [Data(base64Encoded: text), hex(text), looseBase64(text), decimal(text)].compactMap { $0 }
        for data in spellings { if let packet = ModemPacket(data) { return packet } }
        guard end == nil else { return nil }
        for data in spellings { if let packet = ModemPacket(data, cut: true) { return packet } }
        return nil
    }

    /// "010C00", "01 0c 00", "0x010c00" or "length = 3, bytes = 0x010c00"
    private static func hex(_ text: String) -> Data? {
        let body = text.range(of: "bytes = ").map { text[$0.upperBound...] } ?? text[...]
        let digits = Array(body.replacingOccurrences(of: "0x", with: "").utf8.filter { !" \n,:-".utf8.contains($0) })
        let values = digits.compactMap { Character(UnicodeScalar($0)).hexDigitValue }
        guard values.count == digits.count, values.count >= 2 else { return nil }
        return Data(stride(from: 0, to: values.count - 1, by: 2).map { UInt8(values[$0] << 4 | values[$0 + 1]) })
    }

    /// Without padding, with line breaks, or cut off.
    private static func looseBase64(_ text: String) -> Data? {
        var clean = text.filter { !$0.isWhitespace && $0 != "=" }.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        if clean.count % 4 == 1 { clean.removeLast() }
        return Data(base64Encoded: clean + String(repeating: "=", count: (4 - clean.count % 4) % 4))
    }

    /// "1, 12, 0"
    private static func decimal(_ text: String) -> Data? {
        let parts = text.split(separator: ",").map { UInt8($0.trimmingCharacters(in: .whitespaces)) }
        return parts.count > 1 && !parts.contains(nil) ? Data(parts.compactMap { $0 }) : nil
    }

    // MARK: Diagnosis

    /// What a line looks like, without anything that tells a person or a place: to find out why a
    /// value is missing on an iPhone that is not at hand.
    public static func outline(_ message: String) -> String {
        if let start = message.range(of: "Bin=[") {
            let rest = message[start.upperBound...]
            if rest.hasPrefix("<private>") { return "Paket verborgen" }
            return decode(rest)?.outline ?? "Paket unlesbar: " + spelling(rest)
        }
        if message.contains("CellInfo"), let start = message.range(of: "info=(") {
            let open = ["rat", "type", "neighbortype", "cellradioaccesstechnology", "celltype", "rsrp", "rsrq", "deploymenttype", "scs"]
            let cells = blocks(String(message[start.upperBound...])).map { values in
                values.keys.sorted().map { open.contains($0) ? "\($0)=\(values[$0]!)" : $0 }.joined(separator: " ")
            }
            return "Text: " + (cells.isEmpty ? "leer" : cells.joined(separator: " | "))
        }
        if let values = SignalReader.measurement(message) {
            let snr = values.snr.map { "\($0.truncatingRemainder(dividingBy: 1) == 0 ? "" : "mit Komma ")\($0 <= -20 ? "bis -20" : $0 < 0 ? "-19 bis 0" : $0 <= 30 ? "0 bis 30" : "über 30")" }
            return "Messung: rsrp \(values.rsrp == nil ? "fehlt" : "da"), snr \(snr ?? "fehlt")"
        }
        if let request = SignalReader.request(message) { return "Messung angefragt: domain=\(request.domain) instance=\(request.instance)" }
        return "Zeile: " + masked(message)
    }

    /// The name, layout and bytes of a message about frequencies, see ModemPacket.frequencyBytes.
    public static func frequencies(_ message: String) -> (layout: String, text: String)? {
        guard let start = message.range(of: "Bin=["), let packet = decode(message[start.upperBound...]),
              let bytes = packet.frequencyBytes, !bytes.isEmpty else { return nil }
        return (packet.outline, "\(packet.name) \(bytes)")
    }

    /// How an unknown text is spelled: which kinds of characters, not which ones.
    private static func spelling(_ text: Substring) -> String {
        let body = text.prefix { $0 != "]" }
        var kinds: [String] = []
        if body.contains(where: \.isNumber) { kinds.append("0-9") }
        if body.contains(where: { ("a"..."f").contains($0) }) { kinds.append("a-f") }
        if body.contains(where: { ("A"..."F").contains($0) }) { kinds.append("A-F") }
        if body.contains(where: { ("g"..."z").contains($0) }) { kinds.append("g-z") }
        if body.contains(where: { ("G"..."Z").contains($0) }) { kinds.append("G-Z") }
        kinds += Set(body.filter { !$0.isLetter && !$0.isNumber }).sorted().map { "„\($0)“" }
        let size = body.count < 8 ? "kurz" : body.count < 200 ? "mittel" : "lang"
        return "beginnt „\(body.prefix(3))“, \(size), Zeichen \(kinds.joined(separator: " "))\(text.contains("]") ? "" : ", ohne Ende")"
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
        // Besides "serving" there are "neighbor" and "detected".
        let inUse = type == "serving" || technology == .nr && !type.hasPrefix("neighbo") && type != "detected"
        return Cell(technology: technology, role: !inUse ? .neighbor : mcc == nil ? .secondary : .serving,
                    mcc: mcc, mnc: mcc == nil ? nil : number("mnc"), area: positive(number("tac", "lac")),
                    cellID: positive(number("cellid")).map(Int64.init), physicalID: number("pid", "pci"),
                    band: positive(number("bandinfo", "band")), channel: channel,
                    bandwidthRaw: positive(number("bandwidth")), subcarrierRaw: number("scs"),
                    rsrp: measured("rsrp"), rsrq: measured("rsrq"))
    }

    private static func positive(_ value: Int?) -> Int? { value.flatMap { $0 > 0 ? $0 : nil } }
}
