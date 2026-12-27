import XCTest

/// Protected area boundaries. The picture test uses made-up shapes (-PPDemo), so its pictures can be published.
/// The live test takes no pictures and prints only times: Protected Planet's data may not be redistributed.
/// Both need a build with PROTECTED_PLANET and are skipped otherwise.
final class ProtectedPlanetTests: XCTestCase {
    func shot(_ app: XCUIApplication, _ name: String) {
        let a = XCTAttachment(screenshot: app.screenshot()); a.name = name; a.lifetime = .keepAlways; add(a)
    }
    /// Explore opens on its full-screen list, with the map behind it.
    private func openMap(_ app: XCUIApplication) {
        let b = app.buttons["showMapButton"].firstMatch
        XCTAssertTrue(b.waitForExistence(timeout: 60), "no Map button")
        b.tap()
        sleep(2)
    }
    private func openSheet(_ app: XCUIApplication) throws {
        let layers = app.buttons["Map layers"].firstMatch
        XCTAssertTrue(layers.waitForExistence(timeout: 60))
        layers.tap()
        let item = app.buttons["Save protected areas…"].firstMatch
        guard item.waitForExistence(timeout: 5) else { throw XCTSkip("built without PROTECTED_PLANET") }
        item.tap()
        XCTAssertTrue(app.textFields["ppName"].waitForExistence(timeout: 10))
    }
    private func says(_ app: XCUIApplication, _ text: String, _ t: TimeInterval = 40) -> Bool {
        app.staticTexts.matching(NSPredicate(format: "identifier == 'protectedCredit' AND label CONTAINS %@", text)).firstMatch.waitForExistence(timeout: t)
    }
    private func text(_ app: XCUIApplication, _ t: String, _ wait: TimeInterval = 20) -> Bool {
        app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", t)).firstMatch.waitForExistence(timeout: wait)
    }

    func testLayerOff() {
        let app = XCUIApplication()
        app.launchArguments = ["-UITest"]
        app.launch()
        openMap(app)
        XCTAssertTrue(app.buttons["Map layers"].firstMatch.waitForExistence(timeout: 60))
        sleep(25)
        XCTAssertEqual(app.state, .runningForeground, "the app stopped with the layer off")
    }

    func testDemoPictures() throws {
        continueAfterFailure = true
        let app = XCUIApplication()
        app.launchArguments = ["-UITest", "-PPDemo", "-PPFresh", "-layerProtected", "YES"]
        app.launch()
        openMap(app)
        XCTAssertTrue(says(app, "December 2026"), "no credit with the release on the map")
        sleep(3); shot(app, "pp-1-live")
        app.tabBars.buttons["Navigate"].tap(); sleep(5); shot(app, "pp-1b-navigate")
        app.tabBars.buttons["Explore"].tap(); sleep(1)
        try openSheet(app)
        XCTAssertTrue(text(app, "3 protected areas on the map"))
        app.textFields["ppName"].tap(); app.textFields["ppName"].typeText("Sedona\n")
        app.buttons["ppSave"].tap()
        XCTAssertTrue(text(app, "Release: December 2026"), "nothing saved")
        sleep(1); shot(app, "pp-2-saved")
        app.terminate()

        // no signal at all: the saved region still draws
        app.launchArguments = ["-UITest", "-PPDemo", "-OfflineTest", "-layerProtected", "YES"]
        app.launch()
        openMap(app)
        XCTAssertTrue(says(app, "Saved: Sedona"), "saved region not shown offline")
        sleep(3); shot(app, "pp-3-offline")
        app.terminate()

        // a month later: the old copy is marked, then replaced
        app.launchArguments = ["-UITest", "-PPDemo", "-layerProtected", "YES", "-ppDemoMonth", "January 2027"]
        app.launch()
        openMap(app)
        try openSheet(app)
        let update = app.buttons["ppUpdate"]
        XCTAssertTrue(update.waitForExistence(timeout: 10), "newer release not offered")
        shot(app, "pp-4-newer")
        update.tap()
        XCTAssertTrue(text(app, "Release: January 2027"), "not updated")
        sleep(1); shot(app, "pp-5-updated")
    }

    func testLiveTimes() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-UITest", "-layerProtected", "YES"]
        app.launch()
        openMap(app)
        func stat() -> String { app.staticTexts["protectedCredit"].firstMatch.label.components(separatedBy: "\n").last ?? "" }
        XCTAssertTrue(says(app, "UNEP-WCMC", 60))
        sleep(10)
        print("SHOT live view:", stat())
        try openSheet(app)
        XCTAssertTrue(text(app, "protected areas on the map right now"))
        app.textFields["ppName"].tap(); app.textFields["ppName"].typeText("Test\n")
        let t = Date()
        app.buttons["ppSave"].tap()
        XCTAssertTrue(text(app, "Release: ", 90), "live save failed")
        print("SHOT live save: \(String(format: "%.1f", Date().timeIntervalSince(t))) s")
        for part in ["areas, ", "Release: "] { print("SHOT", app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", part)).allElementsBoundByIndex.map(\.label).filter { !$0.contains("UNEP") }) }
        app.terminate()
        app.launchArguments = ["-UITest", "-OfflineTest", "-layerProtected", "YES"]
        app.launch()
        openMap(app)
        XCTAssertTrue(says(app, "Saved: Test"), "saved region not shown offline")
        sleep(4)
        print("SHOT saved view:", stat())
    }
}
