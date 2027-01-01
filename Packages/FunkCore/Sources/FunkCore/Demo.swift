import Foundation

/// Made-up log lines in the format of iOS, for the simulator (which has no modem) and the tests.
public enum Demo {
    /// A QMI message from the modem.
    public static func qmi(message: Int, _ fields: [(type: UInt8, value: [UInt8])]) -> Data {
        let body = fields.flatMap { [$0.type] + little($0.value.count, 2) + $0.value }
        let packet = [0x80, 0x03, 0x01, 0x04] + little(7, 2) + little(message, 2) + little(body.count, 2) + body
        return Data([0x01] + little(packet.count + 2, 2) + packet)
    }

    /// An ARI message of the group "net_cell".
    public static func ari(message: Int, group: Int = 9, _ fields: [(type: Int, value: [UInt8])]) -> Data {
        let body = fields.flatMap { little($0.type << 1 | $0.value.count << 18, 4) + $0.value }
        return Data([0xDE, 0xC0, 0x7E, 0xAB] + little(group << 3 | body.count << 17, 4) + little(message << 6, 2) + [0, 0] + body)
    }

    public static func little(_ value: Int, _ size: Int) -> [UInt8] {
        (0..<size).map { UInt8(truncatingIfNeeded: value >> (8 * $0)) }
    }

    /// Numbers one after another, each with its size in bytes.
    public static func pack(_ numbers: [(value: Int, size: Int)]) -> [UInt8] {
        numbers.flatMap { little($0.value, $0.size) }
    }

    public static func line(_ packet: Data, slot: Int = 1) -> String {
        "QMI: Svc=0x03(NAS) Ind MsgId=0x0051 Sim=\(slot) Bin=[\(packet.base64EncodedString())]"
    }

    public static func lteSignal(rsrp: Int, rsrq: Int, sinr: Double, rssi: Int) -> (type: UInt8, value: [UInt8]) {
        (0x14, little(rssi, 1) + little(rsrq, 1) + little(rsrp, 2) + little(Int(sinr * 10), 2))
    }

    public static func nrSignal(rsrp: Int, rsrq: Int, sinr: Double) -> [(type: UInt8, value: [UInt8])] {
        [(0x17, little(rsrp, 2) + little(Int(sinr * 10), 2)), (0x18, little(rsrq, 2))]
    }

    /// Value of the newest LTE cell info field of QMI.
    public static func lteCell(mcc: Int, mnc: Int, band: Int, tac: Int, cell: Int, channel: Int, pci: Int, blocks: Int) -> [UInt8] {
        pack([(1, 1), (0, 2), (mcc, 2), (mnc, 2), (band - 1, 1), (tac, 4), (cell, 4), (channel, 4), (pci, 2), (0, 8),
              (blocks, 1), (3, 1), (0, 19)])
    }

    public static func nrCell(mcc: Int, mnc: Int, band: Int, tac: Int, cell: Int, channel: Int, pci: Int, mhz: Int) -> [UInt8] {
        pack([(1, 1), (0, 2), (mcc, 2), (mnc, 2), (band, 2), (tac, 4), (cell, 8), (channel, 4), (pci, 2), (0, 8),
              (mhz, 2), (1, 1), (0, 19)])
    }

    /// A drive through the city: every step is a few lines. Repeats.
    public static func lines(step: Int) -> [String] {
        let wave = Int((sin(Double(step) / 3) * 7).rounded())
        switch step / 12 % 4 {
        case 0: // LTE 1800 with 5G 3.5 GHz
            return [
                line(qmi(message: 0x5556, [
                    (0xd3, lteCell(mcc: 262, mnc: 1, band: 3, tac: 45711, cell: 26_115_843, channel: 1300, pci: 214, blocks: 100)),
                    (0xe4, nrCell(mcc: 0, mnc: 0, band: 78, tac: 0, cell: 0, channel: 643_296, pci: 501, mhz: 90)),
                ])),
                neighbors(serving: (3, 1300, 214, 26_115_843, 45711)),
                line(qmi(message: 0x51, [lteSignal(rsrp: -84 + wave, rsrq: -10, sinr: 14.5, rssi: -55)]
                    + nrSignal(rsrp: -91 + wave, rsrq: -11, sinr: 19))),
            ]
        case 1: // LTE 800
            return [
                line(qmi(message: 0x5556, [
                    (0xd3, lteCell(mcc: 262, mnc: 1, band: 8, tac: 45711, cell: 26_120_450, channel: 3749, pci: 77, blocks: 50)),
                ])),
                neighbors(serving: (8, 3749, 77, 26_120_450, 45711)),
                line(qmi(message: 0x51, [lteSignal(rsrp: -101 + wave, rsrq: -13, sinr: 3.2, rssi: -72)])),
            ]
        case 2: // 5G on its own
            return [
                line(qmi(message: 0x5556, [
                    (0xe4, nrCell(mcc: 262, mnc: 1, band: 1, tac: 45711, cell: 5_402_198_017, channel: 428_910, pci: 330, mhz: 20)),
                ])),
                line(qmi(message: 0x51, nrSignal(rsrp: -78 + wave, rsrq: -10, sinr: 22))),
            ]
        default:
            return [
                line(qmi(message: 0x5556, [
                    (0xd3, lteCell(mcc: 262, mnc: 1, band: 1, tac: 45711, cell: 26_115_860, channel: 500, pci: 118, blocks: 75)),
                ])),
                neighbors(serving: (1, 500, 118, 26_115_860, 45711)),
                line(qmi(message: 0x51, [lteSignal(rsrp: -93 + wave, rsrq: -12, sinr: 8.4, rssi: -63)])),
            ]
        }
    }

    public static func neighbors(serving s: (band: Int, channel: Int, pci: Int, cell: Int, tac: Int)) -> String {
        """
        Sent notification to 9 (of 52) clients: cellMonitorUpdate:<SubscriptionContext id=one> info:<CellInfo info=(
                {
                band = \(s.band);
                bandwidth = 100;
                cellID = \(s.cell);
                mcc = 262;
                mnc = 1;
                pid = \(s.pci);
                rat = LTE;
                rsrp = 0;
                rsrq = 0;
                tac = \(s.tac);
                type = serving;
                uarfcn = \(s.channel);
            },
                {
                bandwidth = 50;
                neighborType = 3;
                pci = 211;
                rat = LTE;
                rsrp = "-97";
                rsrq = "-15";
                type = neighbor;
                uarfcn = 6300;
            },
                {
                pci = 76;
                rat = LTE;
                rsrp = "-104";
                rsrq = "-17";
                type = neighbor;
                uarfcn = 1300;
            },
        )>
        """
    }

    /// Three made-up drives of 40 minutes through Berlin, the last one ending at `end`.
    public static func history(end: Date) -> [Sample] {
        let route = [(52.5206, 13.3862), (52.5219, 13.4132), (52.5163, 13.4340), (52.5076, 13.4512), (52.5106, 13.4601)]
        let ticks = 480, step = Recorder.interval
        var samples: [Sample] = []
        for (drive, hoursAgo) in [124.0, 27, 0].enumerated() {
            let begin = end.addingTimeInterval(-hoursAgo * 3600 - Double(ticks) * step)
            var state = RadioState(), recorder = Recorder()
            for tick in 0..<ticks {
                let time = begin.addingTimeInterval(Double(tick) * step)
                // Each part of the city has its network, in the order of `lines`.
                let scene = (tick / 60 + drive) % 4
                for line in lines(step: scene * 12 + tick % 12) { LogLine.parse(line).map { state.apply($0, at: time) } }
                let way = Double(tick) / Double(ticks) * Double(route.count - 1), leg = Int(way), part = way - Double(leg)
                let a = route[leg], b = route[leg + 1], off = Double(drive) * 0.002
                let sample = Sample(start: time, slot: 1, state: state,
                                    latitude: a.0 + (b.0 - a.0) * part + off, longitude: a.1 + (b.1 - a.1) * part)
                recorder.tick(sample).map { samples.append($0) }
            }
            samples += recorder.finish()
        }
        return samples
    }
}
