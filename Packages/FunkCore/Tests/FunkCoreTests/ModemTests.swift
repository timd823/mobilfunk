import XCTest
@testable import FunkCore

final class ModemTests: XCTestCase {
    private func cells(_ line: String) throws -> [Cell] {
        guard case .cells(_, let cells, _)? = LogLine.parse(line) else { throw XCTSkip("keine Zellen") }
        return cells
    }

    func testLTEWithNSA() throws {
        let data = Demo.qmi(message: 0x5556, [
            (0xd3, Demo.lteCell(mcc: 262, mnc: 2, band: 20, tac: 70000 % 65535, cell: 26_115_843, channel: 6300, pci: 214, blocks: 50)),
            (0xe4, Demo.nrCell(mcc: 0, mnc: 0, band: 78, tac: 0, cell: 0, channel: 643_296, pci: 501, mhz: 90)),
        ])
        let found = try XCTUnwrap(ModemPacket(data)?.cells)
        XCTAssertEqual(found.count, 2)
        let nr = found[0], lte = found[1]
        XCTAssertEqual(lte.role, .serving)
        XCTAssertEqual(lte.bandName, "B20")
        XCTAssertEqual(lte.operatorName, "Vodafone")
        XCTAssertEqual(lte.cellID, 26_115_843)
        XCTAssertEqual(lte.stationID, 102_015)
        XCTAssertEqual(lte.sector, 3)
        XCTAssertEqual(lte.physicalID, 214)
        XCTAssertEqual(lte.bandwidthMHz, 10)
        XCTAssertEqual(try XCTUnwrap(lte.downlinkMHz), 806, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(lte.uplinkMHz), 847, accuracy: 0.001)
        XCTAssertEqual(nr.role, .secondary)
        XCTAssertNil(nr.cellID)
        XCTAssertEqual(nr.bandName, "n78")
        XCTAssertEqual(nr.physicalID, 501)
        XCTAssertEqual(nr.bandwidthMHz, 90)
        XCTAssertEqual(try XCTUnwrap(nr.downlinkMHz), 3649.44, accuracy: 0.001)
    }

    func testOldLayouts() throws {
        // LTE v1: 2 byte TAC and channel
        let lte = Demo.pack([(1, 1), (0, 2), (262, 2), (3, 2), (2, 1), (50_000, 2), (1_234_567, 4), (1801, 2), (33, 2), (0, 8), (100, 1)])
        XCTAssertEqual(lte.count, 27)
        let cell = try XCTUnwrap(ModemPacket(Demo.qmi(message: 0x5556, [(0xbb, lte)]))?.cells?.first)
        XCTAssertEqual([cell.area, cell.channel, cell.physicalID, cell.band], [50_000, 1801, 33, 3])
        XCTAssertEqual(cell.bandwidthMHz, 20)
    }

    func testARICells() throws {
        let lte = Demo.pack([(0, 2), (262, 2), (1, 2), (8, 2), (45_711, 4), (26_120_450, 4), (3749, 4), (77, 4), (0, 8), (50, 1), (3, 1), (0, 18)])
        let nr = Demo.pack([(0, 4), (0, 4), (28, 4), (0, 4), (0, 8), (154_570, 4), (9, 4), (0, 8), (10, 2), (0, 2), (0, 16)])
        XCTAssertEqual(lte.count, 52)
        XCTAssertEqual(nr.count, 60)
        // The modem always sends room for two 5G cells.
        let data = Demo.ari(message: 0x307, [(1, Demo.little(1, 4)), (49, lte), (51, nr + [UInt8](repeating: 0, count: 60))])
        let packet = try XCTUnwrap(ModemPacket(data))
        XCTAssertEqual(packet.slot, 2)
        let found = try XCTUnwrap(packet.cells)
        XCTAssertEqual(found.map(\.bandName), ["n28", "B8"])
        XCTAssertEqual(found.map(\.role), [.secondary, .serving])
        XCTAssertEqual(found[1].cellID, 26_120_450)
        XCTAssertEqual(found[1].physicalID, 77)
        XCTAssertEqual(try XCTUnwrap(found[0].downlinkMHz), 772.85, accuracy: 0.001)
    }

    func testSignal() throws {
        let line = Demo.line(Demo.qmi(message: 0x51, [Demo.lteSignal(rsrp: -101, rsrq: -13, sinr: -3.2, rssi: -72)]
            + Demo.nrSignal(rsrp: -91, rsrq: -11, sinr: 19)), slot: 2)
        guard case .signal(let slot, let signal)? = LogLine.parse(line) else { return XCTFail() }
        XCTAssertEqual(slot, 2)
        XCTAssertEqual(signal.lte, .init(rsrp: -101, rsrq: -13, sinr: -3.2, rssi: -72))
        XCTAssertEqual(signal.nr, .init(rsrp: -91, rsrq: -11, sinr: 19))
        // 5G not there: the modem writes 0x8000
        let without = Demo.qmi(message: 0x51, [(0x17, Demo.little(0x8000, 2) + Demo.little(0x8000, 2)), (0x18, Demo.little(0x8000, 2))])
        XCTAssertNil(ModemPacket(without)?.signal)
        let ari = Demo.ari(message: 0x304, [(1, Demo.little(0, 4)), (2, [30]), (3, [20]), (4, Demo.little(60, 4)), (5, Demo.little(40, 4))])
        XCTAssertEqual(ModemPacket(ari)?.signal, Signal(relativeStrength: 0.5, relativeQuality: 0.5))
    }

    func testBrokenPacketsAreRejected() {
        let good = Demo.qmi(message: 0x5556, [(0xd3, Demo.lteCell(mcc: 262, mnc: 1, band: 3, tac: 1, cell: 2, channel: 1300, pci: 3, blocks: 100))])
        let ari = Demo.ari(message: 0x307, [(1, [0, 0, 0, 0]), (49, [UInt8](repeating: 7, count: 52))])
        for data in [good, ari] {
            for length in 0..<data.count { XCTAssertNil(ModemPacket(data.prefix(length))) }
            // Random damage must never crash.
            var random = SystemRandomNumberGenerator()
            for _ in 0..<3000 {
                var broken = data
                for _ in 0..<4 { broken[Int.random(in: 0..<broken.count, using: &random)] = .random(in: 0...255, using: &random) }
                let packet = ModemPacket(broken)
                _ = packet?.cells?.map { ($0.downlinkMHz, $0.bandwidthMHz, $0.key) }
                _ = packet?.signal
            }
        }
    }

    func testHiddenAndForeignLines() {
        XCTAssertEqual(LogLine.parse("QMI: Svc=0x03(NAS) Ind MsgId=0x0051 Sim=1 Bin=[<private>]"), .hidden)
        XCTAssertEqual(LogLine.parse("x CellInfo info=(<private>)"), .hidden)
        XCTAssertNil(LogLine.parse("Something else"))
        XCTAssertEqual(LogLine.parse(Demo.line(Demo.qmi(message: 0x24, []))), .other("QMI 03/0024"))
    }

    func testTextOfIOS26() throws {
        let found = try cells(Demo.neighbors(serving: (3, 1300, 214, 26_115_843, 45711)))
        XCTAssertEqual(found.map(\.role), [.serving, .neighbor, .neighbor])
        XCTAssertEqual(found[0].bandName, "B3")
        XCTAssertNil(found[0].rsrp) // 0 = not measured
        XCTAssertEqual(found[1].rsrp, -97)
        XCTAssertEqual(found[1].channel, 6300)
        XCTAssertEqual(found[1].physicalID, 211)
    }

    func testTextUpToIOS18() throws {
        let line = """
        cellMonitorUpdate:<CTXPCServiceSubscriptionContext 0xb0 slotID=CTSubscriptionSlotTwo, label="Secondary"> info:<CTCellInfo 0xb1, info=(
            {
            kCTCellMonitorBandInfo = 7;
            kCTCellMonitorBandwidth = 100;
            kCTCellMonitorCellId = 1234567;
            kCTCellMonitorCellRadioAccessTechnology = kCTCellMonitorRadioAccessTechnologyLTE;
            kCTCellMonitorCellType = kCTCellMonitorCellTypeServing;
            kCTCellMonitorMCC = 262;
            kCTCellMonitorMNC = 3;
            kCTCellMonitorPID = 12;
            kCTCellMonitorTAC = 12345;
            kCTCellMonitorUARFCN = 3350;
        }
        )>
        """
        guard case .cells(let slot, let found, let complete)? = LogLine.parse(line) else { return XCTFail() }
        XCTAssertEqual(slot, 2)
        XCTAssertTrue(complete)
        XCTAssertEqual(found.first?.role, .serving)
        XCTAssertEqual(found.first?.operatorName, "o2")
        XCTAssertEqual(found.first?.bandwidthMHz, 20)
        XCTAssertEqual(try XCTUnwrap(found.first?.downlinkMHz), 2680, accuracy: 0.001)
    }

    func testSpectrum() {
        // Edges from the 3GPP tables
        XCTAssertEqual(Spectrum.downlinkMHz(technology: .lte, channel: 9210)!, 758, accuracy: 0.001)
        XCTAssertEqual(Spectrum.downlinkMHz(technology: .lte, channel: 40_620)!, 2593, accuracy: 0.001)
        XCTAssertEqual(Spectrum.downlinkMHz(technology: .nr, channel: 620_000)!, 3300, accuracy: 0.001)
        XCTAssertEqual(Spectrum.downlinkMHz(technology: .nr, channel: 2_054_166)!, 26_500.02, accuracy: 0.001)
        XCTAssertEqual(Spectrum.downlinkMHz(technology: .gsm, channel: 1)!, 935.2, accuracy: 0.001)
        XCTAssertEqual(Spectrum.downlinkMHz(technology: .umts, channel: 10_562)!, 2112.4, accuracy: 0.001)
        XCTAssertNil(Spectrum.downlinkMHz(technology: .lte, channel: 30_000))
        for (a, b) in zip(Spectrum.lte, Spectrum.lte.dropFirst()) {
            XCTAssertLessThan(a.channels.upperBound, b.channels.lowerBound)
        }
        XCTAssertEqual(Spectrum.nrBandwidthMHz(273, subcarrier: 1), 100)
        XCTAssertEqual(Spectrum.nrBandwidthMHz(106, subcarrier: 0), 20)
        XCTAssertNil(Spectrum.nrBandwidthMHz(106, subcarrier: nil))
        XCTAssertNil(Spectrum.nrBandwidthMHz(25, subcarrier: 0))
    }

    func testLongerEntriesOfANewerSystem() {
        let nr = Demo.nrCell(mcc: 0, mnc: 0, band: 3, tac: 0, cell: 0, channel: 372_000, pci: 5, mhz: 20) + [9, 9, 9]
        let cells = ModemPacket(Demo.qmi(message: 0x5556, [(0xe4, nr)]))?.cells
        XCTAssertEqual(cells?.map(\.bandName), ["n3"])
        XCTAssertEqual(cells?.first?.bandwidthMHz, 20)
    }

    func testOutlineTellsNothingPersonal() {
        let lines = Demo.lines(step: 0)
        XCTAssertEqual(LogLine.outline(lines[0]), "QMI 03/5556 d3:51 e4:57")
        let text = LogLine.outline(lines[1])
        XCTAssertTrue(text.contains("rat=LTE") && text.contains("rsrp=-97") && text.contains("cellid"), text)
        for secret in ["26115843", "45711", "262", "1300", "6300"] { XCTAssertFalse(text.contains(secret), secret) }
        XCTAssertEqual(LogLine.outline("QMI: Bin=[<private>]"), "Paket verborgen")
        XCTAssertEqual(LogLine.outline("phone=+4915100000 a=\"Tim 1\" id=AB12-C rsrp=-97 big=-12345 SignalStrength x"),
                       "Zeile: phone=# a=\"…\" id=# rsrp=-97 big=# SignalStrength x")
    }

    func testSpellingsOfTheLiveLog() throws {
        let data = Demo.qmi(message: 0x5556, [(0xe4, Demo.nrCell(mcc: 0, mnc: 0, band: 3, tac: 0, cell: 0, channel: 372_000, pci: 5, mhz: 20))])
        let hex = data.map { String(format: "%02X", $0) }, plain = data.base64EncodedString()
        let spellings = [plain, plain.replacingOccurrences(of: "=", with: ""), "'\(plain)'", "<\(plain)>", hex.joined(), hex.joined(separator: " "),
                         "<" + hex.joined(separator: " ").lowercased() + ">", "0x" + hex.joined().lowercased(), hex.map { "0x" + $0 }.joined(separator: ", "),
                         "{length = \(data.count), bytes = 0x\(hex.joined().lowercased())}", data.map { String($0) }.joined(separator: ", ")]
        for text in spellings {
            guard case .cells(let slot, let cells, _)? = LogLine.parse("QMI: Svc=0x03(NAS) Ind Sim=2 Bin=[\(text)]") else { XCTFail(text); continue }
            XCTAssertEqual(slot, 2)
            XCTAssertEqual(cells.map(\.bandName), ["n3"], text)
        }
        // Cut off in the field after the cell.
        let long = Demo.qmi(message: 0x5556, [(0xe4, Demo.nrCell(mcc: 0, mnc: 0, band: 3, tac: 0, cell: 0, channel: 372_000, pci: 5, mhz: 20)),
                                              (0xf0, [UInt8](repeating: 7, count: 300))])
        for text in [long.base64EncodedString(), long.map { String(format: "%02x", $0) }.joined()] {
            let line = "QMI: Bin=[" + text.prefix(201)
            guard case .cells(_, let cells, _)? = LogLine.parse(line) else { XCTFail(line); continue }
            XCTAssertEqual(cells.map(\.bandName), ["n3"])
        }
        XCTAssertEqual(LogLine.outline("QMI: Bin=[zz 12~]"), "Paket unlesbar: beginnt „zz “, kurz, Zeichen 0-9 g-z „ “ „~“")
    }

    func testReceptionInPlainText() {
        func ask(_ id: Int, _ sim: Int) -> String { "Client [x (12)] (cid=7, rid=\(id)) invoking getSignalStrengthMeasurementsAsync:<ServiceDescriptor domain=1, instance=\(sim)>" }
        func answer(_ id: Int, _ rsrp: Int, _ snr: String) -> String { "Sending reply for request (cid=7, rid=\(id)): getSignalStrengthMeasurementsAsync: result=<CTSignalStrengthMeasurements 0x1, rsrp=\(rsrp), snr=\(snr)>, error=(null)" }
        var reader = SignalReader()
        XCTAssertNil(reader.read(ask(1, 1)))
        XCTAssertNil(reader.read(ask(2, 2)))
        XCTAssertEqual(reader.read(answer(2, -110, "-20")), .signal(slot: 2, Signal(system: .init(rsrp: -110))))
        XCTAssertEqual(reader.read(answer(1, -90, "12.5")), .signal(slot: 1, Signal(system: .init(rsrp: -90, sinr: 12.5))))
        XCTAssertNil(reader.read(answer(3, -90, "1")), "nobody knows which SIM")
        XCTAssertEqual(LogLine.outline(ask(1, 2)), "Messung angefragt: domain=1 instance=2")
        XCTAssertEqual(LogLine.outline(answer(1, -90, "12.5")), "Messung: rsrp da, snr mit Komma 0 bis 30")

        // Packets know more, the text fills the gap.
        var s = RadioState()
        let cell = Cell(technology: .lte, role: .serving, mcc: 262, mnc: 2, cellID: 300, band: 1, channel: 100)
        s.apply(.cells(slot: 1, [cell], complete: false), at: Date())
        s.apply(.signal(slot: 1, Signal(system: .init(rsrp: -90))), at: Date())
        XCTAssertEqual(s.values?.rsrp, -90)
        s.apply(.signal(slot: 1, Signal(lte: .init(rsrp: -85))), at: Date())
        s.apply(.signal(slot: 1, Signal(system: .init(rsrp: -91))), at: Date())
        XCTAssertEqual(s.values?.rsrp, -85)
    }

    func testDetectedCellIsANeighbour() {
        let line = "x <SubscriptionContext id=one> info:<CellInfo info=( { band = 1; cellID = 300; mcc = 262; mnc = 2; rat = LTE; type = serving; uarfcn = 100; }, { cellID = 44; lac = 5; mcc = 262; mnc = 2; rat = GSM; type = detected; }, )>"
        guard case .cells(_, let cells, _)? = LogLine.parse(line) else { return XCTFail() }
        XCTAssertEqual(cells.map(\.role), [.serving, .neighbor])
    }

    func testNeighboursStayForAWhile() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        let a = Cell(technology: .lte, role: .serving, mcc: 262, mnc: 2, cellID: 300, channel: 100)
        let b = Cell(technology: .lte, role: .neighbor, physicalID: 7, channel: 1300)
        let c = Cell(technology: .lte, role: .neighbor, mcc: 262, mnc: 2, cellID: 301)
        var s = RadioState()
        s.apply(.cells(slot: 1, [a, b, c], complete: true), at: now)
        s.apply(.cells(slot: 1, [a], complete: true), at: now + 30)
        s.apply(.cells(slot: 1, [a], complete: false), at: now + 60)
        XCTAssertEqual(s.neighbors, [b, c])
        // Seen again, and the other one is the cell in use now.
        var used = c
        used.role = .serving
        s.apply(.cells(slot: 1, [used, b], complete: true), at: now + 90)
        XCTAssertEqual(s.neighbors, [b])
        s.apply(.cells(slot: 1, [used], complete: true), at: now + 200)
        XCTAssertEqual(s.neighbors, [b])
        s.apply(.cells(slot: 1, [used], complete: true), at: now + 211)
        XCTAssertEqual(s.neighbors, [])
    }

    func testFrequencyBytes() throws {
        func line(_ service: UInt8, _ message: Int, _ fields: [(UInt8, [UInt8])], answer: Bool = true) -> String {
            var data = Demo.qmi(message: message, fields.map { (type: $0.0, value: $0.1) })
            data[4] = service
            if !answer { data[6] = 0 }
            return "QMI: Sim=1 Bin=[\(data.base64EncodedString())]"
        }
        let band: [UInt8] = [0x9e, 7, 0, 0, 20, 0, 0, 0]
        let found = try XCTUnwrap(LogLine.frequencies(line(0x22, 0x21, [(0x10, band), (0x11, [0, 0])])))
        XCTAssertEqual(found.text, "QMI 22/0021 10:9e07000014000000")
        XCTAssertEqual(found.layout, "QMI 22/0021 10:8 11:2-")
        XCTAssertNotNil(LogLine.frequencies(line(3, 0x555b, [(0xb2, band)])))
        XCTAssertNil(LogLine.frequencies(line(3, 0x555b, [(0xb2, band)], answer: false)))
        // Messages with cell IDs never show their bytes.
        for message in [0x5556, 0x0051, 0x004e, 0x0034] { XCTAssertNil(LogLine.frequencies(line(3, message, [(0xb2, band)]))) }
        XCTAssertNil(LogLine.frequencies(line(1, 0x21, [(0x10, band)])))
    }
}
