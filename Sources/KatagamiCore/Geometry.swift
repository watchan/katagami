// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 watchan

import Foundation
import simd

@inline(__always) public func cross2(_ a: Vec2, _ b: Vec2) -> Double { a.x * b.y - a.y * b.x }

public struct Cubic {
    public var a, b, c, d: Vec2
    public init(_ a: Vec2, _ b: Vec2, _ c: Vec2, _ d: Vec2) { self.a = a; self.b = b; self.c = c; self.d = d }
    public init(_ o: Cubic) { self = o }
    public var isLine: Bool { a == b && c == d }
    public func at(_ t: Double) -> Vec2 {
        if isLine { return a + (d - a) * t }
        let s = 1 - t
        let p = a * (s * s * s) + b * (3 * s * s * t)
        return p + c * (3 * s * t * t) + d * (t * t * t)
    }
    public func flatten(_ n: Int = 48) -> [Vec2] { isLine ? [a, d] : (0...n).map { at(Double($0) / Double(n)) } }
    public var length: Double {
        let f = flatten(96); var s = 0.0
        for i in 1..<f.count { s += simd_distance(f[i - 1], f[i]) }
        return s
    }
    public func split(_ t: Double) -> (Cubic, Cubic) {
        if isLine { let m = at(t); return (Cubic(a, a, m, m), Cubic(m, m, d, d)) }
        func l(_ x: Vec2, _ y: Vec2) -> Vec2 { x + (y - x) * t }
        let ab = l(a, b), bc = l(b, c), cd = l(c, d), abc = l(ab, bc), bcd = l(bc, cd), m = l(abc, bcd)
        return (Cubic(a, ab, abc, m), Cubic(m, bcd, cd, d))
    }
    public func parameter(atLengthRatio r: Double) -> Double {
        if isLine { return r }
        let n = 200; var acc = [0.0]; var prev = a
        for i in 1...n { let q = at(Double(i) / Double(n)); acc.append(acc.last! + simd_distance(prev, q)); prev = q }
        let target = r * acc[n]
        var i = 1
        while i < n && acc[i] < target { i += 1 }
        let seg = acc[i] - acc[i - 1]
        return (Double(i - 1) + (seg > 0 ? (target - acc[i - 1]) / seg : 0)) / Double(n)
    }
    /// Points dividing the curve into n equal lengths (n+1 including both ends)
    public func divide(_ n: Int) -> [Vec2] { (0...n).map { at(parameter(atLengthRatio: Double($0) / Double(n))) } }
    public func nearest(_ q: Vec2) -> (t: Double, dist: Double) {
        var best = (0.0, Double.infinity)
        let n = 100
        for i in 0..<n {
            let t0 = Double(i) / Double(n), t1 = Double(i + 1) / Double(n)
            let u = at(t0), v = at(t1), e = v - u, L = simd_length_squared(e)
            let s = L > 0 ? min(1, max(0, simd_dot(q - u, e) / L)) : 0
            let dd = simd_distance(u + e * s, q)
            if dd < best.1 { best = (t0 + (t1 - t0) * s, dd) }
        }
        return best
    }
}

public func signedArea(_ p: [Vec2]) -> Double {
    var s = 0.0
    for i in p.indices { s += cross2(p[i], p[(i + 1) % p.count]) }
    return s / 2
}

public func pointInPolygon(_ q: Vec2, _ p: [Vec2]) -> Bool {
    var inside = false; var j = p.count - 1
    for i in p.indices {
        if (p[i].y > q.y) != (p[j].y > q.y), q.x < (p[j].x - p[i].x) * (q.y - p[i].y) / (p[j].y - p[i].y) + p[i].x { inside.toggle() }
        j = i
    }
    return inside
}

extension Document {
    /// Two adjacent edges of a piece sewn together form a dart. Returns the point indices of the apexes.
    public func dartApexes(of piece: Piece) -> [Int] {
        let n = piece.points.count
        return (0..<n).filter { i in
            let e0 = piece.points[(i + n - 1) % n].id, e1 = piece.points[i].id
            // A wide notch, such as the corner of a box, is cut out instead of folded
            let a = piece.points[(i + n - 1) % n].p - piece.points[i].p, b = piece.points[(i + 1) % n].p - piece.points[i].p
            guard simd_dot(a, b) > 0.5 * simd_length(a) * simd_length(b) else { return false }
            return seams.contains { ($0.a == e0 && $0.b == e1) || ($0.a == e1 && $0.b == e0) }
        }
    }

    /// Cutting line. Each edge is offset by its seam allowance, corners meet where the offsets intersect, and darts are left uncut.
    public func cutLine(of piece: Piece) -> [Vec2] {
        let n = piece.points.count
        let darts = Set(dartApexes(of: piece))
        struct Run { var pts: [Vec2]; var w: Double }
        var runs: [Run] = []
        for i in 0..<n {
            if darts.contains(i) { continue }                       // the edge leaving the apex was handled with the previous one
            if darts.contains((i + 1) % n) {
                runs.append(Run(pts: [piece.points[i].p, piece.points[(i + 2) % n].p], w: piece.points[(i + n - 1) % n].allowance))
            } else {
                runs.append(Run(pts: piece.edge(i).flatten(24), w: piece.points[i].allowance))
            }
        }
        let orient = signedArea(runs.flatMap { $0.pts.dropLast() }) >= 0 ? 1.0 : -1.0
        func normal(_ a: Vec2, _ b: Vec2) -> Vec2 {
            let e = b - a, l = simd_length(e)
            return l > 1e-9 ? Vec2(e.y, -e.x) / l * orient : .zero
        }
        var segs: [(Vec2, Vec2)] = [], wide: [Double] = []
        for r in runs {
            for j in 1..<r.pts.count where simd_distance(r.pts[j - 1], r.pts[j]) > 1e-6 {
                let o = normal(r.pts[j - 1], r.pts[j]) * r.w
                segs.append((r.pts[j - 1] + o, r.pts[j] + o)); wide.append(r.w)
            }
        }
        var out: [Vec2] = []
        for i in segs.indices {
            let s = segs[i], t = segs[(i + 1) % segs.count]
            let d0 = s.1 - s.0, d1 = t.1 - t.0, den = cross2(d0, d1)
            if abs(den) < 0.02 * simd_length(d0) * simd_length(d1) { out.append(s.1); if simd_distance(s.1, t.0) > 1e-3 { out.append(t.0) }; continue }
            let x = s.0 + d0 * (cross2(t.0 - s.0, d1) / den)
            // Keep square corners even with a deep hem, but do not let sharp ones run away
            if simd_distance(x, s.1) < max(4, 1.5 * max(wide[i], wide[(i + 1) % segs.count])) { out.append(x) } else { out.append(s.1); out.append(t.0) }
        }
        return out
    }
}

/// Ear-clips a polygon, then inserts interior points and improves the triangles with edge flips.
/// The outline always survives as triangle edges.
public struct Triangulator {
    public private(set) var pts: [Vec2]
    public private(set) var tri: [(Int, Int, Int)] = []
    private var adj: [(Int, Int, Int)] = []     // triangles across edges (0,1) (1,2) (2,0)

    public init(polygon: [Vec2], spacing h: Double) {
        pts = polygon
        earClip()
        buildAdjacency()
        var stack: [(Int, Int)] = []
        for t in tri.indices { for e in 0..<3 { stack.append((t, e)) } }
        legalize(&stack)
        // Interior points: a slightly jittered triangular lattice
        var lo = polygon[0], hi = polygon[0]
        for p in polygon { lo = simd_min(lo, p); hi = simd_max(hi, p) }
        let dy = h * 0.8660254
        var rng = SystemLike(seed: 7)
        var row = 0, y = lo.y + dy * 0.5, hint = 0
        while y < hi.y {
            var x = lo.x + (row % 2 == 0 ? 0 : h / 2)
            while x < hi.x {
                let q = Vec2(x + rng.next() * h * 0.12, y + rng.next() * h * 0.12)
                if pointInPolygon(q, polygon), boundaryDistance(q) > h * 0.55 { insert(q, &hint) }
                x += h
            }
            y += dy; row += 1
        }
    }

    private struct SystemLike { var s: UInt64; init(seed: UInt64) { s = seed }
        mutating func next() -> Double { s = s &* 6364136223846793005 &+ 1442695040888963407; return Double(s >> 33) / Double(1 << 31) * 2 - 1 } }

    private var nBoundary: Int { boundaryCount }
    private var boundaryCount = 0
    private func boundaryDistance(_ q: Vec2) -> Double {
        var best = Double.infinity
        for i in 0..<boundaryCount {
            let a = pts[i], e = pts[(i + 1) % boundaryCount] - a
            let s = min(1, max(0, simd_dot(q - a, e) / max(simd_length_squared(e), 1e-12)))
            best = min(best, simd_distance(a + e * s, q))
        }
        return best
    }
    private func orient(_ a: Int, _ b: Int, _ c: Int) -> Double { cross2(pts[b] - pts[a], pts[c] - pts[a]) }

    private mutating func earClip() {
        boundaryCount = pts.count
        var idx = Array(pts.indices)
        if signedArea(pts) < 0 { idx.reverse() }
        while idx.count > 3 {
            var best = -1, bestQ = -Double.infinity
            for k in idx.indices {
                let a = idx[(k + idx.count - 1) % idx.count], b = idx[k], c = idx[(k + 1) % idx.count]
                let area = orient(a, b, c)
                if area <= 1e-10 { continue }
                let l = max(simd_distance_squared(pts[a], pts[b]), simd_distance_squared(pts[b], pts[c]), simd_distance_squared(pts[c], pts[a]))
                let q = area / l
                if q <= bestQ { continue }
                var ok = true
                for m in idx where m != a && m != b && m != c {
                    if orient(a, b, m) >= -1e-12 && orient(b, c, m) >= -1e-12 && orient(c, a, m) >= -1e-12 { ok = false; break }
                }
                if ok { best = k; bestQ = q }
            }
            if best < 0 { break }       // self-intersecting outline; give up on the rest
            tri.append((idx[(best + idx.count - 1) % idx.count], idx[best], idx[(best + 1) % idx.count]))
            idx.remove(at: best)
        }
        if idx.count == 3, orient(idx[0], idx[1], idx[2]) > 0 { tri.append((idx[0], idx[1], idx[2])) }
    }
    private mutating func buildAdjacency() {
        var map: [SIMD2<Int>: Int] = [:]
        for (t, v) in tri.enumerated() { map[[v.0, v.1]] = t; map[[v.1, v.2]] = t; map[[v.2, v.0]] = t }
        adj = tri.map { v in (map[[v.1, v.0]] ?? -1, map[[v.2, v.1]] ?? -1, map[[v.0, v.2]] ?? -1) }
    }
    private func V(_ t: Int, _ i: Int) -> Int { let v = tri[t]; return i == 0 ? v.0 : (i == 1 ? v.1 : v.2) }
    private func N(_ t: Int, _ i: Int) -> Int { let v = adj[t]; return i == 0 ? v.0 : (i == 1 ? v.1 : v.2) }
    private mutating func relink(_ t: Int, from o: Int, to n: Int) {
        if t < 0 { return }
        if adj[t].0 == o { adj[t].0 = n } else if adj[t].1 == o { adj[t].1 = n } else if adj[t].2 == o { adj[t].2 = n }
    }
    private func inCircle(_ a: Int, _ b: Int, _ c: Int, _ d: Int) -> Bool {
        let p = pts[a] - pts[d], q = pts[b] - pts[d], r = pts[c] - pts[d]
        let pp = simd_length_squared(p), qq = simd_length_squared(q), rr = simd_length_squared(r)
        let det = p.x * (q.y * rr - qq * r.y) - p.y * (q.x * rr - qq * r.x) + pp * (q.x * r.y - q.y * r.x)
        return det > 1e-9 * (pp + qq + rr) * (pp + qq + rr)
    }
    private mutating func legalize(_ stack: inout [(Int, Int)]) {
        var guardCount = 0
        while let (t, e) = stack.popLast() {
            guardCount += 1; if guardCount > 400_000 { return }
            let o = N(t, e); if o < 0 { continue }
            let a = V(t, e), b = V(t, (e + 1) % 3), c = V(t, (e + 2) % 3)
            var f = 0
            while f < 3 && N(o, f) != t { f += 1 }
            if f == 3 { continue }
            let d = V(o, (f + 2) % 3)
            if !inCircle(a, b, c, d) { continue }
            if orient(a, d, c) <= 1e-12 || orient(d, b, c) <= 1e-12 { continue }
            let nBC = N(t, (e + 1) % 3), nCA = N(t, (e + 2) % 3)
            let nAD = N(o, (f + 1) % 3), nDB = N(o, (f + 2) % 3)
            tri[t] = (a, d, c); adj[t] = (nAD, o, nCA)
            tri[o] = (d, b, c); adj[o] = (nDB, nBC, t)
            relink(nAD, from: o, to: t); relink(nBC, from: t, to: o)
            stack.append((t, 0)); stack.append((t, 2)); stack.append((o, 0)); stack.append((o, 1))
        }
    }
    private mutating func insert(_ q: Vec2, _ hint: inout Int) {
        func side(_ t: Int, _ i: Int) -> Double { let a = pts[V(t, i)], b = pts[V(t, (i + 1) % 3)]; return cross2(b - a, q - a) }
        func contains(_ t: Int) -> Bool { side(t, 0) > 1e-9 && side(t, 1) > 1e-9 && side(t, 2) > 1e-9 }
        guard !tri.isEmpty else { return }
        var t = min(hint, tri.count - 1), steps = 0
        while !contains(t) {
            steps += 1
            var moved = false
            for i in 0..<3 where side(t, i) <= 1e-9 && N(t, i) >= 0 { t = N(t, i); moved = true; break }
            if !moved || steps > 300 {       // blocked by a concavity: search every triangle
                guard let f = tri.indices.first(where: { contains($0) }) else { return }
                t = f
            }
        }
        let p = pts.count; pts.append(q)
        let (a, b, c) = tri[t], (n0, n1, n2) = adj[t]
        let t1 = tri.count, t2 = t1 + 1
        tri[t] = (a, b, p); adj[t] = (n0, t1, t2)
        tri.append((b, c, p)); adj.append((n1, t2, t))
        tri.append((c, a, p)); adj.append((n2, t, t1))
        relink(n1, from: t, to: t1); relink(n2, from: t, to: t2)
        hint = t
        var s = [(t, 0), (t1, 0), (t2, 0)]
        legalize(&s)
    }
}

public struct ClothMesh {
    public var uv: [Vec2] = []              // piece-local coordinates
    public var pieceOf: [Int] = []          // index into document.pieces
    public var tri: [SIMD3<Int32>] = []     // counter-clockwise seen from the right side of the fabric
    public var range: [Range<Int>] = []
    public var weld: [[Int]] = []           // vertices that are sewn into a single point
    public var contour: [[Int]] = []        // outline of each piece
    public var triRange: [Range<Int>] = []
    public var fixed: [Int] = []            // vertices on edges that are held in place

    public init() {}
    public init(_ doc: Document, spacing h: Double) {
        // Edges sewn together get the same number of segments
        var parent: [Int: Int] = [:], len: [Int: Double] = [:]
        func find(_ x: Int) -> Int { var x = x; while let p = parent[x], p != x { x = p }; return x }
        for p in doc.pieces { for i in p.points.indices { parent[p.points[i].id] = p.points[i].id; len[p.points[i].id] = p.edge(i).length } }
        let seams = doc.seams.filter { parent[$0.a] != nil && parent[$0.b] != nil && $0.a != $0.b }
        for s in seams { let a = find(s.a), b = find(s.b); if a != b { parent[a] = b; len[b] = max(len[a]!, len[b]!) } }
        var edgeVerts: [Int: [Int]] = [:]
        for (k, p) in doc.pieces.enumerated() {
            let base = uv.count
            var poly: [Vec2] = [], starts: [(Int, Int, Int)] = []
            for i in p.points.indices {
                let n = max(1, Int((len[find(p.points[i].id)]! / h).rounded()))
                starts.append((p.points[i].id, poly.count, n))
                poly += p.edge(i).divide(n).dropLast()
            }
            for (id, s, n) in starts { edgeVerts[id] = (0...n).map { base + (s + $0) % poly.count } }
            let T = Triangulator(polygon: poly, spacing: h)
            uv += T.pts; pieceOf += Array(repeating: k, count: T.pts.count)
            range.append(base..<uv.count)
            contour.append((0..<poly.count).map { base + $0 })
            let t0 = tri.count
            tri += T.tri.map { SIMD3(Int32(base + $0.0), Int32(base + $0.1), Int32(base + $0.2)) }
            triRange.append(t0..<tri.count)
        }
        fixed = Set((doc.fixedEdges ?? []).flatMap { edgeVerts[$0] ?? [] }).sorted()
        var up = Array(uv.indices)
        func root(_ x: Int) -> Int { var x = x; while up[x] != x { up[x] = up[up[x]]; x = up[x] }; return x }
        for s in seams {
            guard let a = edgeVerts[s.a], let b = edgeVerts[s.b], a.count == b.count else { continue }
            for i in a.indices { up[root(a[i])] = root(b[s.reversed ? b.count - 1 - i : i]) }
        }
        var groups: [Int: [Int]] = [:]
        for i in uv.indices { groups[root(i), default: []].append(i) }
        weld = groups.values.filter { $0.count > 1 }.sorted { $0[0] < $1[0] }
    }
}
