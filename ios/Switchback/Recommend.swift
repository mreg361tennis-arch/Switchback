import Foundation
import SwiftUI
import SwitchbackCore

/// "Top recommended": how many published "best hikes in <town>" lists name each trail.
/// Looked up on the phone, per town, only when she sorts Explore by it; kept 30 days and shown offline.
/// Only list titles, addresses and which trails each names are kept, never a list's text or photos.
/// AllTrails' own lists are left out (their data). A site that refuses or is slow is skipped.
struct RecommendedTown: Codable {
    struct Source: Codable, Hashable { var title: String; var url: String }
    var town: String
    var fetched: Date
    var sources: [Source]
    var hits: [String: [Int]]          // trail id -> indexes into sources
}

@MainActor
final class RecommendStore: ObservableObject {
    static let shared = RecommendStore()
    /// Read while lists are drawn, so not published; `version` tells views a lookup finished.
    private var towns: [String: RecommendedTown] = [:]
    @Published private(set) var version = 0
    @Published private(set) var loading: String?
    @Published private(set) var note: String?

    static let minLists = 3
    private var dir: URL {
        let d = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("recommended", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }
    private func file(_ town: String) -> URL { dir.appendingPathComponent(town.lowercased().replacingOccurrences(of: "/", with: "-") + ".json") }

    func cached(_ town: String) -> RecommendedTown? {
        if let t = towns[town] { return t }
        guard let d = try? Data(contentsOf: file(town)), let t = try? JSONDecoder().decode(RecommendedTown.self, from: d) else { return nil }
        towns[town] = t
        return t
    }

    /// Lists naming this trail, from any town already looked up.
    func lists(for t: Trail) -> (count: Int, of: Int, sources: [RecommendedTown.Source])? {
        guard let town = t.city, let r = cached(town), r.sources.count >= Self.minLists, let idx = r.hits[t.id], !idx.isEmpty else { return nil }
        return (idx.count, r.sources.count, idx.compactMap { r.sources.indices.contains($0) ? r.sources[$0] : nil })
    }

    /// Looks the town's lists up when there is no saved copy from the last 30 days.
    func ensure(town: String, state: String, trails: [Trail]) async {
        if let c = cached(town), Date().timeIntervalSince(c.fetched) < 30 * 86_400 { note = summary(c); return }
        guard loading == nil, !Config.isOfflineTest else { return }
        loading = town
        defer { loading = nil }
        let started = Date()
        guard let links = await search("best hikes in \(town) \(state)") else { note = "Couldn't search for lists just now."; return }
        // up to 6 pages at once, 8 seconds each; the first 5 that answer with enough text count
        var pages: [(Int, String, String)] = []
        await withTaskGroup(of: (Int, String, String)?.self) { g in
            for (i, l) in links.prefix(6).enumerated() {
                g.addTask {
                    guard let d = try? await Net.data(l.1, timeout: 8), let html = String(data: d, encoding: .utf8) ?? String(data: d, encoding: .isoLatin1) else { return nil }
                    let text = RecommendStore.plainText(html)
                    return text.count > 1500 ? (i, l.0, text) : nil
                }
            }
            for await p in g { if let p { pages.append(p) } }
        }
        pages.sort { $0.0 < $1.0 }
        pages = Array(pages.prefix(5))
        var hits: [String: [Int]] = [:]
        for (si, page) in pages.enumerated() {
            let text = page.2
            for t in trails where RecommendStore.named(t, in: text) { hits[t.id, default: []].append(si) }
        }
        let sources: [RecommendedTown.Source] = pages.map { RecommendedTown.Source(title: $0.1, url: links[$0.0].1.absoluteString) }
        let r = RecommendedTown(town: town, fetched: Date(), sources: sources, hits: hits)
        towns[town] = r
        version += 1
        try? JSONEncoder().encode(r).write(to: file(town), options: .atomic)
        note = summary(r) + String(format: " (%.0f s)", Date().timeIntervalSince(started))
    }

    private func summary(_ r: RecommendedTown) -> String {
        r.sources.count >= Self.minLists
            ? "Ranked by \(r.sources.count) best-hikes lists for \(r.town), then by scenery."
            : "Only \(r.sources.count) best-hikes list\(r.sources.count == 1 ? "" : "s") found for \(r.town), so this is by scenery."
    }

    /// Result titles and addresses from a plain web search, AllTrails left out.
    private func search(_ q: String) async -> [(String, URL)]? {
        var c = URLComponents(string: "https://html.duckduckgo.com/html/")!
        c.queryItems = [URLQueryItem(name: "q", value: q)]
        guard let d = try? await Net.data(c.url!, timeout: 10), let html = String(data: d, encoding: .utf8) else { return nil }
        var out: [(String, URL)] = []
        let pattern = #"<a[^>]*class="result__a"[^>]*href="([^"]+)"[^>]*>(.*?)</a>"#
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.dotMatchesLineSeparators]) else { return nil }
        for m in re.matches(in: html, range: NSRange(html.startIndex..., in: html)) {
            guard let hr = Range(m.range(at: 1), in: html), let tr = Range(m.range(at: 2), in: html) else { continue }
            var href = String(html[hr]).replacingOccurrences(of: "&amp;", with: "&")
            if href.hasPrefix("//") { href = "https:" + href }
            if let comps = URLComponents(string: href), let u = comps.queryItems?.first(where: { $0.name == "uddg" })?.value { href = u }
            guard let url = URL(string: href), url.scheme == "https", let host = url.host?.lowercased(),
                  !host.hasSuffix("alltrails.com"), !host.hasSuffix("duckduckgo.com"), !host.contains("youtube") else { continue }
            let title = NameMatch.stripHTML(String(html[tr]))
            if !out.contains(where: { $0.1.host == url.host }) { out.append((title, url)) }   // one list per site
        }
        return out
    }

    nonisolated static func plainText(_ html: String) -> String {
        var s = html
        for tag in ["script", "style", "noscript"] {
            s = s.replacingOccurrences(of: "<\(tag)[^>]*>[\\s\\S]*?</\(tag)>", with: " ", options: .regularExpression)
        }
        s = s.replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
        s = s.replacingOccurrences(of: "&amp;", with: "&").replacingOccurrences(of: "&#8217;", with: "'").replacingOccurrences(of: "&rsquo;", with: "'")
        return s.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression).lowercased()
    }

    /// Strict: the trail's name (with or without "Trail") as whole words. A loop counts when its two or three
    /// trails are named together within a few lines ("Soldier Pass and Brins Mesa loop").
    nonisolated static func named(_ t: Trail, in text: String) -> Bool {
        func has(_ phrase: String) -> Bool {
            let p = phrase.lowercased().replacingOccurrences(of: "’", with: "'")
            guard p.count >= 6 else { return false }
            return text.range(of: "\\b" + NSRegularExpression.escapedPattern(for: p) + "\\b", options: .regularExpression) != nil
        }
        func short(_ n: String) -> String { n.replacingOccurrences(of: " Trail", with: "").replacingOccurrences(of: " Loop", with: "") }
        if t.isCombo, let parts = t.combo?.parts, (2...3).contains(parts.count) {
            let names = parts.map { short($0).lowercased() }
            guard let first = names.first, let r = text.range(of: first) else { return false }
            let lo = text.index(r.lowerBound, offsetBy: -300, limitedBy: text.startIndex) ?? text.startIndex
            let hi = text.index(r.upperBound, offsetBy: 300, limitedBy: text.endIndex) ?? text.endIndex
            let window = String(text[lo..<hi])
            return names.allSatisfy { window.contains($0) } && window.contains("loop")
        }
        let s = short(t.name)
        return has(t.name) || (s.split(separator: " ").count >= 2 && has(s))
    }
}

/// "On 4 of 5 best-hikes lists", with the lists, on a trail page (from what was already looked up).
struct RecommendedRow: View {
    @ObservedObject private var store = RecommendStore.shared
    var trail: Trail
    @State private var open = false
    var body: some View {
        if let r = store.lists(for: trail) {
            DisclosureGroup(isExpanded: $open) {
                ForEach(r.sources, id: \.self) { s in
                    if let u = URL(string: s.url) { Link(s.title.isEmpty ? (u.host ?? s.url) : s.title, destination: u).font(.subheadline) }
                }
            } label: {
                Label("On \(r.count) of \(r.of) best-hikes lists for \(trail.city ?? "this area")", systemImage: "hand.thumbsup.fill")
                    .font(.subheadline.weight(.medium))
            }
            .accessibilityIdentifier("recommendedRow")
        }
    }
}
