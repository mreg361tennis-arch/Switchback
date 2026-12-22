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

        FileManager.default.createFile(atPath: "/tmp/switchback-walk-start", contents: Data())
        sleep(70)
        print("WALK foreground:", stat("Distance"), "|", stat("Left"), "|", stat("Gained"))
        shot("10-walk-foreground")

        XCUIDevice.shared.press(.home)
        sleep(150)   // the detour off the trail happens while the app is in the background
        app.activate()
        sleep(80)
        print("WALK after background:", stat("Distance"), "|", stat("Left"), "|", stat("Gained"), "| offroute banner:",
              app.descendants(matching: .any)["offRouteBanner"].exists)
        shot("11-walk-after-background")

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
