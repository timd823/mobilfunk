import XCTest
@testable import FunkCore

final class MobileDataGuideTests: XCTestCase {
    private let begin = Date(timeIntervalSince1970: 1_000_000)
    private var guide = MobileDataGuide()

    @discardableResult
    private func step(_ seconds: Double, _ network: MobileDataGuide.Network, connected: Bool = false, wanted: Bool = true) -> Bool {
        guide.step(network: network, wanted: wanted, connected: connected, at: begin + seconds)
    }

    func testWholeWay() {
        step(0, .cellular)
        step(5, .cellular)
        XCTAssertNil(guide.phase, "it may work by itself")
        step(6, .cellular)
        XCTAssertEqual(guide.phase, .turnOff)
        XCTAssertFalse(step(20, .cellular))
        XCTAssertTrue(step(21, .none), "try at once")
        XCTAssertEqual(guide.phase, .connecting)
        XCTAssertFalse(step(22, .none), "but only once")
        step(25, .none, connected: true)
        XCTAssertEqual(guide.phase, .turnOn)
        step(40, .none, connected: true)
        XCTAssertEqual(guide.phase, .turnOn)
        step(41, .cellular, connected: true)
        XCTAssertNil(guide.phase)
    }

    func testNotNeeded() {
        for t in 0..<60 { step(Double(t), .wifi) }
        XCTAssertNil(guide.phase)
        for t in 60..<120 { step(Double(t), .cellular, connected: true) }
        XCTAssertNil(guide.phase)
        for t in 120..<180 { step(Double(t), .cellular, wanted: false) }
        XCTAssertNil(guide.phase)
        for t in 180..<240 { step(Double(t), .none) }
        XCTAssertNil(guide.phase, "already off")
        // Worked by itself or Wi-Fi came while the message was there
        guide.open(at: begin + 240)
        XCTAssertFalse(step(241, .cellular, connected: true))
        XCTAssertNil(guide.phase)
        guide.open(at: begin + 250)
        XCTAssertTrue(step(251, .wifi))
        XCTAssertNil(guide.phase)
    }

    func testLater() {
        guide.open(at: begin)
        guide.close(at: begin)
        for t in 0..<299 { step(Double(t), .cellular) }
        XCTAssertNil(guide.phase)
        step(300, .cellular)
        XCTAssertEqual(guide.phase, .turnOff)
        // Recording was stopped
        step(301, .cellular, wanted: false)
        XCTAssertNil(guide.phase)
    }

    func testTrouble() {
        guide.open(at: begin)
        step(1, .none)
        XCTAssertFalse(guide.isStuck(at: begin + 20))
        XCTAssertTrue(guide.isStuck(at: begin + 30))
        // LocalDevVPN went off with mobile data: keep helping
        step(31, .none, wanted: false)
        XCTAssertEqual(guide.phase, .connecting)
        // Mobile data on again too early
        step(32, .cellular)
        XCTAssertEqual(guide.phase, .turnOff)
        // iOS keeps reporting mobile data although it is off
        guide.insist(at: begin + 33)
        step(34, .cellular)
        XCTAssertEqual(guide.phase, .connecting)
        step(35, .cellular, connected: true)
        step(36, .cellular, connected: true)
        XCTAssertEqual(guide.phase, .turnOn)
        // Connection lost after switching it on again: do not nag
        guide.close(at: begin + 40)
        for t in 41..<200 { step(Double(t), .cellular) }
        XCTAssertNil(guide.phase)
    }
}
