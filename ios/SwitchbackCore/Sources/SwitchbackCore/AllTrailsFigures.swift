import Foundation

/// AllTrails' own figures for a trail, read from the text of its page with fixed rules (never by a model), so
/// nothing can be made up: each figure is either read as printed or left out.
public struct AllTrailsFigures: Codable, Hashable, Sendable {
    public var difficulty: String?      // "Easy", "Moderate", "Hard"
    public var miles: Double?
    public var gainFeet: Double?
    public var time: String?            // as printed, e.g. "1h 30m" or "2–2.5 hr"
    public var routeType: String?       // "Loop", "Out & back", "Point to point"
    public var read: Date

    public var isEmpty: Bool { difficulty == nil && miles == nil && gainFeet == nil && time == nil && routeType == nil }

    /// "Moderate · 4.0 mi · 961 ft gain · 1h 30m · Out & back"
    public var line: String {
        var p: [String] = []
        if let d = difficulty { p.append(d) }
        if let m = miles { p.append(String(format: "%.1f mi", m)) }
        if let g = gainFeet {
            let f = NumberFormatter(); f.numberStyle = .decimal; f.locale = Locale(identifier: "en_US")
            p.append((f.string(from: NSNumber(value: Int(g.rounded()))) ?? "\(Int(g))") + " ft gain")
        }
        if let t = time { p.append(t) }
        if let r = routeType { p.append(r) }
        return p.joined(separator: " · ")
    }

    public static func read(_ text: String, at date: Date = Date()) -> AllTrailsFigures? {
        let t = text.replacingOccurrences(of: "\u{00a0}", with: " ")
        func first(_ pattern: String) -> [String]? {
            guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
                  let m = re.firstMatch(in: t, range: NSRange(t.startIndex..., in: t)) else { return nil }
            return (1..<m.numberOfRanges).map { i in
                Range(m.range(at: i), in: t).map { String(t[$0]) } ?? ""
            }
        }
        func num(_ s: String) -> Double? { Double(s.replacingOccurrences(of: ",", with: "")) }
        var f = AllTrailsFigures(read: date)
        if let g = first(#"Length\s*:?\s*([0-9][0-9,]*(?:\.[0-9]+)?)\s*(mi|km)\b"#), let v = num(g[0]) {
            f.miles = g[1].lowercased() == "km" ? v / 1.609344 : v
        }
        if let g = first(#"Elevation gain\s*:?\s*([0-9][0-9,]*(?:\.[0-9]+)?)\s*(ft|m)\b"#), let v = num(g[0]) {
            f.gainFeet = g[1].lowercased() == "m" ? v * 3.28084 : v
        }
        if let g = first(#"Route type\s*:?\s*(Loop|Out\s*&\s*back|Point\s*to\s*point)"#) {
            let r = g[0].lowercased()
            f.routeType = r.hasPrefix("loop") ? "Loop" : r.hasPrefix("out") ? "Out & back" : "Point to point"
        }
        if let g = first(#"Difficulty\s*:?\s*(Easy|Moderate|Hard)\b"#) ?? first(#"\b(Easy|Moderate|Hard)\s*[•·]\s*[0-9]\.[0-9]"#) {
            f.difficulty = g[0].prefix(1).uppercased() + g[0].dropFirst().lowercased()
        }
        // "Est. 1h 30m", "Estimated time 1 h 30 min", "Estimated time 2–2.5 hr"
        if let g = first(#"Est(?:imated time|\.)\s*:?\s*([0-9]+(?:\.[0-9]+)?)\s*[–-]\s*([0-9]+(?:\.[0-9]+)?)\s*(?:hr|hrs|hours|h)\b"#) {
            f.time = "\(g[0])–\(g[1]) hr"
        } else if let g = first(#"Est(?:imated time|\.)\s*:?\s*(?:([0-9]+)\s*h(?:r|rs|ours?)?)?\s*(?:([0-9]+)\s*m(?:in|ins)?)?\b"#),
                  !(g[0].isEmpty && g[1].isEmpty) {
            f.time = [g[0].isEmpty ? nil : "\(g[0])h", g[1].isEmpty ? nil : "\(g[1])m"].compactMap { $0 }.joined(separator: " ")
        }
        return f.isEmpty ? nil : f
    }
}
