import XCTest
@testable import FunkCore

final class ChangelogTests: XCTestCase {
    private let text = "# Änderungen\n\n## 0.1.10\n\n- Zehn\n  geht weiter\n- Noch was\n\n## 0.1.9\n\n- Neun\n\n## 0.1.8\n- Acht\n"

    func testParse() {
        let releases = Release.parse(text)
        XCTAssertEqual(releases.map(\.version), ["0.1.10", "0.1.9", "0.1.8"])
        XCTAssertEqual(releases[0].changes, ["Zehn geht weiter", "Noch was"])
        XCTAssertEqual(releases[2].changes, ["Acht"])
        XCTAssertEqual(Release.parse(""), [])
    }

    func testNews() {
        let releases = Release.parse(text)
        func news(_ seen: String, _ current: String) -> [String] { Release.news(in: releases, after: seen, upTo: current).map(\.version) }
        XCTAssertEqual(news("0.1.9", "0.1.10"), ["0.1.10"])
        XCTAssertEqual(news("0.1.8", "0.1.10"), ["0.1.10", "0.1.9"], "a skipped version is news too")
        XCTAssertEqual(news("0.1.10", "0.1.10"), [])
        XCTAssertEqual(news("0.1.10", "0.1.9"), [], "older version installed again")
        XCTAssertEqual(news("0.1.8", "0.1.9"), ["0.1.9"])
    }

    /// The file in the repository is what the app shows.
    func testRealFile() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../../..").standardized
        guard let text = try? String(contentsOf: root.appendingPathComponent("CHANGELOG.md"), encoding: .utf8),
              let project = try? String(contentsOf: root.appendingPathComponent("project.yml"), encoding: .utf8) else { throw XCTSkip("only the package is here") }
        let releases = Release.parse(text)
        XCTAssertTrue(project.contains("MARKETING_VERSION: \"\(releases[0].version)\""), "the newest section is not the version of the app")
        XCTAssertTrue(releases.allSatisfy { !$0.changes.isEmpty })
    }
}
