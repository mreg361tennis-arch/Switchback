import Foundation

enum Config {
    /// GitHub Pages site that hosts the map style, contours and trail data.
    static let siteURL = URL(string: "https://mreg361tennis-arch.github.io/Switchback")!
    static var styleURL: URL { siteURL.appendingPathComponent("style.json") }
    static var regionsIndexURL: URL { siteURL.appendingPathComponent("data/regions.json") }
    /// Area squares (Arizona, eastern Missouri, more to come) live in a GitHub release: no size or download limit.
    static let areasBase = URL(string: "https://github.com/mreg361tennis-arch/Switchback/releases/download/data-areas")!
    static var areasIndexURL: URL { areasBase.appendingPathComponent("areas.json") }
    static var areaNamesURL: URL { areasBase.appendingPathComponent("names.json.deflate") }
    /// Trail names across the US and other countries, for search beyond our squares: its own release, apart from
    /// the squares' names file, so a phone on an older version is never touched by it.
    static let searchBase = URL(string: "https://github.com/mreg361tennis-arch/Switchback/releases/download/data-search")!
    static let searchFiles = ["search-us.json.deflate", "search-more.json.deflate"]
    static let userAgent = "SwitchbackHikingApp/0.4 (personal hiking app; https://github.com/mreg361tennis-arch/Switchback)"

    /// OpenFreeMap allows offline downloads of at most 3,000 tiles and 50 MB each (terms, Dec 19, 2026).
    static let maxDownloadTiles = 3000
    static let maxDownloadBytes = 50_000_000
    /// Plan parts a little under the limits, since sizes are estimates.
    static let planTiles = 2_900
    static let planBytes = 46_000_000
    /// UI tests: block every network request so the app runs only on what it has downloaded.
    static var isOfflineTest: Bool { ProcessInfo.processInfo.arguments.contains("-OfflineTest") }

    static var isUITest: Bool { ProcessInfo.processInfo.arguments.contains("-UITest") }
}
