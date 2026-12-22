import XCTest

/// A scripted walk (launch argument -SimWalk) fed into the app one reading a second: it joins Soldier Pass
/// 40 m off the trail and partway along, walks at 0.8, 1.6 and 0.5 m/s, stands still for 40 s, walks
/// 40 s with no speed from the phone, then 1.3 m/s. Readings have ±3 m position and ±0.15 m/s speed noise.
final class SpeedTests: XCTestCase {
    var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = true
        app = XCUIApplication()
    }

    private func launch(_ extra: [String] = []) {
        app.launchArguments = ["-UITest", "-SimWalk"] + extra
        addUIInterruptionMonitor(withDescription: "permissions") { alert in
            for label in ["Allow While Using App", "Allow", "Change to Always Allow", "OK"] where alert.buttons[label].exists {
                alert.buttons[label].tap(); return true
            }
            return false
        }
        app.launch()
    }

    func shot(_ name: String) {
        let a = XCTAttachment(screenshot: app.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }

    private var readout: XCUIElement { app.descendants(matching: .any)["liveSpeed"] }
    private func stat(_ id: String) -> String {
        let e = app.descendants(matching: .any)[id]
        return e.exists ? e.label : "missing"
    }
    /// mph from "Speed 3.5 mph, pace 17:08 per mile"; nil for a dash.
    private func mph() -> Double? {
        let parts = readout.label.split(separator: " ")
        return parts.count > 1 ? Double(parts[1]) : nil
    }

    private func waitUntil(_ seconds: Double, since t0: Date) {
        let left = seconds - Date().timeIntervalSince(t0)
        if left > 0 { usleep(useconds_t(left * 1_000_000)) }
    }

    func testScriptedWalkSpeedPaceAndRemaining() throws {
        launch()
        let search = app.textFields["searchField"]
        XCTAssertTrue(search.waitForExistence(timeout: 30))
        search.tap()
        search.typeText("Soldier Pass")
        let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Soldier Pass Trail'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 30))
        row.tap()
        XCTAssertTrue(app.buttons["navigateButton"].waitForExistence(timeout: 10))
        app.buttons["navigateButton"].tap()
        XCTAssertTrue(app.buttons["startNavigation"].waitForExistence(timeout: 10))
        app.buttons["startNavigation"].tap()
        let t0 = Date()
        sleep(2); app.tap()
        XCTAssertTrue(readout.waitForExistence(timeout: 10), "no speed readout on the map")
        print("SPEED readings mode at start:", readout.value as? String ?? "?")
        XCTAssertEqual(readout.value as? String, "readings every second")

        waitUntil(30, since: t0)   // still walking up to the trail
        print("SPEED t=30 approach (truth 2.2 mph):", readout.label, "| remaining:", stat("remainingToggle"))
        waitUntil(85, since: t0)
        print("SPEED t=85 at 0.8 m/s (truth 1.8 mph):", readout.label, "| remaining:", stat("remainingToggle"))
        let slow = mph()
        waitUntil(135, since: t0)
        print("SPEED t=135 at 1.6 m/s (truth 3.6 mph):", readout.label, "| pace stat:", stat("stat-Pace"))
        let fast = mph()
        shot("70-speed-readout")
        if let s = slow, let f = fast { XCTAssertGreaterThan(f, s + 1.0, "speed didn't follow the speed-up") }
        if let f = fast { XCTAssertEqual(f, 3.6, accuracy: 0.6) } else { XCTFail("no speed while walking fast") }
        waitUntil(232, since: t0)
        print("SPEED t=232 standing still:", readout.label)
        XCTAssertNil(mph(), "no dash while standing still")
        shot("71-speed-stopped")
        waitUntil(275, since: t0)
        print("SPEED t=275 no phone speed, 1.2 m/s (truth 2.7 mph):", readout.label)

        // leave the map for 12 s (3 m filter), then come back (one reading a second again)
        XCUIDevice.shared.press(.home)
        sleep(12)
        app.activate()
        XCTAssertTrue(readout.waitForExistence(timeout: 10))
        sleep(2)
        print("SPEED after coming back:", readout.value as? String ?? "?", "|", readout.label, "| distance:", stat("stat-Distance"))
        XCTAssertEqual(readout.value as? String, "readings every second")

        let remaining = app.buttons["remainingToggle"]
        XCTAssertTrue(remaining.exists)
        print("SPEED remaining in miles:", remaining.label)
        remaining.tap()
        sleep(1)
        print("SPEED remaining as time:", remaining.label)
        XCTAssertTrue(remaining.label.contains("Time left"))
        shot("72-time-left")
        remaining.tap()

        app.buttons.matching(NSPredicate(format: "label CONTAINS 'Pause'")).firstMatch.tap()
        let finish = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Finish'")).firstMatch
        XCTAssertTrue(finish.waitForExistence(timeout: 5))
        finish.tap()
        XCTAssertTrue(app.buttons["Finish and save"].waitForExistence(timeout: 5))
        app.buttons["Finish and save"].tap()
        app.tabBars.buttons["Activity"].tap()
        let hike = app.descendants(matching: .any)["hikeRow"].firstMatch
        XCTAssertTrue(hike.waitForExistence(timeout: 5))
        print("SPEED saved hike:", hike.label)
    }

    /// No trail picked, no network: walked line, speed, pace, time, distance and the walked elevation chart;
    /// no trail, Remaining, turns or off-trail alerts.
    func testFreeHikeOffline() throws {
        launch(["-OfflineTest"])
        XCTAssertTrue(app.textFields["searchField"].waitForExistence(timeout: 30))
        app.tabBars.buttons["Navigate"].tap()
        XCTAssertTrue(app.buttons["startNavigation"].waitForExistence(timeout: 10))
        app.buttons["startNavigation"].tap()
        sleep(2); app.tap()
        XCTAssertTrue(readout.waitForExistence(timeout: 10))
        sleep(150)
        print("FREE readout:", readout.label, "| distance:", stat("stat-Distance"), "| gain:", stat("stat-Elev. gain"))
        XCTAssertFalse(app.descendants(matching: .any)["turnPanel"].exists, "turn panel on a free hike")
        XCTAssertFalse(app.buttons["remainingToggle"].exists, "Remaining on a free hike")
        XCTAssertFalse(app.descendants(matching: .any)["stat-Climb left"].exists)
        XCTAssertTrue(app.descendants(matching: .any)["navElevationChart"].exists, "no walked elevation chart")
        shot("73-free-hike")
        app.buttons.matching(NSPredicate(format: "label CONTAINS 'Pause'")).firstMatch.tap()
        let finish = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Finish'")).firstMatch
        XCTAssertTrue(finish.waitForExistence(timeout: 5))
        finish.tap()
        XCTAssertTrue(app.buttons["Finish and save"].waitForExistence(timeout: 5))
        app.buttons["Finish and save"].tap()
        app.tabBars.buttons["Activity"].tap()
        let hike = app.descendants(matching: .any)["hikeRow"].firstMatch
        XCTAssertTrue(hike.waitForExistence(timeout: 5), "free hike not saved")
        print("FREE saved hike:", hike.label)
    }
}
