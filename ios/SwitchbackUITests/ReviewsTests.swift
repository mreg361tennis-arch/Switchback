import XCTest

/// Screenshots of the two review layouts on trails with many, few and no Google reviews.
final class ReviewsTests: XCTestCase {
    var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = true
        app = XCUIApplication()
        app.launchArguments = ["-UITest"]
        app.launch()
    }

    func shot(_ name: String) {
        let a = XCTAttachment(screenshot: app.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }

    private func open(_ query: String) -> Bool {
        let search = app.textFields["searchField"]
        guard search.waitForExistence(timeout: 30) else { return false }
        search.tap()
        search.typeText(query)
        let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", query)).firstMatch
        guard row.waitForExistence(timeout: 20) else { print("TEST reviews: \(query) not in trail data"); return false }
        row.tap()
        return app.staticTexts["trailTitle"].waitForExistence(timeout: 10)
    }

    private func scrollTo(_ e: XCUIElement) {
        for _ in 0..<8 where !(e.exists && e.isHittable) { app.swipeUp(velocity: .slow) }
    }

    private func check(_ query: String, tag: String, trailhead: Bool = false) {
        guard open(query) else { return }
        let compare = app.buttons["compareReviews"]
        scrollTo(compare)
        sleep(9)
        shot("60-\(tag)-inline")
        guard compare.exists else { return }
        compare.tap()
        if trailhead {
            let seg = app.buttons["Google (trailhead)"]
            if seg.waitForExistence(timeout: 5) { seg.tap() }
        }
        sleep(12)
        let load = app.staticTexts["pageLoadTime"]
        print("TEST reviews \(tag): \(load.exists ? load.label : "?")")
        shot("61-\(tag)-page")
        let run = app.buttons["runComparison"]
        if run.waitForExistence(timeout: 5) { run.tap() }
        sleep(4)
        app.swipeUp()
        sleep(1)
        let read = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Read from the page' OR label BEGINSWITH 'No rating found'")).firstMatch
        print("TEST reviews \(tag): \(read.exists ? read.label : "no result text")")
        shot("62-\(tag)-card")
    }

    func testReviewLayouts() throws {
        let cases: [(String, String, Bool)] = [("Hangover", "hangover", false), ("Loy Canyon", "loy-canyon-trailhead", true),
                                               ("Cibola Pass", "cibola-pass", false), ("Turkey Creek", "turkey-creek", false)]
        for (q, tag, th) in cases {
            app.terminate(); app.launch()
            check(q, tag: tag, trailhead: th)
        }
    }
}
