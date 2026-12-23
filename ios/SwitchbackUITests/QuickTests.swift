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

/// The AllTrails tab opens the trail's own AllTrails page, or says it found none.
final class AllTrailsLookupTests: XCTestCase {
    func testAllTrailsTabOpensTrailPage() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-UITest"]
        for q in ["Soldier Pass Trail", "Hangover", "Devil's Bridge", "Cibola Pass", "Turkey Creek"] {
            app.terminate(); app.launch()
            let search = app.textFields["searchField"]
            guard search.waitForExistence(timeout: 30) else { XCTFail("no search"); return }
            search.tap(); search.typeText(q)
            let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", q)).firstMatch
            guard row.waitForExistence(timeout: 20) else { print("QUICK alltrails \(q): not in data"); continue }
            row.tap()
            _ = app.staticTexts["trailTitle"].waitForExistence(timeout: 10)
            let seg = app.buttons["AllTrails"]
            for _ in 0..<8 where !(seg.exists && seg.isHittable) { app.swipeUp(velocity: .slow) }
            guard seg.exists else { print("QUICK alltrails \(q): no tab"); continue }
            seg.tap()
            let load = app.staticTexts["inlineLoadTime"]
            let notFound = app.staticTexts["allTrailsNotFound"]
            let t0 = Date()
            while Date().timeIntervalSince(t0) < 40 {
                if notFound.exists || ((load.value as? String)?.contains("alltrails") ?? false) { break }
                sleep(1)
            }
            sleep(2)
            print("QUICK alltrails \(q): page=\(load.exists ? (load.value as? String ?? "-") : "-") | \(notFound.exists ? notFound.label : "found")")
            let s = XCTAttachment(screenshot: app.screenshot()); s.name = "05-alltrails-\(q)"; s.lifetime = .keepAlways; add(s)
        }
    }
}
