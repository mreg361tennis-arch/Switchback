import Foundation

enum Config {
    /// GitHub Pages site that hosts the map style, contours and trail data.
    static let siteURL = URL(string: "https://mreg361tennis-arch.github.io/Switchback")!
    static var styleURL: URL { siteURL.appendingPathComponent("style.json") }
    static var regionsIndexURL: URL { siteURL.appendingPathComponent("data/regions.json") }
    static let userAgent = "Switchback-iOS/0.1 (personal hiking app; github.com/mreg361tennis-arch/Switchback)"

    /// OpenFreeMap allows offline downloads of at most 3,000 tiles and 50 MB each (terms, Dec 19, 2026).
    static let maxDownloadTiles = 3000
    static let maxDownloadBytes = 50_000_000

    static var isUITest: Bool { ProcessInfo.processInfo.arguments.contains("-UITest") }
}
