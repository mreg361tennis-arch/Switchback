import XCTest

/// Explore's sheet and area downloads, and a trail used with no network at all.
final class ExploreTests: XCTestCase {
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

    private func drag(_ element: XCUIElement, toY y: CGFloat) {
        let from = element.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.5))
        from.press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: y)))
    }

    func testSheetAndAreaDownloads() throws {
        let count = app.staticTexts["trailCount"]
        XCTAssertTrue(count.waitForExistence(timeout: 30))
        sleep(8)
        shot("50-explore-peek")
        drag(count, toY: 0.45)
        sleep(2)
        shot("51-explore-half")
        drag(count, toY: 0.05)
        sleep(2)
        shot("52-explore-full")
        let mapButton = app.buttons["showMapButton"]
        XCTAssertTrue(mapButton.waitForExistence(timeout: 5), "Map button missing in full list")
        mapButton.tap()
        sleep(2)

        // the whole region on screen is too big for one download: it splits into parts
        let dl = app.buttons["downloadAreaButton"]
        XCTAssertTrue(dl.waitForExistence(timeout: 5))
        dl.tap()
        sleep(3)
        shot("53-area-parts")
        let part1 = app.descendants(matching: .any)["areaPart-1"]
        let dialog = app.buttons["Download"]
        print("TEST parts sheet:", part1.exists, "single dialog:", dialog.exists)
        XCTAssertTrue(part1.exists || dialog.exists)
        if part1.exists { app.swipeDown(velocity: .fast) } else { app.buttons["Cancel"].tap() }
        sleep(2)

        // draw a box
        let select = app.buttons["selectAreaButton"]
        XCTAssertTrue(select.waitForExistence(timeout: 5))
        select.tap()
        sleep(2)
        let est = app.staticTexts["boxEstimate"]
        XCTAssertTrue(est.waitForExistence(timeout: 5))
        print("TEST box estimate:", est.label)
        shot("54-box")
        let corner = app.descendants(matching: .any)["Box corner 4"]
        if corner.exists {
            corner.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
                .press(forDuration: 0.1, thenDragTo: corner.coordinate(withNormalizedOffset: CGVector(dx: -1.5, dy: -2.5)))
            sleep(1)
            print("TEST box estimate after resize:", est.label)
        }
        shot("55-box-resized")
        app.buttons["downloadBoxButton"].tap()
        sleep(3)
        shot("56-box-download")
        print("TEST after box download: parts sheet", app.descendants(matching: .any)["areaPart-1"].exists,
              "dialog", app.buttons["Download"].exists)
    }

    /// Downloads Soldier Pass, then relaunches with every network request blocked and navigates it.
    func testOfflineTrail() throws {
        let search = app.textFields["searchField"]
        XCTAssertTrue(search.waitForExistence(timeout: 30))
        search.tap()
        search.typeText("Soldier Pass")
        let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Soldier Pass Trail'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 30))
        row.tap()
        let done = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Downloaded'")).firstMatch
        if !done.waitForExistence(timeout: 4) {
            let dl = app.buttons["downloadTrailButton"]
            XCTAssertTrue(dl.waitForExistence(timeout: 10))
            dl.tap()
            let opt = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Map, terrain'")).firstMatch
            if opt.waitForExistence(timeout: 5) { opt.tap() }
        }
        XCTAssertTrue(done.waitForExistence(timeout: 240), "trail download did not finish")
        print("TEST offline pack:", done.label)
        sleep(8)   // the small style pack that lets the map open offline

        app.terminate()
        app.launchArguments = ["-UITest", "-OfflineTest"]
        app.launch()
        let search2 = app.textFields["searchField"]
        XCTAssertTrue(search2.waitForExistence(timeout: 30))
        search2.tap()
        search2.typeText("Soldier Pass")
        XCTAssertTrue(row.waitForExistence(timeout: 30))
        row.tap()
        sleep(8)
        shot("40-offline-trail-page")
        app.buttons["navigateButton"].tap()
        sleep(6)
        shot("40b-offline-navigate-ready")
        XCTAssertTrue(app.buttons["startNavigation"].waitForExistence(timeout: 30))
        app.buttons["startNavigation"].tap()
        sleep(2)
        app.tap()
        sleep(12)
        shot("41-offline-navigate")
        XCTAssertTrue(app.descendants(matching: .any)["navStats"].exists, "navigation did not start offline")
        let finish = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Finish'")).firstMatch
        let pause = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Pause'")).firstMatch
        if pause.waitForExistence(timeout: 5) { pause.tap() }
        if finish.waitForExistence(timeout: 5) {
            finish.tap()
            if app.buttons["Discard"].waitForExistence(timeout: 5) { app.buttons["Discard"].tap() }
        }
        app.tabBars.buttons["Saved"].tap()
        app.buttons["savedTab-Downloads"].tap()
        sleep(1)
        shot("42-saved-downloads")
        let opts = app.buttons["downloadOptions-Soldier Pass Trail"]
        if opts.waitForExistence(timeout: 5) {
            opts.tap()
            sleep(1)
            shot("43-download-options")
            let rm = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Remove terrain'")).firstMatch
            if rm.waitForExistence(timeout: 3) { rm.tap(); sleep(2); shot("44-terrain-removed") }
        }
    }
}
