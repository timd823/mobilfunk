import Foundation

/// Reception in plain text. iOS measures whenever one of its own services asks, and writes down
/// question and answer. Only the question says which SIM it is about.
public struct SignalReader {
    private var questions: [String: Int] = [:]

    public init() {}

    /// What a line of the log says. Lines must come in order.
    public mutating func read(_ message: String) -> ModemEvent? {
        if let request = Self.request(message) {
            // Answers can fail to come, so do not collect forever.
            if questions.count > 100 { questions = [:] }
            if request.domain == 1, (1...2).contains(request.instance) { questions[request.id] = request.instance }
            return nil
        }
        if let values = Self.measurement(message) {
            guard let slot = questions.removeValue(forKey: values.id), let rsrp = values.rsrp else { return nil }
            // -20 is the lowest value there is and also comes with good reception: not measured.
            let sinr = values.snr.flatMap { $0 > -20 && $0 <= 50 ? $0 : nil }
            return .signal(slot: slot, Signal(system: .init(rsrp: rsrp, sinr: sinr)))
        }
        return LogLine.parse(message)
    }

    static func request(_ message: String) -> (id: String, domain: Int, instance: Int)? {
        guard message.contains("invoking getSignalStrengthMeasurements"), let id = id(message),
              let domain = number("domain=", message), let instance = number("instance=", message) else { return nil }
        return (id, Int(domain), Int(instance))
    }

    static func measurement(_ message: String) -> (id: String, rsrp: Double?, snr: Double?)? {
        guard message.contains("result=<CTSignalStrengthMeasurements"), let id = id(message) else { return nil }
        return (id, number("rsrp=", message).flatMap { (-160 ... -20).contains($0) ? $0 : nil }, number("snr=", message))
    }

    /// "(cid=…, rid=…)" is the same in question and answer.
    private static func id(_ message: String) -> String? {
        guard let start = message.range(of: "(cid="), let end = message[start.upperBound...].firstIndex(of: ")") else { return nil }
        return String(message[start.upperBound..<end])
    }

    private static func number(_ name: String, _ message: String) -> Double? {
        message.range(of: name).flatMap { Double(message[$0.upperBound...].prefix { $0.isNumber || "-.".contains($0) }) }
    }
}
