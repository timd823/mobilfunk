import XCTest
@testable import FunkCore

final class StatisticsTests: XCTestCase {
    private let begin = Date(timeIntervalSince1970: 1_800_000_000)

    private func state(_ lines: [String]) -> RadioState {
        var state = RadioState()
        for line in lines { LogLine.parse(line).map { state.apply($0, at: begin) } }
        return state
    }

    func testStateJoinsPacketTextAndSignal() {
        let nsa = state(Demo.lines(step: 0))
        XCTAssertEqual(nsa.mode, .nsa)
        XCTAssertEqual(nsa.serving?.bandName, "B3")
        XCTAssertEqual(nsa.secondary?.bandName, "n78")
        XCTAssertEqual(nsa.neighbors.count, 2)
        XCTAssertEqual(nsa.values?.rsrp, -84)
        XCTAssertEqual(nsa.level, .good)
        XCTAssertEqual(state(Demo.lines(step: 12)).mode, .lte)
        let sa = state(Demo.lines(step: 24))
        XCTAssertEqual(sa.mode, .sa)
        XCTAssertEqual(sa.serving?.cellID, 5_402_198_017)
    }

    func testNewCellForgetsOldSignal() {
        var s = state(Demo.lines(step: 0))
        s.apply(LogLine.parse(Demo.lines(step: 12)[0])!, at: begin)
        XCTAssertEqual(s.serving?.bandName, "B8")
        XCTAssertNil(s.values)
        XCTAssertEqual(s.mode, .lte)
        XCTAssertEqual(s.neighbors.count, 2, "the neighbours are still around")
        s.apply(.cells(slot: 1, [], complete: false), at: begin)
        XCTAssertTrue(s.neighbors.isEmpty)
        XCTAssertEqual(s.mode, .none)
    }

    private func record(seconds: Int, pauseAt: Int? = nil, _ line: (Int) -> Int) -> [Sample] {
        var recorder = Recorder(), out: [Sample] = []
        for t in stride(from: 0, to: seconds, by: 5) {
            let shift = pauseAt.map { t >= $0 ? 3600 : 0 } ?? 0
            let sample = Sample(start: begin.addingTimeInterval(Double(t + shift)), slot: 1, state: state(Demo.lines(step: line(t))))
            recorder.tick(sample).map { out.append($0) }
        }
        return out + recorder.finish()
    }

    func testEqualSamplesAreJoinedAndTimeAddsUp() {
        let samples = record(seconds: 305) { _ in 0 }
        XCTAssertEqual(samples.count, 5)
        XCTAssertEqual(samples.map(\.duration).reduce(0, +), 300, accuracy: 0.001)
    }

    func testPauseIsNotCounted() {
        let samples = record(seconds: 205, pauseAt: 100) { _ in 0 }
        XCTAssertEqual(samples.map(\.duration).reduce(0, +), 195, accuracy: 0.001)
    }

    func testShares() throws {
        // 60 s 5G NSA (B3 + n78), then 180 s LTE B8
        let stats = Statistics(record(seconds: 245) { $0 < 60 ? 0 : 12 })
        XCTAssertEqual(stats.seconds, 240, accuracy: 0.001)
        XCTAssertEqual(stats.bands.map(\.id), ["B8", "B3", "n78"])
        XCTAssertEqual(stats.share(stats.bands[0].seconds), 0.75, accuracy: 0.001)
        XCTAssertEqual(stats.share(stats.bands[2].seconds), 0.25, accuracy: 0.001)
        XCTAssertEqual(stats.bands[2].rsrp.mean, -91)
        XCTAssertEqual(stats.changes, 1)
        XCTAssertEqual(stats.modes.map(\.mode), [.nsa, .lte])
        let b8 = Double(-101 + Int((sin(4.0) * 7).rounded()))
        XCTAssertEqual(try XCTUnwrap(stats.rsrp.mean), (-84 * 60 + b8 * 180) / 240, accuracy: 0.001)
        XCTAssertEqual(stats.rsrp.maximum, -84)
    }

    func testEmpty() {
        let stats = Statistics([])
        XCTAssertEqual(stats.share(0), 0)
        XCTAssertNil(stats.rsrp.mean)
    }

    func testCSVAndStorageFormat() throws {
        let samples = record(seconds: 30) { _ in 0 }
        let lines = CSV.export(samples).split(separator: "\n")
        XCTAssertEqual(lines.count, 1 + samples.count * 2)
        for line in lines { XCTAssertEqual(line.split(separator: ";", omittingEmptySubsequences: false).count, 22) }
        XCTAssertTrue(lines[1].contains("Telekom;262;1;B3;1300;1815.00;20.0;45711;26115843;214;-84.0"))
        let copy = try JSONDecoder().decode([Sample].self, from: JSONEncoder().encode(samples))
        XCTAssertEqual(copy, samples)
    }

    private let anchor = Cell(technology: .lte, role: .serving, mcc: 262, mnc: 2, area: 1, cellID: 300, band: 1, channel: 100)
    private let extra = Cell(technology: .nr, role: .secondary, physicalID: 5, band: 3, channel: 372_000)

    func test5GFromOnlyOneSource() {
        // The text knows the 5G cell, the packets do not. In both orders.
        for textFirst in [true, false] {
            var s = RadioState()
            if textFirst { s.apply(.cells(slot: 1, [anchor, extra], complete: true), at: begin) }
            s.apply(.cells(slot: 1, [anchor], complete: false), at: begin)
            if !textFirst { s.apply(.cells(slot: 1, [anchor, extra], complete: true), at: begin) }
            XCTAssertEqual(s.mode, .nsa)
            XCTAssertEqual(s.secondary?.bandName, "n3")
            s.apply(.cells(slot: 1, [anchor], complete: true), at: begin)
            XCTAssertEqual(s.mode, .lte)
        }
        // Packets that saw it start also see it end.
        var s = RadioState()
        s.apply(.cells(slot: 1, [anchor, extra], complete: false), at: begin)
        s.apply(.cells(slot: 1, [anchor, extra], complete: true), at: begin)
        s.apply(.cells(slot: 1, [anchor], complete: false), at: begin)
        XCTAssertEqual(s.mode, .lte)
    }

    func test5GInMessagesOfItsOwn() {
        var s = RadioState()
        s.apply(.cells(slot: 1, [anchor], complete: false), at: begin)
        s.apply(.cells(slot: 1, [extra], complete: false), at: begin)
        XCTAssertEqual(s.serving, anchor)
        XCTAssertEqual(s.secondary, extra)
        s.apply(.cells(slot: 1, [anchor], complete: false), at: begin.addingTimeInterval(5))
        XCTAssertEqual(s.mode, .nsa)
        s.apply(.cells(slot: 1, [anchor], complete: false), at: begin.addingTimeInterval(90))
        XCTAssertEqual(s.mode, .lte)
        s.apply(.cells(slot: 1, [], complete: false), at: begin.addingTimeInterval(91))
        XCTAssertEqual(s.mode, .none)
        XCTAssertTrue(s.active.isEmpty)
    }

    func testSystemKnows5G() {
        var s = RadioState()
        s.systemSaysNSA = true
        XCTAssertEqual(s.mode, .none)
        s.apply(.cells(slot: 1, [anchor], complete: false), at: begin)
        XCTAssertEqual(s.mode, .nsa)
    }

    func testMapJoinsPlaces() throws {
        let samples = Demo.history(end: begin)
        let drive = samples.map(\.duration).reduce(0, +)
        XCTAssertEqual(drive, 3 * 479 * 5, accuracy: 0.001)
        XCTAssertTrue(samples.allSatisfy { $0.end <= begin })
        for limit in [5, 50, 300] {
            let spots = MapSpots.join(samples, limit: limit)
            XCTAssertLessThanOrEqual(spots.count, limit)
            XCTAssertFalse(spots.isEmpty)
            XCTAssertEqual(spots.map(\.seconds).reduce(0, +), drive, accuracy: 0.01)
        }
        let only = MapSpots.join(samples, band: "n78", limit: 300)
        XCTAssertTrue(only.allSatisfy { $0.bands.contains("n78") && $0.rsrp! < -80 })
        XCTAssertTrue(MapSpots.join([], limit: 300).isEmpty)
    }

    func testBandOfNeighbour() {
        let n = state(Demo.lines(step: 0)).neighbors
        XCTAssertEqual(n.map(\.bandName), ["B20", "B3"])
    }

    func testRecorderShowsCurrent() {
        var recorder = Recorder()
        for t in [0.0, 5, 10] {
            XCTAssertNil(recorder.tick(Sample(start: begin.addingTimeInterval(t), slot: 1, state: state(Demo.lines(step: 0)))))
        }
        XCTAssertEqual(recorder.current.map(\.duration), [10])
        XCTAssertEqual(recorder.finish().count, 1)
        XCTAssertTrue(recorder.current.isEmpty)
    }

    func testLevels() {
        XCTAssertEqual(SignalLevel(rsrp: -80), .excellent)
        XCTAssertEqual(SignalLevel(rsrp: -95), .fair)
        XCTAssertEqual(SignalLevel(rsrp: -130), SignalLevel.none)
        XCTAssertEqual(SignalLevel(rsrp: nil, share: 1), .excellent)
        XCTAssertNil(SignalLevel(rsrp: nil, share: nil))
    }
}
