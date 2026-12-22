import XCTest

final class SmokeTests: XCTestCase {
    var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = true
        app = XCUIApplication()
        app.launchArguments = ["-UITest"]
        addUIInterruptionMonitor(withDescription: "permissions") { alert in
            for label in ["Allow While Using App", "Allow", "OK"] where alert.buttons[label].exists {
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

    func testExploreSearchTrailAndNavigate() throws {
        XCTAssertTrue(app.otherElements["exploreMap"].waitForExistence(timeout: 20) || app.tabBars.firstMatch.exists)
        sleep(12) // map tiles and trail data load from the network
        shot("01-explore")

        let search = app.textFields["searchField"]
        XCTAssertTrue(search.waitForExistence(timeout: 10))
        search.tap()
        search.typeText("Soldier Pass")
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Soldier Pass'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 30), "Soldier Pass not found in search")
        shot("02-search")
        row.tap()
        XCTAssertTrue(app.staticTexts["trailTitle"].waitForExistence(timeout: 10))
        sleep(6)
        shot("03-trail-page")
        app.swipeUp()
        sleep(1)
        shot("04-trail-page-lower")

        let dl = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Download'")).firstMatch
        if dl.waitForExistence(timeout: 5) {
            dl.tap()
            let opt = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Map, terrain'")).firstMatch
            if opt.waitForExistence(timeout: 5) { opt.tap() }
        }

        let nav = app.buttons["navigateButton"]
        if nav.waitForExistence(timeout: 5) {
            nav.tap()
            let start = app.buttons["startNavigation"]
            XCTAssertTrue(start.waitForExistence(timeout: 10))
            start.tap()
            app.tap() // lets the permission monitor answer any prompt
            sleep(15)
            shot("05-navigating")
            XCTAssertTrue(app.otherElements["navStats"].exists || app.staticTexts["Distance"].exists)
        }

        app.tabBars.buttons["Saved"].tap()
        sleep(2)
        shot("06-saved")
        if app.buttons["savedTab-Downloads"].exists { app.buttons["savedTab-Downloads"].tap(); sleep(1); shot("06b-saved-downloads") }
    }

    func testIslandTrailExists() throws {
        let search = app.textFields["searchField"]
        XCTAssertTrue(search.waitForExistence(timeout: 20))
        search.tap()
        search.typeText("Island")
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Island Trail'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 30), "Island Trail not found")
        row.tap()
        XCTAssertTrue(app.staticTexts["trailTitle"].waitForExistence(timeout: 10))
        sleep(4)
        shot("07-island-trail")
        // measure a real park download: Walnut Canyon
        let park = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Walnut Canyon'")).firstMatch
        if park.waitForExistence(timeout: 5) {
            park.tap()
            let dl = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Download'")).firstMatch
            if dl.waitForExistence(timeout: 10) {
                dl.tap()
                let opt = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Map, terrain'")).firstMatch
                if opt.waitForExistence(timeout: 5) { opt.tap() }
                sleep(60)
                shot("08-walnut-canyon-download")
                app.tabBars.buttons["Saved"].tap()
                sleep(2)
                if app.buttons["savedTab-Downloads"].exists { app.buttons["savedTab-Downloads"].tap() }
                if app.buttons["downloadKind-Parks"].exists { app.buttons["downloadKind-Parks"].tap() }
                sleep(1)
                shot("09-saved-with-downloads")
            }
        }
    }
}
