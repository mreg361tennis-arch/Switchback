import Foundation

/// Her private trail data: the state and USGS layers she approved, built into squares that replace the public ones.
/// Read from the private repo with her own read-only GitHub key. The key lives only in this phone's Keychain, goes
/// only to api.github.com, and is never logged, shown in full or written anywhere else.
///
/// Layout on the repo's `data` branch: `squares/index.json` ({"squares": {"az-n33w112": "<sha1>", ...}}) and
/// `squares/<id>.json.deflate`, the same format as the public squares.
enum PrivateData {
    static let repo = "mreg361tennis-arch/switchback-state-data"
    static let branch = "data"

    enum Fetch { case got(Data), notThere, keyMissing, keyRejected, noAccess, offline }

    static var hasKey: Bool { KeyStore.load(service: KeyStore.privateDataService) != nil }

    static func request(_ url: URL, key: String, raw: Bool) -> URLRequest {
        var r = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 120)
        r.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        r.setValue(raw ? "application/vnd.github.raw" : "application/vnd.github+json", forHTTPHeaderField: "Accept")
        r.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        r.setValue(Config.userAgent, forHTTPHeaderField: "User-Agent")
        return r
    }

    /// One file from the data branch.
    static func fetch(_ path: String) async -> Fetch {
        guard let key = KeyStore.load(service: KeyStore.privateDataService) else { return .keyMissing }
        guard let u = URL(string: "https://api.github.com/repos/\(repo)/contents/\(path)?ref=\(branch)") else { return .notThere }
        guard let (d, r) = try? await URLSession.shared.data(for: request(u, key: key, raw: true)),
              let h = r as? HTTPURLResponse else { return .offline }
        switch h.statusCode {
        case 200: return .got(d)
        case 401: return .keyRejected
        case 403: return .noAccess
        // GitHub answers 404 both for a missing file and for a repo the key can't see: ask about the repo itself
        case 404: return await repoVisible(key: key)
        default: return .offline
        }
    }

    /// Whether the key can see the repo at all: a missing file then means nothing is published yet.
    static func repoVisible(key: String) async -> Fetch {
        guard let u = URL(string: "https://api.github.com/repos/\(repo)"),
              let (_, r) = try? await URLSession.shared.data(for: request(u, key: key, raw: false)),
              let h = r as? HTTPURLResponse else { return .offline }
        switch h.statusCode {
        case 200: return .notThere
        case 401: return .keyRejected
        case 403, 404: return .noAccess
        default: return .offline
        }
    }

    /// The squares published privately, by id, with their checksum.
    static func index() async -> (squares: [String: String]?, status: String?) {
        switch await fetch("squares/index.json") {
        case .got(let d):
            guard let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
                  let s = o["squares"] as? [String: String] else {
                return (nil, "Your private trail data couldn't be read. The public trail data is used meanwhile.")
            }
            return (s, "Private trail data: \(s.count) map squares with your approved state and USGS trails.")
        case .notThere: return ([:], "Your key works. No private trail data is published yet, so the public trail data is used.")
        case .keyMissing: return ([:], nil)
        case .keyRejected:
            return ([:], "GitHub refused your private trail data key: it may have expired or been deleted. Make a new read-only key and paste it in Settings. The public trail data is used meanwhile.")
        case .noAccess:
            return ([:], "Your key works but can't read the private trail data. On GitHub, give it read access to the contents of switchback-state-data. The public trail data is used meanwhile.")
        case .offline: return (nil, nil)
        }
    }
}
