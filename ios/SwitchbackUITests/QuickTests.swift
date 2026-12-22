import XCTest

/// The short check every build gets: the app launches, search finds Soldier Pass and its trail page opens.
final class QuickTests: XCTestCase {
    func testLaunchAndTrailPage() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-UITest"]
        app.launch()
        let search = app.textFields["searchField"]
        XCTAssertTrue(search.waitForExistence(timeout: 30), "app didn't reach Explore")
        search.tap()
        search.typeText("Soldier Pass")
        let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Soldier Pass Trail'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 30), "Soldier Pass Trail not in search")
        let rows = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] 'Pass Trail'"))
        print("QUICK search rows for 'Soldier Pass':", rows.allElementsBoundByIndex.prefix(6).map(\.label))
        let s = XCTAttachment(screenshot: app.screenshot()); s.name = "01-search"; s.lifetime = .keepAlways; add(s)
        row.tap()
        XCTAssertTrue(app.staticTexts["trailTitle"].waitForExistence(timeout: 10), "trail page didn't open")
        sleep(3)
        let a = XCTAttachment(screenshot: app.screenshot()); a.name = "02-trail-page"; a.lifetime = .keepAlways; add(a)
    }
}
