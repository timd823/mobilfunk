import XCTest

/// Uses the app in the simulator like a person. The simulator has no modem: made-up log lines
/// (Demo.swift) go through the same code as the real ones.
final class FunkblickUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = false
        app = XCUIApplication()
    }

    override func record(_ issue: XCTIssue) {
        picture("99-fehler")
        super.record(issue)
    }

    /// `scene` stays in one part of the made-up drive, see Demo.lines.
    private func launch(scene: Int? = nil, more: [String] = []) {
        app.launchArguments = ["-AppleLanguages", "(de)", "-AppleLocale", "de_DE"] + (scene.map { ["-demoScene", String($0)] } ?? []) + more
        app.launch()
        let alert = XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.firstMatch
        if alert.waitForExistence(timeout: 4) {
            let allow = alert.buttons.matching(NSPredicate(format: "label CONTAINS 'Using' OR label CONTAINS 'Verwend' OR label CONTAINS 'Nutzung'"))
            (allow.count > 0 ? allow.firstMatch : alert.buttons.element(boundBy: 1)).tap()
        }
    }

    private func element(_ parts: String...) -> XCUIElement {
        let format = parts.map { _ in "label CONTAINS %@" }.joined(separator: " AND ")
        return app.descendants(matching: .any).matching(NSPredicate(format: format, argumentArray: parts)).firstMatch
    }

    private func expect(_ parts: String..., within seconds: TimeInterval = 15, line: UInt = #line) {
        let format = parts.map { _ in "label CONTAINS %@" }.joined(separator: " AND ")
        let found = app.descendants(matching: .any).matching(NSPredicate(format: format, argumentArray: parts)).firstMatch
        XCTAssertTrue(found.waitForExistence(timeout: seconds), "\(parts) fehlt", line: line)
    }

    private func picture(_ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    private func open(_ tab: String, line: UInt = #line) {
        let button = app.tabBars.buttons[tab]
        button.tap()
        let chosen = expectation(for: NSPredicate(format: "isSelected == true"), evaluatedWith: button)
        XCTAssertEqual(XCTWaiter().wait(for: [chosen], timeout: 10), .completed, "\(tab) öffnet sich nicht", line: line)
    }

    func test1Live() {
        // LTE 1800 plus 5G 3500
        launch(scene: 0)
        expect("Simulator: Alle Werte sind erfunden")
        expect("Band", "B3", "1800 MHz")
        XCTAssertEqual(app.staticTexts["mode"].label, "5G NSA")
        expect("Dazu 5G")
        expect("Band", "n78", "3500 MHz")
        expect("Kanalbreite", "90")
        expect("Telekom")
        expect("Stärke (RSRP)", "dBm")
        picture("01-live")

        // LTE 900
        launch(scene: 1)
        expect("Band", "B8", "900 MHz")
        XCTAssertEqual(app.staticTexts["mode"].label, "LTE")
        XCTAssertFalse(element("Dazu 5G").exists)
        sleep(15)
        picture("02-live-lte")
        // The middle of the screen is the chart. Tapping it picks a value, swiping must scroll.
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.7)).tap()
        sleep(1)
        picture("02-live-wert")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.7))
            .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.15)))
        sleep(1)
        XCTAssertLessThan(app.staticTexts["mode"].frame.maxY, 60, "Seite scrollt nicht")
        expect("Sendemast", "102033 / 2")
        expect("Nachbarzellen")
        expect("806\u{00A0}MHz")
        picture("03-live-unten")

        // 5G on its own
        launch(scene: 2)
        expect("Band", "n1", "2100 MHz")
        XCTAssertEqual(app.staticTexts["mode"].label, "5G SA")
    }

    /// The page follows the modem without being touched.
    func test1LiveChanges() {
        launch()
        let mode = app.staticTexts["mode"]
        XCTAssertTrue(mode.waitForExistence(timeout: 15))
        let other = NSPredicate(format: "label != %@", mode.label)
        wait(for: [expectation(for: other, evaluatedWith: mode)], timeout: 60)
    }

    func test2Statistics() {
        launch()
        open("Statistik")
        expect("Aufgezeichnet", "Std.")
        expect("B3 · LTE 1800 MHz", "%")
        picture("04-statistik")
        app.swipeUp()
        expect("n78 · 5G 3500 MHz", "%")
        expect("Verbindungsart")
        picture("05-statistik-unten")
        app.swipeUp()
        app.swipeUp()
        expect("Mast 102015/3")
        picture("06-statistik-zellen")
        app.swipeDown(velocity: .fast)
        app.swipeDown(velocity: .fast)
        app.swipeDown(velocity: .fast)
        app.buttons["Alles"].tap()
        // Three drives of 40 minutes, the oldest one five days ago.
        expect("Aufgezeichnet", "2\u{00A0}Std.")
        app.buttons["Als Tabelle teilen"].tap()
        sleep(10)
        picture("07-teilen")
    }

    func test3Map() {
        launch()
        open("Karte")
        expect("Sehr schwach")
        let spots = app.buttons.matching(NSPredicate(format: "label MATCHES '[Bn][0-9]+, .*'"))
        XCTAssertTrue(spots.firstMatch.waitForExistence(timeout: 20))
        XCTAssertGreaterThan(spots.count, 20)
        sleep(6)
        picture("08-karte")
        let middle = spots.element(boundBy: spots.count / 2)
        middle.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        expect("Zeit hier")
        picture("09-karte-punkt")
    }

    func test4Connection() {
        launch()
        open("Verbindung")
        expect("Liest das Modem-Protokoll")
        picture("10-verbindung")
        app.buttons["Aufzeichnung beenden"].tap()
        expect("Aufzeichnung ist aus")
        app.swipeUp()
        expect("Profil bei Apple öffnen")
        picture("11-verbindung-unten")
        app.swipeUp()
        app.swipeUp()
        element("Diagnose").tap()
        expect("Zellen und Empfang")
        app.navigationBars.buttons.firstMatch.tap()
        app.buttons["Alle Aufzeichnungen löschen"].tap()
        app.buttons["Löschen"].firstMatch.tap()
        open("Statistik")
        expect("Noch keine Daten")
        picture("12-statistik-leer")
    }

    /// Shows up once after an update, and later on the connection page.
    func test4News() {
        launch(more: ["-seenVersion", "0.1.1"])
        XCTAssertTrue(app.navigationBars["Was ist neu"].waitForExistence(timeout: 10))
        expect("Version 0.1.3")
        expect("Version 0.1.2")
        XCTAssertFalse(element("Version 0.1.1").exists)
        picture("16-was-ist-neu")
        app.buttons["Weiter"].tap()
        expect("Empfang:")
        XCTAssertFalse(app.navigationBars["Was ist neu"].exists)

        launch()
        expect("Empfang:")
        XCTAssertFalse(app.navigationBars["Was ist neu"].exists, "kommt ein zweites Mal")
        open("Verbindung")
        app.swipeUp()
        app.swipeUp()
        element("Was ist neu").tap()
        expect("Version 0.1.3")
        picture("17-alle-aenderungen")
    }

    /// Without Wi-Fi: mobile data goes off after 20 seconds and on again after 40, see DemoMobileData.
    func test4MobileData() {
        launch(scene: 0, more: ["-demoMobileData", "YES"])
        expect("Mobile Daten kurz ausschalten")
        XCTAssertTrue(app.buttons["Später"].isHittable)
        picture("18-mobile-daten-aus")
        expect("Lass die mobilen Daten noch aus", within: 20)
        picture("19-mobile-daten-verbinde")
        expect("Mobile Daten wieder einschalten", within: 15)
        picture("20-mobile-daten-an")
        let message = element("Mobile Daten wieder einschalten")
        wait(for: [expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: message)], timeout: 25)
        expect("Empfang:")
    }

    /// scripts/test-simulator.sh switches the simulator to dark before this one.
    func test5Dark() {
        XCTAssertEqual(XCUIDevice.shared.appearance, .dark)
        launch()
        expect("Band", "B3", "1800 MHz")
        sleep(8)
        picture("13-live-dunkel")
        open("Statistik")
        expect("B3 · LTE 1800 MHz")
        picture("14-statistik-dunkel")
        open("Karte")
        sleep(6)
        picture("15-karte-dunkel")
    }
}
