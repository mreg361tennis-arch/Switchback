import XCTest
@testable import SwitchbackCore

/// A stand-in for the boundary service with made-up squares. No Protected Planet data is in this repository.
private final class FakeService: PPService, @unchecked Sendable {
    var ids: [Int]
    var version = "December 2026", cited = "December 2026"
    var dropped: Set<Int> = []        // sites missing from the batches
    var small: Set<Int> = []          // sites with no outline when simplified
    var countAfter: Int?              // the count changes between the first and the last check
    var failures: [Int] = []          // error codes given before answering
    var broken = false, elsewhere = false, duringDownload: (() -> Void)?
    private(set) var asked: [[String: String]] = []
    private var counts = 0
    init(_ n: Int) { ids = Array(1...max(n, 1)); if n == 0 { ids = [] } }

    func itemInfo() async throws -> Data {
        Data(#"{"snippet":"About. Version: \#(version).","accessInformation":"UNEP-WCMC and IUCN (2026) [On-line], [\#(cited)], Cambridge"}"#.utf8)
    }
    func query(_ q: [String: String]) async throws -> Data {
        asked.append(q)
        if !failures.isEmpty { let c = failures.removeFirst(); return Data(#"{"error":{"code":\#(c),"message":"busy"}}"#.utf8) }
        if q["returnCountOnly"] != nil { counts += 1; return Data(#"{"count":\#(counts > 1 ? countAfter ?? ids.count : ids.count)}"#.utf8) }
        if q["returnIdsOnly"] != nil { return Data(#"{"objectIdFieldName":"objectid","objectIds":\#(ids)}"#.utf8) }
        duringDownload?()
        let part = q["objectIds"]!.split(separator: ",").map { Int($0)! }.filter { !dropped.contains($0) }
        let f = part.map { i -> String in
            let x = (elsewhere ? 40 : 10) + Double(i % 10) * 0.05, y = 50.0, z = broken ? 50.02 : 50.0
            let g = small.contains(i) && q["maxAllowableOffset"] != nil ? "null"
                : #"{"type":"Polygon","coordinates":[[[\#(x),\#(y)],[\#(x + 0.02),\#(y)],[\#(x + 0.02),\#(y + 0.02)],[\#(x),\#(z)]]]}"#
            return #"{"type":"Feature","id":\#(i),"geometry":\#(g),"properties":{"objectid":\#(i),"name_eng":"Made-up \#(i)","name":null}}"#
        }
        return Data(#"{"type":"FeatureCollection","features":[\#(f.joined(separator: ","))]}"#.utf8)
    }
}

final class ProtectedAreasTests: XCTestCase {
    let box = PPBox(10, 49.5, 11, 50.5)
    var dir: URL!
    override func setUp() { dir = FileManager.default.temporaryDirectory.appendingPathComponent("pp-" + UUID().uuidString) }
    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    private func fails(_ want: PPError, _ f: () async throws -> Void, line: UInt = #line) async {
        do { try await f(); XCTFail("no error", line: line) } catch { XCTAssertEqual(error as? PPError, want, line: line) }
    }
    private func get(_ s: FakeService, now: Date = Date(timeIntervalSince1970: 1_800_000_000)) async throws -> (PPRegion, Data) {
        try await PPDownload.region(id: "a", name: "Test", box: box, service: s, now: now, wait: 0)
    }

    func testReleaseComesFromTheItemInformation() {
        func r(_ s: String) -> PPRelease? { PPRelease.find(itemInfo: Data(s.utf8)) }
        XCTAssertEqual(r(#"{"snippet":"x. Version: December 2026.","accessInformation":"[On-line], [December 2026], Cambridge"}"#), PPRelease(year: 2026, month: 12))
        XCTAssertEqual(r(#"{"accessInformation":"[On-line], [January 2027], Cambridge"}"#)?.label, "January 2027")
        XCTAssertNil(r(#"{"snippet":"Version: October 2026.","accessInformation":"[December 2026]"}"#), "two different months: unknown, not a guess")
        XCTAssertNil(r(#"{"snippet":"A new version is published each month."}"#))
        XCTAssertNil(r("<html>"))
        XCTAssertLessThan(PPRelease(year: 2026, month: 12), PPRelease(year: 2027, month: 1))
    }

    func testRegionOverOneBatchArrivesWhole() async throws {
        let s = FakeService(450)
        let (m, d) = try await get(s)
        XCTAssertEqual(m.sites, 450)
        XCTAssertEqual(try PPSites(answer: d).ids.count, 450)
        XCTAssertEqual(s.asked.filter { $0["objectIds"] != nil }.count, 3)
    }

    func testReleaseAndDownloadDateAreSeparate() async throws {
        let day = Date(timeIntervalSince1970: 1_800_000_000)   // January 2027
        let (m, d) = try await get(FakeService(3), now: day)
        XCTAssertEqual(m.release, PPRelease(year: 2026, month: 12))
        XCTAssertEqual(m.downloaded, day)
        let store = try PPStore(folder: dir)
        try store.save(m, geoJSON: d)
        let back = try XCTUnwrap(store.regions().first)
        XCTAssertEqual(back.release, m.release); XCTAssertEqual(back.downloaded, day)
        XCTAssertEqual(back.status(latest: PPRelease(year: 2026, month: 12)), .current)
        XCTAssertEqual(back.status(latest: PPRelease(year: 2027, month: 1)), .outdated(PPRelease(year: 2027, month: 1)))
        XCTAssertEqual(back.status(latest: nil), .unknown)
    }

    func testCutOffOrDamagedAnswersAreNeverComplete() async {
        let cut = FakeService(250); cut.dropped = [240]
        await fails(.incomplete(got: 249, of: 250)) { _ = try await self.get(cut) }
        let broken = FakeService(3); broken.broken = true
        await fails(.badShape) { _ = try await self.get(broken) }
        let away = FakeService(3); away.elsewhere = true
        await fails(.wrongPlace) { _ = try await self.get(away) }
        let moved = FakeService(3); moved.countAfter = 4
        await fails(.changedMidway) { _ = try await self.get(moved) }
        let newMonth = FakeService(3); newMonth.duringDownload = { newMonth.version = "January 2027"; newMonth.cited = "January 2027" }
        await fails(.changedMidway) { _ = try await self.get(newMonth) }
        await fails(.empty) { _ = try await self.get(FakeService(0)) }
        let many = FakeService(PPQuery.maxSites + 1)
        await fails(.tooMany(PPQuery.maxSites + 1)) { _ = try await self.get(many) }
        XCTAssertEqual(many.asked.count, 1, "stops after the count")
    }

    func testTinySitesAreAskedForAgainInFull() async throws {
        let s = FakeService(5); s.small = [2, 4]
        let (m, _) = try await get(s)
        XCTAssertEqual(m.sites, 5)
        XCTAssertEqual(s.asked.first { $0["objectIds"] == "2,4" }?["maxAllowableOffset"], nil)
    }

    func testBusyServiceIsTriedAgainThenGivesUp() async throws {
        let s = FakeService(3); s.failures = [503, 503]
        let (m, _) = try await get(s)
        XCTAssertEqual(m.sites, 3)
        let down = FakeService(3); down.failures = [503, 503, 503, 503]
        await fails(.service(503)) { _ = try await self.get(down) }
        let refused = FakeService(3); refused.failures = [403]
        await fails(.service(403)) { _ = try await self.get(refused) }
        XCTAssertEqual(refused.asked.count, 1, "a refusal isn't repeated")
    }

    func testFailedUpdateKeepsTheOldRegion() async throws {
        let store = try PPStore(folder: dir)
        let (m, d) = try await get(FakeService(10))
        let old = try store.save(m, geoJSON: d)
        func bad(_ want: PPError, _ change: (FakeService) -> Void, line: UInt = #line) async {
            let s = FakeService(10); s.version = "January 2027"; s.cited = "January 2027"; change(s)
            await fails(want, { _ = try await PPDownload.update(old, store: store, service: s, wait: 0) }, line: line)
            XCTAssertEqual(store.regions(), [old], line: line)
            XCTAssertEqual(try? store.geoJSON("a"), d, line: line)
            XCTAssertEqual((try? FileManager.default.contentsOfDirectory(atPath: dir.path))?.count, 1, "leftover file", line: line)
        }
        await bad(.incomplete(got: 9, of: 10)) { $0.dropped = [3] }
        await bad(.badShape) { $0.broken = true }
        await bad(.empty) { $0.ids = [] }
        await bad(.shrunk(from: 10, to: 4)) { $0.ids = [1, 2, 3, 4] }
        await bad(.olderRelease) { $0.version = "November 2026"; $0.cited = "November 2026" }
        await bad(.unknownRelease) { $0.cited = "March 2026" }
        await bad(.service(500)) { $0.failures = [500, 500, 500] }
    }

    func testGoodUpdateReplacesInOneStep() async throws {
        let store = try PPStore(folder: dir)
        let (m, d) = try await get(FakeService(10))
        let old = try store.save(m, geoJSON: d)
        let s = FakeService(12); s.version = "January 2027"; s.cited = "January 2027"
        let day = Date(timeIntervalSince1970: 1_801_000_000)
        let new = try await PPDownload.update(old, store: store, service: s, now: day, wait: 0)
        XCTAssertEqual(new.release, PPRelease(year: 2027, month: 1)); XCTAssertEqual(new.downloaded, day)
        XCTAssertEqual(store.regions().map(\.sites), [12])
        XCTAssertEqual(try PPSites(answer: store.geoJSON("a")).ids.count, 12)
    }

    func testDiskFailureKeepsTheOldRegion() async throws {
        let (m, d) = try await get(FakeService(4))
        let good = try PPStore(folder: dir)
        let old = try good.save(m, geoJSON: d)
        let lossy = try PPStore(folder: dir, pack: { $0.dropLast(5) })   // what's written doesn't read back the same
        XCTAssertThrowsError(try lossy.save(m, geoJSON: d))
        XCTAssertEqual(good.regions(), [old]); XCTAssertEqual(try good.geoJSON("a"), d)
        try good.rename("a", to: "Sedona")
        XCTAssertEqual(good.regions().first?.name, "Sedona"); XCTAssertEqual(good.regions().first?.downloaded, old.downloaded)
        good.delete("a")
        XCTAssertTrue(good.regions().isEmpty)
        try Data("x".utf8).write(to: dir.appendingPathComponent("b.ppregion.part"))
        _ = try PPStore(folder: dir)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path), [], "a cut-off download is cleaned up")
    }

    func testViewsAndPages() throws {
        let v = PPBox(-112, 34, -111, 35)
        XCTAssertNil(PPView(visible: v, zoom: 7.9))
        XCTAssertEqual(PPView(visible: v, zoom: 8)?.level, 0)
        XCTAssertEqual(PPView(visible: v, zoom: 13.9)?.level, 2)
        XCTAssertEqual(PPView(visible: v, zoom: 17)?.level, 3)
        XCTAssertTrue(PPView(visible: v, zoom: 10)!.box.contains(v))
        XCTAssertEqual(PPQuery.page(v, tolerance: 0.0007, offset: 2000)["resultOffset"], "2000")
        XCTAssertEqual(PPQuery.page(v, tolerance: 0.0007, offset: 0)["maxAllowableOffset"], "0.00070")
        XCTAssertNil(PPBox([1, 2, 0, 3])); XCTAssertNil(PPBox([170, 0, 190, 1]))
        let a = try PPSites(answer: Data(#"{"type":"FeatureCollection","exceededTransferLimit":true,"features":[]}"#.utf8))
        XCTAssertTrue(a.more, "a short or empty page with the flag set isn't the last")
        XCTAssertThrowsError(try PPSites(answer: Data(#"{"error":{"code":400}}"#.utf8))) { XCTAssertEqual($0 as? PPError, .service(400)) }
    }
}
