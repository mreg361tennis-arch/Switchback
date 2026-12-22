import XCTest

/// Walks part of Soldier Pass Trail with simulated GPS (the CI workflow feeds the route to the
/// simulator once this test drops a flag file), leaves the trail for ~120 m, and spends part of
/// the walk in the background.
final class WalkTests: XCTestCase {
    var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = true
        app = XCUIApplication()
        app.launchArguments = ["-UITest"]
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

    func stat(_ title: String) -> String {
        let e = app.descendants(matching: .any)["stat-\(title)"]
        return e.exists ? e.label : "?"
    }

    private func turnText() -> String {
        let e = app.descendants(matching: .any)["turnPanel"]
        return e.exists ? e.label : "none"
    }

    /// Three side trips off Soldier Pass: dismiss the first for this detour only, walk the second in the
    /// background, check the third alerts again, then turn alerts off.
    func testSimulatedWalkWithDetourAndBackground() throws {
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
        sleep(2)
        app.tap()  // lets the permission monitor answer prompts
        sleep(2)
        app.tap()
        print("WALK live activity:", app.descendants(matching: .any)["gpsBadge"].value as? String ?? "?")

        FileManager.default.createFile(atPath: "/tmp/switchback-walk-start", contents: Data())
        sleep(20)
        print("WALK turn panel at start:", turnText())
        shot("09-walk-turn-panel")
        let banner = app.descendants(matching: .any)["offRouteBanner"]
        XCTAssertTrue(banner.waitForExistence(timeout: 120), "no off-trail banner on the first detour")
        print("WALK first detour:", stat("Distance"), "|", stat("Remaining"), "|", stat("Elev. gain"), "| turn:", turnText())
        shot("10-walk-off-trail")
        app.buttons["offTrailClose"].tap()
        let detourOnly = app.buttons["This detour only"]
        XCTAssertTrue(detourOnly.waitForExistence(timeout: 5))
        detourOnly.tap()
        sleep(2)
        print("WALK banner after 'this detour only':", banner.exists)
        XCTAssertFalse(banner.exists, "banner still showing after muting this detour")

        sleep(25)
        XCUIDevice.shared.press(.home)
        sleep(4)
        let island = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        island.name = "13-live-activity-home"; island.lifetime = .keepAlways; add(island)
        sleep(110)   // the second detour happens while the app is in the background
        app.activate()
        sleep(3)
        print("WALK after background:", stat("Distance"), "|", stat("Remaining"), "| turn:", turnText())
        shot("11-walk-after-background")

        XCTAssertTrue(banner.waitForExistence(timeout: 200), "third detour did not alert again after returning to the trail")
        shot("11b-walk-third-detour")
        app.buttons["offTrailClose"].tap()
        let off = app.buttons["Turn off alerts"]
        if off.waitForExistence(timeout: 5) { off.tap() }
        sleep(2)
        print("WALK bell shown after turning alerts off:", app.buttons["alertsOffBell"].exists)
        shot("11c-walk-alerts-off")
        app.buttons["alertsOffBell"].tap()   // back on for later hikes

        let pause = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Pause'")).firstMatch
        XCTAssertTrue(pause.waitForExistence(timeout: 5))
        pause.tap()
        let finish = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Finish'")).firstMatch
        XCTAssertTrue(finish.waitForExistence(timeout: 5))
        finish.tap()
        let save = app.buttons["Finish and save"]
        XCTAssertTrue(save.waitForExistence(timeout: 5))
        save.tap()
        app.tabBars.buttons["Activity"].tap()
        let hike = app.descendants(matching: .any)["hikeRow"].firstMatch
        XCTAssertTrue(hike.waitForExistence(timeout: 5), "recorded hike missing")
        print("WALK saved hike:", hike.label)
        XCTAssertTrue(hike.label.contains("off-route"), "no off-route alert recorded")
        shot("12-walk-saved")
    }

    /// The simulator sits at the trailhead; the position dot must show above the stats panel.
    func testNavigationShowsPosition() throws {
        let search = app.textFields["searchField"]
        XCTAssertTrue(search.waitForExistence(timeout: 30))
        sleep(4)
        shot("30-explore-dot")
        search.tap()
        search.typeText("Soldier Pass")
        let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Soldier Pass Trail'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 30))
        row.tap()
        XCTAssertTrue(app.buttons["navigateButton"].waitForExistence(timeout: 10))
        app.buttons["navigateButton"].tap()
        XCTAssertTrue(app.buttons["startNavigation"].waitForExistence(timeout: 10))
        app.buttons["startNavigation"].tap()
        sleep(2)
        app.tap()
        sleep(10)
        shot("31-navigate-dot")
        let pause = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Pause'")).firstMatch
        if pause.waitForExistence(timeout: 5) { pause.tap() }
        let finish = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Finish'")).firstMatch
        if finish.waitForExistence(timeout: 5) {
            finish.tap()
            if app.buttons["Discard"].waitForExistence(timeout: 5) { app.buttons["Discard"].tap() }
        }
    }

    func testDarkScreens() throws {
        let search = app.textFields["searchField"]
        XCTAssertTrue(search.waitForExistence(timeout: 30))
        sleep(6)
        shot("20-explore")
        search.tap()
        search.typeText("Little Horse")
        sleep(3)
        app.swipeDown()  // hide the keyboard by dragging the list
        sleep(1)
        shot("21-search-little-horse")
        let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Island Trail'")).firstMatch
        search.tap()
        search.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 15) + "Island")
        if row.waitForExistence(timeout: 10) {
            row.tap()
            sleep(6)
            shot("22-island-trail-page")
        }
        app.tabBars.buttons["Saved"].tap()
        sleep(1)
        shot("23-saved")
        app.tabBars.buttons["Navigate"].tap()
        sleep(1)
        shot("24-navigate")
    }
}
