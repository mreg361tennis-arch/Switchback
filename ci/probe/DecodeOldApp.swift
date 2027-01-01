import XCTest
import Foundation
@testable import SwitchbackCore

/// Decodes every square in $SQUARES with the app's own RegionBundle.decode (run against 0.7.4's sources).
final class DecodeOldAppTests: XCTestCase {
    func testEverySquareDecodes() throws {
        let dir = ProcessInfo.processInfo.environment["SQUARES"] ?? "/tmp/sq"
        let files = try FileManager.default.contentsOfDirectory(atPath: dir).filter { $0.hasSuffix(".json") }.sorted()
        var ok = 0, trails = 0
        for f in files {
            let d = try Data(contentsOf: URL(fileURLWithPath: dir + "/" + f))
            do {
                let b = try RegionBundle.decode(d)
                ok += 1; trails += b.trails.count
            } catch {
                XCTFail("DECODE FAIL \(f): \(error)")
            }
        }
        print("DECODED \(ok) of \(files.count) squares, \(trails) trails")
        XCTAssertEqual(ok, files.count)
        XCTAssertGreaterThan(files.count, 40)
    }
}
