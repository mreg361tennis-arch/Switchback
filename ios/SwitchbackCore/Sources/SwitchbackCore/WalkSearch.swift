import Foundation

/// Walks from a start that collect the words of a hike's name at the page's distance: closed walks back to the start
/// (a loop page) or one-way walks to a trailhead (a point-to-point page). The old search took one cheapest path out,
/// one stretch and one cheapest path back, so it could never be sure to pass every trail a loop's name gives
/// ("Spur Cross, Metate, Boca Grande, and Dragonfly Loop"). Labels over (place, name words collected, distance so far
/// in 24 steps); the 3 cheapest kept per label; a stretch walked at most twice; pruned by the distance left to the end.
/// After Gemsa et al. 2013 (jogging routes) and the 0.7.5 matching research.
public enum WalkSearch {
    public struct Input {
        public var adj: [[(node: Int, edge: Int)]]
        public var length: [Double]          // per edge
        public var edgeMask: [UInt32]        // name words an edge's trail gives
        public var edgeNamed: [Bool]         // an edge on a named trail or a route the name gives
        public var nodeMask: [UInt32]        // name words a place near the node gives
        public var blocked: Set<Int>
        public var ends: Set<Int>            // one-way: where it may end
    }

    /// Edge lists of the best walks, best first.
    public static func run(_ g: Input, start s: Int, length L: Double, tol: Double = 0.1, oneWay: Bool,
                           maxRepeat: Double = 0.3, maxUnnamed: Double = 0.7, keep: Int = 3, maxLabels: Int = 150_000,
                           maxOut: Int = 40, deadline: Date = .distantFuture) -> [[Int]] {
        let n = g.adj.count
        guard s >= 0, s < n, L > 0 else { return [] }
        let lim = L * (1 + tol)
        // distance from every place to where the walk must end
        var h = [Double](repeating: .infinity, count: n)
        var heap = MinHeap()
        if oneWay { for e in g.ends where e != s && e < n { h[e] = 0; heap.push(0, e) } } else { h[s] = 0; heap.push(0, s) }
        while let (c, u) = heap.pop() {
            if c > h[u] { continue }
            for (v, k) in g.adj[u] where !g.blocked.contains(v) {
                let nd = c + g.length[k]
                if nd < h[v] && nd <= lim { h[v] = nd; heap.push(nd, v) }
            }
        }
        struct Lab { var node: Int; var par: Int; var edge: Int; var len: Double; var un: Double; var rep: Double; var mask: UInt32 }
        let bucket = L / 24
        var labs: [Lab] = [Lab(node: s, par: -1, edge: -1, len: 0, un: 0, rep: 0, mask: g.nodeMask[s])]
        var best: [String: [Double]] = [:]
        var q = MinHeap(); q.push(0, 0)
        var found: [(score: Double, lab: Int)] = []
        var count = 0
        while let (_, li) = q.pop() {
            count += 1
            if count % 2048 == 0, Date() > deadline { break }
            let a = labs[li]
            let atEnd = a.len > 0 && (oneWay ? (g.ends.contains(a.node) && a.node != s) : a.node == s)
            if atEnd, abs(a.len - L) <= tol * L {
                found.append((2 * Double(a.mask.nonzeroBitCount) - (a.un + 0.5 * a.rep) / L * 2 - 3 * abs(a.len - L) / L, li))
            }
            if labs.count >= maxLabels { continue }
            for (v, e) in g.adj[a.node] where !g.blocked.contains(v) {
                let nl = a.len + g.length[e]
                if nl + h[v] > lim { continue }
                var used = 0, x = li
                while x > 0 { if labs[x].edge == e { used += 1; if used > 1 { break } }; x = labs[x].par }
                if used > 1 { continue }
                let rep = a.rep + (used > 0 ? g.length[e] : 0)
                if rep > maxRepeat * L { continue }
                let un = a.un + (g.edgeNamed[e] ? 0 : g.length[e])
                if un > maxUnnamed * L { continue }
                let m = a.mask | (g.length[e] >= 40 ? g.edgeMask[e] : 0) | g.nodeMask[v]
                let key = "\(v)|\(m)|\(Int(nl / bucket))"
                let cost = un + rep * 0.7
                var b = best[key] ?? []
                if b.count >= keep, let last = b.last, cost >= last { continue }
                if b.contains(where: { abs($0 - cost) < 1 }) { continue }
                b.insert(cost, at: b.firstIndex(where: { $0 > cost }) ?? b.count)
                if b.count > keep { b.removeLast() }
                best[key] = b
                labs.append(Lab(node: v, par: li, edge: e, len: nl, un: un, rep: rep, mask: m))
                q.push(nl, labs.count - 1)
            }
        }
        found.sort { $0.score > $1.score }
        return found.prefix(maxOut).map { f in
            var es: [Int] = [], x = f.lab
            while x > 0 { es.append(labs[x].edge); x = labs[x].par }
            return es.reversed()
        }
    }
}
