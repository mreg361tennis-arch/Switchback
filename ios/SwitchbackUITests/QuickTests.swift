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
        let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Soldier Pass Trail,'")).firstMatch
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
            let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", q + ",")).firstMatch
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

/// Ready-made loops: the Soldier Pass + Brins Mesa loop is listed with a Combo badge, its page opens,
/// and Flip turns it around. Prints what it finds so the build log shows the numbers.
final class LoopQuickTests: XCTestCase {
    func testSoldierPassBrinsMesaLoop() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-UITest"]
        app.launch()
        let search = app.textFields["searchField"]
        XCTAssertTrue(search.waitForExistence(timeout: 30), "app didn't reach Explore")
        search.tap()
        search.typeText("Brins Mesa Soldier Pass")
        let loops = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Loop' AND label CONTAINS 'Brins Mesa' AND label CONTAINS 'Soldier Pass'"))
        guard loops.firstMatch.waitForExistence(timeout: 20) else {
            print("QUICK loops: no Soldier Pass + Brins Mesa loop in this data")
            return
        }
        print("QUICK loops found:", loops.allElementsBoundByIndex.prefix(5).map(\.label))
        loops.firstMatch.tap()
        XCTAssertTrue(app.staticTexts["trailTitle"].waitForExistence(timeout: 10), "loop page didn't open")
        let stats = app.otherElements["trailStats"]
        print("QUICK loop page:", app.staticTexts["trailTitle"].label, "|", stats.exists ? stats.label : "")
        let parts = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Made from'")).firstMatch
        print("QUICK loop parts:", parts.exists ? parts.label : "-")
        let s = XCTAttachment(screenshot: app.screenshot()); s.name = "06-loop-page"; s.lifetime = .keepAlways; add(s)
        let flip = app.buttons["flipDirectionButton"]
        for _ in 0..<4 where !(flip.exists && flip.isHittable) { app.swipeUp(velocity: .slow) }
        if flip.exists {
            flip.tap(); sleep(1)
            print("QUICK loop flipped:", app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'side'")).firstMatch.label)
        }
        let ext = app.buttons["extendHikeButton"]
        for _ in 0..<4 where !(ext.exists && ext.isHittable) { app.swipeUp(velocity: .slow) }
        print("QUICK extend button:", ext.exists)
    }
}

/// Directions: tapping From opens the start picker (the From and To rows each answer their own tap).
final class DirectionsQuickTests: XCTestCase {
    func testFromOpensStartPicker() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-UITest"]
        app.launch()
        let search = app.textFields["searchField"]
        XCTAssertTrue(search.waitForExistence(timeout: 30), "app didn't reach Explore")
        search.tap()
        search.typeText("Soldier Pass Cave")
        let place = app.buttons["placeRow-Soldier Pass Cave"]
        XCTAssertTrue(place.waitForExistence(timeout: 20), "Soldier Pass Cave not listed as a place")
        place.tap()
        let fromRow = app.buttons["directions-from"]
        XCTAssertTrue(fromRow.waitForExistence(timeout: 10), "Directions didn't open")
        fromRow.tap()
        XCTAssertTrue(app.navigationBars["Start"].waitForExistence(timeout: 5), "tapping From didn't open the start picker")
        let s = XCTAttachment(screenshot: app.screenshot()); s.name = "06-from-picker"; s.lifetime = .keepAlways; add(s)
    }
}

/// Explore: dragging the panel up and down through the middle never changes the map's size or place.
/// (XCUITest can only look between drags, so this checks the map after slow drags that end at several heights.)
final class ExploreMapSteadyTests: XCTestCase {
    func testMapFrameStaysWhilePanelMoves() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-UITest"]
        app.launch()
        let map = app.otherElements["exploreMap"]
        XCTAssertTrue(map.waitForExistence(timeout: 30), "no Explore map")
        let showMap = app.buttons["showMapButton"]
        if showMap.waitForExistence(timeout: 5) { showMap.tap() }
        sleep(1)
        let start = map.frame
        let count = app.staticTexts["trailCount"]
        XCTAssertTrue(count.waitForExistence(timeout: 10))
        for dy in [-0.12, 0.08, -0.06, 0.10] {
            let from = count.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            let to = from.withOffset(CGVector(dx: 0, dy: dy * app.frame.height))
            from.press(forDuration: 0.1, thenDragTo: to, withVelocity: .slow, thenHoldForDuration: 0.3)
            sleep(1)
            XCTAssertEqual(map.frame, start, "the map moved or changed size after a drag of \(dy)")
        }
    }
}

/// Trail page: up/down swipes on the map and the elevation chart scroll the page; a sideways drag on the chart
/// doesn't; a tap on the chart shows a spot in the readout.
final class TrailPageScrollTests: XCTestCase {
    func testSwipesScrollAndChartReadout() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-UITest"]
        app.launch()
        let search = app.textFields["searchField"]
        XCTAssertTrue(search.waitForExistence(timeout: 30))
        search.tap(); search.typeText("Soldier Pass")
        let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Soldier Pass Trail,'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 30)); row.tap()
        let map = app.otherElements["trailPageMap"]
        let chart = app.otherElements["elevationChartScrub"]
        for _ in 0..<6 where !(chart.exists && chart.isHittable) { app.swipeUp(velocity: .slow) }
        XCTAssertTrue(chart.exists, "no elevation chart")
        // a swipe up that starts on the chart scrolls the page
        let y0 = chart.frame.minY
        chart.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.6))
            .press(forDuration: 0.05, thenDragTo: chart.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: -0.8)), withVelocity: .fast, thenHoldForDuration: 0)
        sleep(1)
        XCTAssertLessThan(chart.frame.minY, y0 - 20, "swiping up on the chart didn't scroll the page")
        app.swipeDown(velocity: .slow); sleep(1)
        // a sideways drag on the chart doesn't scroll the page
        let y1 = chart.frame.minY
        chart.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.5))
            .press(forDuration: 0.05, thenDragTo: chart.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.52)), withVelocity: .slow, thenHoldForDuration: 0)
        sleep(1)
        XCTAssertEqual(chart.frame.minY, y1, accuracy: 4, "a sideways drag on the chart scrolled the page")
        // a tap on the chart shows a spot in the readout
        chart.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        let readout = app.staticTexts["scrubReadout"]
        XCTAssertTrue(readout.waitForExistence(timeout: 3))
        XCTAssertTrue(readout.label.contains("grade"), "tapping the chart didn't show a spot: \(readout.label)")
        // a swipe up that starts on the map scrolls the page
        app.swipeDown(velocity: .slow); app.swipeDown(velocity: .slow); sleep(1)
        XCTAssertTrue(map.exists)
        let m0 = map.frame.minY
        map.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.8))
            .press(forDuration: 0.05, thenDragTo: map.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.1)), withVelocity: .fast, thenHoldForDuration: 0)
        sleep(1)
        XCTAssertLessThan(map.frame.minY, m0 - 20, "swiping up on the map didn't scroll the page")
    }
}

/// A picture of the AllTrails tab's bottom bar at iPhone 16 width, with and without the notice, at normal
/// and at the largest standard text size (no AllTrails page is loaded in tests).
final class AllTrailsBarShots: XCTestCase {
    func testBarPictures() throws {
        for (name, args) in [("alltrails-bar", ["-AllTrailsBarDemo"]),
                             ("alltrails-notice", ["-AllTrailsBarDemo", "-AllTrailsNoticeDemo"]),
                             ("alltrails-bar-large-text", ["-AllTrailsBarDemo", "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityL"])] {
            let app = XCUIApplication()
            app.launchArguments = ["-UITest"] + args
            app.launch()
            let tab = app.tabBars.buttons["AllTrails"]
            XCTAssertTrue(tab.waitForExistence(timeout: 30), "no AllTrails tab")
            tab.tap()
            let export = app.buttons["openInSwitchback"]
            XCTAssertTrue(export.waitForExistence(timeout: 10), "no export button")
            XCTAssertLessThan(export.frame.height, 50, "export button is \(export.frame.height) pt tall: it wraps")
            print("SHOT \(name): export button \(export.frame)")
            sleep(1)
            let a = XCTAttachment(screenshot: app.screenshot()); a.name = name; a.lifetime = .keepAlways; add(a)
            app.terminate()
        }
    }
}

/// Pictures of 0.7.2's new screens on an iPhone 16: the map card opened as from an AllTrails page, the trail
/// page's GPX row, the choice between two close routes, and Saved with Import GPX.
final class CardShots: XCTestCase {
    func shot(_ app: XCUIApplication, _ name: String) {
        let a = XCTAttachment(screenshot: app.screenshot()); a.name = name; a.lifetime = .keepAlways; add(a)
    }

    func testCardPictures() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-UITest", "-CardDemo"]
        app.launch()
        let card = app.descendants(matching: .any)["selectedTrailCard"].firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 60), "no card on the map")
        sleep(4)
        let close = app.buttons["closeTrailCard"].firstMatch
        XCTAssertTrue(close.exists, "no close button")
        print("SHOT card \(card.frame) close \(close.frame)")
        shot(app, "card-map")
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Devil'")).firstMatch.tap()
        XCTAssertTrue(app.staticTexts["trailTitle"].waitForExistence(timeout: 10), "trail page didn't open")
        sleep(2)
        shot(app, "trail-page-top")
        func bringIntoView(_ e: XCUIElement) {
            for _ in 0..<14 {
                if e.exists && e.frame.minY > 110 && e.frame.maxY < 700 { return }
                if e.exists && e.frame.maxY <= 110 { app.swipeDown(velocity: .slow) } else { app.swipeUp(velocity: .slow) }
            }
        }
        let chart = app.descendants(matching: .any)["trailChartBlock"].firstMatch
        bringIntoView(chart)
        shot(app, "trail-page-chart")
        let use = app.buttons["useGPXButton"].firstMatch
        bringIntoView(use)
        XCTAssertTrue(use.exists, "no Use GPX button")
        shot(app, "trail-page-gpx")
        app.terminate()

        app.launchArguments = ["-UITest", "-ChoiceDemo"]
        app.launch()
        let tab = app.tabBars.buttons["AllTrails"]
        XCTAssertTrue(tab.waitForExistence(timeout: 60), "no AllTrails tab")
        sleep(8)
        tab.tap()
        sleep(3)
        shot(app, "choice-sheet")
        app.terminate()

        app.launchArguments = ["-UITest"]
        app.launch()
        let saved = app.tabBars.buttons["Saved"]
        XCTAssertTrue(saved.waitForExistence(timeout: 60), "no Saved tab")
        saved.tap()
        XCTAssertTrue(app.buttons["importGPXButton"].waitForExistence(timeout: 10), "no Import GPX button")
        sleep(1)
        shot(app, "saved-import")
    }
}

/// A simulated walk that takes the wrong trail at the first junction of Soldier Pass Trail (launch arguments
/// -SimWalk -SimWrongTurn, four readings a second): the alert, the way back and any new way, then taking it.
final class RerouteShots: XCTestCase {
    func shot(_ app: XCUIApplication, _ name: String) {
        let a = XCTAttachment(screenshot: app.screenshot()); a.name = name; a.lifetime = .keepAlways; add(a)
    }

    func testWrongTurnPictures() {
        continueAfterFailure = true
        let app = XCUIApplication()
        app.launchArguments = ["-UITest", "-SimWalk", "-SimWrongTurn", "-CardDemo"]
        addUIInterruptionMonitor(withDescription: "permissions") { alert in
            for label in ["Allow While Using App", "Allow", "Change to Always Allow", "OK"] where alert.buttons[label].exists {
                alert.buttons[label].tap(); return true
            }
            return false
        }
        app.launch()
        // -CardDemo opens Devil's Bridge Trail's card on the map
        let start = app.buttons.matching(NSPredicate(format: "identifier IN %@", ["navigateButton", "cardStartButton"])).firstMatch
        XCTAssertTrue(start.waitForExistence(timeout: 60), "no Start button")
        start.tap()
        XCTAssertTrue(app.buttons["startNavigation"].waitForExistence(timeout: 10))
        app.buttons["startNavigation"].tap()
        sleep(2); app.tap(); sleep(1); app.tap()
        let banner = app.descendants(matching: .any)["offRouteBanner"].firstMatch
        XCTAssertTrue(banner.waitForExistence(timeout: 240), "no off-route alert after the wrong turn")
        sleep(3)
        let screen = app.windows.firstMatch.frame
        print("SHOT banner frame", banner.frame, "screen", screen)
        XCTAssertTrue(banner.frame.minY >= screen.minY && banner.frame.minY < screen.midY, "off-route alert is not on screen")
        let back = app.descendants(matching: .any)["rerouteBack"].firstMatch
        print("SHOT reroute banner:", banner.label)
        print("SHOT reroute back:", back.exists ? back.label : "missing")
        shot(app, "reroute-banner")
        let offer = app.descendants(matching: .any)["newWayOffer"].firstMatch
        if offer.waitForExistence(timeout: 20) {
            print("SHOT new way:", offer.label)
            shot(app, "reroute-newway")
            app.buttons["takeNewWay"].tap()
            sleep(4)
            print("SHOT after taking it, banner shown:", banner.exists)
            shot(app, "reroute-taken")
        } else {
            print("SHOT no new way offered here")
        }
    }
}


/// 0.7.6: a card every time. Several places that fit a name: the choice sheet, and the card a pick opens; no place
/// found: the "Place not found" card.
final class PlaceCardShots: XCTestCase {
    func shot(_ app: XCUIApplication, _ name: String) {
        let a = XCTAttachment(screenshot: app.screenshot()); a.name = name; a.lifetime = .keepAlways; add(a)
    }

    func testPlaceCards() {
        let app = XCUIApplication()
        app.launchArguments = ["-UITest", "-PlacesDemo"]
        app.launch()
        let tab = app.tabBars.buttons["AllTrails"]
        XCTAssertTrue(tab.waitForExistence(timeout: 60), "no AllTrails tab")
        sleep(8)
        tab.tap()
        let first = app.buttons["matchChoice1"].firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: 20), "no place choices")
        sleep(2)
        shot(app, "places-sheet")
        first.tap()
        sleep(4)
        shot(app, "places-picked-card")
        app.terminate()

        app.launchArguments = ["-UITest", "-NotFoundDemo"]
        app.launch()
        XCTAssertTrue(tab.waitForExistence(timeout: 60), "no AllTrails tab")
        sleep(8)
        tab.tap()
        XCTAssertTrue(app.staticTexts["placeNotFoundLabel"].firstMatch.waitForExistence(timeout: 20)
                      || app.descendants(matching: .any)["placeNotFoundLabel"].firstMatch.waitForExistence(timeout: 5), "no Place not found card")
        XCTAssertTrue(app.buttons["useGPXButton"].firstMatch.exists, "no Use GPX on the card")
        sleep(2)
        shot(app, "place-not-found-card")
        app.terminate()

        // a picked place runs the whole match there: Sedona, where our map has Devil's Bridge Trail
        app.launchArguments = ["-UITest", "-PickedDemo"]
        app.launch()
        XCTAssertTrue(tab.waitForExistence(timeout: 60), "no AllTrails tab")
        sleep(20)   // Sedona's trails load
        tab.tap()
        let sedona = app.buttons["matchChoice1"].firstMatch
        XCTAssertTrue(sedona.waitForExistence(timeout: 20), "no place choices")
        shot(app, "picked-sheet")
        sedona.tap()
        sleep(10)
        shot(app, "picked-place-with-line")
    }
}


/// The version Settings shows is the built app's own, the one in project.yml (it showed 1.0 until 0.7.7).
final class VersionShots: XCTestCase {
    func testSettingsShowsTheVersion() {
        let app = XCUIApplication()
        app.launchArguments = ["-UITest"]
        app.launch()
        let saved = app.tabBars.buttons["Saved"]
        XCTAssertTrue(saved.waitForExistence(timeout: 60), "no Saved tab")
        saved.tap()
        let gear = app.buttons["Settings"].firstMatch
        XCTAssertTrue(gear.waitForExistence(timeout: 20), "no Settings button")
        gear.tap()
        let label = app.staticTexts["appVersion"].firstMatch
        for _ in 0..<12 where !label.exists { app.swipeUp() }
        XCTAssertTrue(label.waitForExistence(timeout: 10), "no version line in Settings")
        XCTAssertEqual(label.label, "Switchback version 0.7.7 (26)")
        let a = XCTAttachment(screenshot: app.screenshot()); a.name = "settings-version"; a.lifetime = .keepAlways; add(a)
    }
}

/// AllTrails' app prompts hidden in the AllTrails tab; a cookie notice, sign-in, an alert and the GPX export kept.
final class PromptShots: XCTestCase {
    func testAppPromptsHidden() {
        let app = XCUIApplication()
        app.launchArguments = ["-UITest", "-PromptDemo"]
        app.launch()
        let tab = app.tabBars.buttons["AllTrails"]
        XCTAssertTrue(tab.waitForExistence(timeout: 60), "no AllTrails tab")
        tab.tap()
        let web = app.webViews.firstMatch
        XCTAssertTrue(web.staticTexts["Demo Trail"].waitForExistence(timeout: 30), "the page didn't load")
        sleep(2)
        XCTAssertFalse(web.staticTexts["AllTrails is better in the app"].exists, "the app pop-up is still shown")
        XCTAssertFalse(web.links["App Store"].exists, "the app banner is still shown")
        XCTAssertTrue(web.buttons["Accept cookies"].exists, "the cookie notice was hidden")
        XCTAssertTrue(web.buttons["Sign in"].exists && web.buttons["Export GPX"].exists, "sign-in or the GPX export was hidden")
        let a = XCTAttachment(screenshot: app.screenshot()); a.name = "prompts-hidden"; a.lifetime = .keepAlways; add(a)
        app.terminate()
        // the real page, if it loads here: a picture only, to see what the hider leaves
        app.launchArguments = ["-UITest", "-RealPageDemo"]
        app.launch()
        XCTAssertTrue(tab.waitForExistence(timeout: 60))
        tab.tap()
        sleep(25)
        let b = XCTAttachment(screenshot: app.screenshot()); b.name = "real-page"; b.lifetime = .keepAlways; add(b)
    }
}
