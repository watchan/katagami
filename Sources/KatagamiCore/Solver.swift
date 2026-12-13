// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 watchan

import Foundation
import simd

/// Cloth simulation using XPBD with small substeps and one iteration each. Units: cm, g, s.
public final class ClothSolver {
    public let mesh: ClothMesh
    public let count: Int
    public var body: Body
    public private(set) var time: Float = 0
    /// How far the seams have closed (0...1)
    public private(set) var seamClosure: Float = 0
    public var substeps = 14
    /// Height at which cloth comes to rest on the ground
    public var floor: Float = 0.2
    public var selfCollision = true
    public let spacing: Float

    let x: UnsafeMutablePointer<V3>, prev: UnsafeMutablePointer<V3>, v: UnsafeMutablePointer<V3>
    let w: UnsafeMutablePointer<Float>
    struct Link { var i: Int32, j: Int32, rest: Float, comp: Float }
    var stretch: [Link] = [], bend: [Link] = []
    private var weldStart: [Float] = []
    private var weldFlat: [Int32] = [], weldOff: [Int] = [0]
    private let weldID: [Int32]
    /// Pieces connected by seams form one garment. Garments are sewn from the innermost outwards.
    private struct Garment { var closing: Float = 0, maxGap: Float = 0, settle: Float = 0, closed = false, started = false }
    private var garments: [Garment] = []
    private var garment: [Int32] = []       // vertex → garment
    private var pairs: [SIMD2<Int32>] = []
    /// Where garments overlap: outer vertex, inner vertex, direction away from the body
    private var layers: [(Int32, Int32, V3)] = []
    /// For garments lying flat: upper layer 1, lower layer -1, neither 0
    var upper: [Int8]?
    private let uv: [SIMD2<Float>]
    public var gripVertices: [Int] = []
    public var gripTarget = V3.zero
    private var gripOffsets: [V3] = []
    private let thickness: Float = 0.35
    private var held: [(Int, V3)] = []
    private var level: [Int32] = []         // layer of the piece each vertex belongs to
    private var grip: [Float] = []          // friction of each vertex on the body

    deinit { x.deallocate(); prev.deallocate(); v.deallocate(); w.deallocate() }

    public init(doc: Document, mesh: ClothMesh, body: Body, spacing: Double, initial: [V3]? = nil) {
        self.mesh = mesh; self.body = body; self.spacing = Float(spacing)
        count = mesh.uv.count
        let c = max(count, 1)
        x = .allocate(capacity: c); prev = .allocate(capacity: c); v = .allocate(capacity: c); w = .allocate(capacity: c)
        uv = mesh.uv.map { SIMD2<Float>(Float($0.x), Float($0.y)) }
        var ids = [Int32](repeating: -1, count: count)
        for (g, m) in mesh.weld.enumerated() { for i in m { ids[i] = Int32(g) } }
        weldID = ids

        let start = initial ?? Self.arranged(doc: doc, mesh: mesh, body: body)
        for i in 0..<count { x[i] = start[i]; prev[i] = start[i]; v[i] = .zero }

        var mass = [Float](repeating: 0, count: count)
        struct E: Hashable { var a: Int32, b: Int32 }
        var opp: [E: Int32] = [:]
        for t in mesh.tri {
            let k = mesh.pieceOf[Int(t.x)], fab = doc.fabrics[min(max(doc.pieces[k].fabric, 0), doc.fabrics.count - 1)]
            let a = uv[Int(t.x)], b = uv[Int(t.y)], d = uv[Int(t.z)]
            let area = abs((b - a).x * (d - a).y - (b - a).y * (d - a).x) / 2
            let m = area * Float(fab.density) * 1e-4 / 3
            for i in [t.x, t.y, t.z] {
                mass[Int(i)] += m
            }
            for (p, q, r) in [(t.x, t.y, t.z), (t.y, t.z, t.x), (t.z, t.x, t.y)] {
                let key = E(a: min(p, q), b: max(p, q))
                if let o = opp[key] {
                    let L = simd_distance(uv[Int(o)], uv[Int(r)])
                    bend.append(Link(i: o, j: r, rest: L, comp: L * L / (Float(fab.bend) * 6)))
                } else {
                    opp[key] = r
                    let e = uv[Int(q)] - uv[Int(p)], L = simd_length(e)
                    let s = (2 * e.x * e.y / max(L * L, 1e-9)); let diag = s * s     // 0: warp/weft, 1: bias
                    let K = Float(fab.stretch) * (1 - diag) + Float(fab.shear) * diag
                    stretch.append(Link(i: p, j: q, rest: L, comp: 1 / K))
                }
            }
        }
        // Shuffle the order so errors do not build up in one direction
        var rng = Lcg(s: 3); stretch.shuffle(using: &rng); bend.shuffle(using: &rng)
        for i in 0..<count { w[i] = mass[i] > 0 ? 1 / mass[i] : 0 }
        // Vertices welded by a seam share their mass
        for g in mesh.weld {
            let s = g.reduce(Float(0)) { $0 + mass[$1] } / Float(g.count)
            for i in g { w[i] = s > 0 ? 1 / s : 0 }
            weldFlat += g.map { Int32($0) }; weldOff.append(weldFlat.count)
            let c = g.reduce(V3.zero) { $0 + x[$1] } / Float(g.count)
            let r = g.map { simd_distance(x[$0], c) }.max()!
            weldStart.append(r)
        }
        var up = Array(0..<doc.pieces.count)
        func root(_ a: Int) -> Int { up[a] == a ? a : root(up[a]) }
        if doc.sofa == nil { for g in mesh.weld { for i in g { up[root(mesh.pieceOf[i])] = root(mesh.pieceOf[g[0]]) } } }
        // The parts of a sofa do not touch, so they are all sewn at once
        if doc.sofa != nil { for i in up.indices { up[i] = 0 }; selfCollision = false }
        // A garment is as far out as its outermost layer; within a layer, the closer it starts to the body, the further inside it is
        level = mesh.pieceOf.map { Int32(doc.pieces[$0].arrangement.layer ?? 1) }
        func layer(_ r: Int) -> Int { doc.pieces.indices.filter { root($0) == r }.map { doc.pieces[$0].arrangement.layer ?? 1 }.max() ?? 1 }
        func depth(_ r: Int) -> Double { doc.pieces.indices.filter { root($0) == r }.map { doc.pieces[$0].arrangement.dist }.max() ?? 0 }
        let order = Set(mesh.pieceOf.map(root)).sorted { (layer($0), depth($0), -$0) < (layer($1), depth($1), -$1) }
        let rank = Dictionary(uniqueKeysWithValues: order.enumerated().map { ($1, Int32($0)) })
        for i in mesh.fixed {       // rest on the surface
            var p = Self.arranged(doc: doc, mesh: mesh, body: body, only: i)
            for _ in 0..<4 { let (d, g) = body.sample(p); if d < 50 { p += g / max(simd_length(g), 0.3) * (thickness - d) } }
            held.append((i, p)); w[i] = 0
        }
        // Held points that are sewn together share one position
        for g in Dictionary(grouping: held.indices.filter { weldID[held[$0].0] >= 0 }, by: { weldID[held[$0].0] }).values {
            let c = g.reduce(V3.zero) { $0 + held[$1].1 } / Float(g.count)
            for k in g { held[k].1 = c }
        }
        garment = mesh.pieceOf.map { rank[root($0)]! }
        // One iteration per substep underestimates how hard a waistband squeezes, so it gets more friction instead
        grip = mesh.pieceOf.map { doc.pieces[$0].arrangement.slot == .waist ? 6 : 0.35 }
        garments = Array(repeating: Garment(), count: order.count)
        for (g, m) in mesh.weld.enumerated() { let k = Int(garment[m[0]]); garments[k].maxGap = max(garments[k].maxGap, weldStart[g]) }
        if garments.allSatisfy({ $0.maxGap < 3 }) && initial != nil {
            for k in garments.indices { garments[k] = Garment(closing: 1e6, maxGap: 0, settle: 1, closed: true, started: true) }
            seamClosure = 1
        }
    }
    private struct Lcg: RandomNumberGenerator { var s: UInt64; mutating func next() -> UInt64 { s = s &* 6364136223846793005 &+ 1442695040888963407; return s ^ (s >> 29) } }

    public static func arranged(doc: Document, mesh: ClothMesh, body: Body) -> [V3] {
        var out = [V3](repeating: .zero, count: mesh.uv.count)
        for (k, r) in mesh.range.enumerated() {
            if let p = doc.pieces[k].arrangement.place { let s = doc.pieces[k].arrangement.shift ?? .zero; for i in r { out[i] = p.place(Float(mesh.uv[i].x), Float(mesh.uv[i].y)) + s }; continue }
            let b = doc.pieces[k].bounds
            let f = body.frame(doc.pieces[k].arrangement, width: b.max.x - b.min.x)
            for i in r { out[i] = f.place(Float(mesh.uv[i].x), Float(mesh.uv[i].y)) }
        }
        return out
    }

    private static func arranged(doc: Document, mesh: ClothMesh, body: Body, only i: Int) -> V3 {
        let k = mesh.pieceOf[i], a = doc.pieces[k].arrangement, u = Float(mesh.uv[i].x), v = Float(mesh.uv[i].y)
        if let p = a.place { return p.place(u, v) + (a.shift ?? .zero) }
        let b = doc.pieces[k].bounds
        return body.frame(a, width: b.max.x - b.min.x).place(u, v)
    }

    /// Carries the current drape over to a new mesh after the pattern was edited
    public func transfer(to m: ClothMesh, oldDoc: Document, newDoc: Document) -> [V3] {
        var result = Self.arranged(doc: newDoc, mesh: m, body: body)
        result.withUnsafeMutableBufferPointer { buf in
        nonisolated(unsafe) let out = buf
        for (k, r) in m.range.enumerated() {
            guard let o = oldDoc.pieceIndex(newDoc.pieces[k].id) else { continue }
            let tr = mesh.triRange[o]
            if tr.isEmpty { continue }
            DispatchQueue.concurrentPerform(iterations: r.count) { j in
                let i = r.lowerBound + j
                let q = m.uv[i]
                var best = Double.infinity, pos = V3.zero
                for t in tr {
                    let T = mesh.tri[t], a = mesh.uv[Int(T.x)], b = mesh.uv[Int(T.y)], c = mesh.uv[Int(T.z)]
                    let den = cross2(b - a, c - a); if abs(den) < 1e-9 { continue }
                    let u = cross2(q - a, c - a) / den, v = cross2(b - a, q - a) / den, s = 1 - u - v
                    let outside = max(0, -min(u, v, s)) * abs(den).squareRoot()
                    if outside < best {
                        best = outside
                        pos = self.x[Int(T.x)] * Float(s) + self.x[Int(T.y)] * Float(u) + self.x[Int(T.z)] * Float(v)
                        if outside == 0 { break }
                    }
                }
                out[i] = pos
            }
        }
        }
        return result
    }

    // MARK: Stepping

    public func step(_ dt: Float = 1 / 60) {
        guard count > 0 else { return }
        if selfCollision && (seamClosure >= 1 || garments.count > 1 || upper != nil) { findPairs() } else { pairs.removeAll(keepingCapacity: true); layers.removeAll(keepingCapacity: true) }
        let h = dt / Float(substeps)
        for _ in 0..<substeps { substep(h) }
        time += dt
    }

    private func substep(_ h: Float) {
        // No gravity while sewing; it ramps up over 0.6 s once the seams are closed
        var grav = [Float](repeating: 0, count: garments.count), damp = grav, vmax = grav
        for k in garments.indices {
            if !garments[k].started { garments[k].started = k == 0 || (garments[k - 1].closed && garments[k - 1].settle > 0.7) }
            if garments[k].closed { garments[k].settle += h } else if garments[k].started { garments[k].closing += h * (25 + garments[k].closing * 2.5) }
            let ramp = min(1, garments[k].settle / 0.6)
            grav[k] = -981 * ramp * h; damp[k] = exp(-h * (8 - 6.8 * ramp)); vmax[k] = garments[k].closed ? 350 : 150
        }
        let waiting = garments.contains { !$0.started }
        for i in 0..<count {
            let k = Int(garment[i])
            var u = v[i]; u.y += grav[k]; u *= damp[k]
            let s = simd_length(u); if s > vmax[k] { u *= vmax[k] / s }
            prev[i] = x[i]; x[i] += u * h
        }
        let ih2 = 1 / (h * h)
        solve(stretch, ih2); solve(bend, ih2)
        weld()
        if !pairs.isEmpty || !layers.isEmpty { separate() }
        for (k, i) in gripVertices.enumerated() where k < gripOffsets.count {
            let t = gripTarget + gripOffsets[k]; let d = t - x[i], l = simd_length(d)
            x[i] += l > 0.25 ? d * (0.25 / l) : d
        }
        collide()
        weld()
        for (i, p) in held { x[i] = p }
        if waiting { for i in 0..<count where !garments[Int(garment[i])].started { x[i] = prev[i] } }
        let inv = 1 / h
        for i in 0..<count { v[i] = (x[i] - prev[i]) * inv }
        if seamClosure < 1 {
            for k in garments.indices where garments[k].started && garments[k].closing > garments[k].maxGap { garments[k].closed = true }
            let t = garments.reduce(Float(0)) { $0 + ($1.closed ? 1 : min(0.99, $1.closing / max($1.maxGap, 0.01))) }
            seamClosure = garments.allSatisfy(\.closed) ? 1 : min(0.99, t / Float(garments.count))
        }
    }

    @inline(__always) private func solve(_ links: [Link], _ ih2: Float) {
        links.withUnsafeBufferPointer { L in
            for k in 0..<L.count {
                let c = L[k], i = Int(c.i), j = Int(c.j)
                let d = x[i] - x[j], l = simd_length(d)
                if l < 1e-6 { continue }
                let s = (l - c.rest) / (l * (w[i] + w[j] + c.comp * ih2))
                x[i] -= d * (s * w[i]); x[j] += d * (s * w[j])
            }
        }
    }
    private func weld() {
        for g in 0..<weldStart.count {
            let a = weldOff[g], b = weldOff[g + 1]
            var c = V3.zero
            for k in a..<b { c += x[Int(weldFlat[k])] }
            c /= Float(b - a)
            let r = max(0, weldStart[g] - garments[Int(garment[Int(weldFlat[a])])].closing)
            if r == 0 { for k in a..<b { x[Int(weldFlat[k])] = c } } else {
                for k in a..<b {
                    let i = Int(weldFlat[k]), d = x[i] - c, l = simd_length(d)
                    if l > r { x[i] = c + d * (r / l) }
                }
            }
        }
    }
    private func collide() {
        for i in 0..<count {
            let (d, g) = body.sample(x[i])
            if d >= thickness {
                if x[i].y < floor { x[i].y = floor; x[i].x = prev[i].x; x[i].z = prev[i].z }
                continue
            }
            let gl = max(simd_length(g), 0.3), nrm = g / gl
            let depth = min((thickness - d) / gl, 0.8)
            x[i] += nrm * depth
            let m = x[i] - prev[i], t = m - nrm * simd_dot(m, nrm), tl = simd_length(t)
            let mu: Float = garments[Int(garment[i])].closed ? grip[i] : 0.05
            if tl > 1e-7 { x[i] -= t * min(1, mu * depth / tl) }
        }
    }

    private var head: [Int32] = [], next: [Int32] = []
    private func findPairs() {
        let r = spacing * 0.62, reach = r * 1.35, inv = 1 / reach
        let size = 16384
        if head.count != size { head = Array(repeating: -1, count: size); next = Array(repeating: -1, count: count) }
        @inline(__always) func key(_ a: Int32, _ b: Int32, _ c: Int32) -> Int {
            Int(UInt32(bitPattern: a &* 73856093 ^ b &* 19349663 ^ c &* 83492791) & 16383)
        }
        pairs.removeAll(keepingCapacity: true); layers.removeAll(keepingCapacity: true)
        let closed = garments.map(\.closed)     // while sewing, only collide with other garments
        head.withUnsafeMutableBufferPointer { H in next.withUnsafeMutableBufferPointer { N in
            for i in 0..<size { H[i] = -1 }
            for i in 0..<count {
                let q = x[i] * inv
                let cx = Int32(q.x.rounded(.down)), cy = Int32(q.y.rounded(.down)), cz = Int32(q.z.rounded(.down))
                for dz in Int32(-1)...1 { for dy in Int32(-1)...1 { for dx in Int32(-1)...1 {
                    var j = H[key(cx + dx, cy + dy, cz + dz)]
                    while j >= 0 {
                        let o = Int(j)
                        j = N[o]
                        if let up = upper, up[i] * up[o] < 0 {
                            if weldID[i] < 0 || weldID[i] != weldID[o], simd_distance_squared(x[i], x[o]) < reach * reach { layers.append((Int32(up[i] > 0 ? i : o), Int32(up[i] > 0 ? o : i), V3(0, 1, 0))) }
                            continue
                        }
                        if garment[i] == garment[o] && !closed[Int(garment[i])] { continue }
                        let e = x[i] - x[o]
                        if simd_length_squared(e) > reach * reach { continue }
                        if garment[i] != garment[o] {
                            let inner = garment[i] < garment[o] ? i : o, (d, g) = body.sample(x[inner]), l = simd_length(g)
                            if d < 12 && l > 0.5 { layers.append((Int32(i + o - inner), Int32(inner), g / l)); continue }
                        }
                        if weldID[i] >= 0 && weldID[i] == weldID[o] { continue }
                        // Pieces of one garment that lie over each other, such as a pocket on a front
                        if level[i] != level[o] && weldID[i] < 0 && weldID[o] < 0 {
                            let inner = level[i] < level[o] ? i : o, (d, g) = body.sample(x[inner]), l = simd_length(g)
                            if d < 12 && l > 0.5 { layers.append((Int32(i + o - inner), Int32(inner), g / l)); continue }
                        }
                        if mesh.pieceOf[i] == mesh.pieceOf[o], simd_distance_squared(uv[i], uv[o]) < r * r * 1.2 { continue }
                        pairs.append(SIMD2(Int32(i), Int32(o)))
                    }
                } } }
                let k = key(cx, cy, cz); N[i] = H[k]; H[k] = Int32(i)
            }
        } }
    }
    private func separate() {
        let r = spacing * 0.62
        // The outer garment stays outside, whichever side it is on now
        for (a, b, n) in layers {
            let i = Int(a), j = Int(b), d = x[i] - x[j], gap = simd_dot(d, n), side = simd_length_squared(d - n * gap)
            let need = r * 0.75 * (1 - side / (r * r * 1.8)); if gap >= need || need <= 0 { continue }
            let s = min(need - gap, 0.06), m = w[i] + w[j]; if m <= 0 { continue }
            x[i] += n * (s * w[i] / m); x[j] -= n * (s * w[j] / m)
            let rel = ((x[i] - prev[i]) - (x[j] - prev[j])) * 0.08
            x[i] -= rel; x[j] += rel
        }
        pairs.withUnsafeBufferPointer { P in
            for k in 0..<P.count {
                let i = Int(P[k].x), j = Int(P[k].y)
                let d = x[i] - x[j], l2 = simd_length_squared(d)
                if l2 >= r * r || l2 < 1e-8 { continue }
                let l = l2.squareRoot(), s = min((r - l) / l * 0.5, 0.05 / l)
                x[i] += d * s; x[j] -= d * s
                // Cloth-to-cloth friction
                let rel = ((x[i] - prev[i]) - (x[j] - prev[j])) * 0.08
                x[i] -= rel; x[j] += rel
            }
        }
    }

    // MARK: Readout

    public func positions() -> [V3] { Array(UnsafeBufferPointer(start: x, count: count)) }
    /// Average strain per vertex (+0.05 = 5% stretched)
    public func strain() -> [Float] {
        var s = [Float](repeating: 0, count: count), c = s
        for l in stretch {
            let e = simd_distance(x[Int(l.i)], x[Int(l.j)]) / l.rest - 1
            s[Int(l.i)] += e; s[Int(l.j)] += e; c[Int(l.i)] += 1; c[Int(l.j)] += 1
        }
        for i in 0..<count { s[i] /= max(1, c[i]) }
        return s
    }
    public func meanSpeed() -> Float { var s: Float = 0; for i in 0..<count { s += simd_length(v[i]) }; return s / Float(max(count, 1)) }
    public func maxPenetration() -> Float { var m: Float = 0; for i in 0..<count { m = max(m, -body.sample(x[i]).0) }; return m }
    public func maxSeamGap() -> Float {
        var m: Float = 0
        for g in mesh.weld { for i in g { m = max(m, simd_distance(x[i], x[g[0]])) } }
        return m
    }
    /// Moves the whole garment a vertex belongs to without changing its shape
    public func translate(garmentOf i: Int, by d: V3) {
        for k in 0..<count where garment[k] == garment[i] { x[k] += d; prev[k] += d; v[k] = .zero }
    }
    public func grab(_ i: Int, at p: V3) {
        // Only the cloth that was clicked: spread out from there, so that neither the garment below nor the far side of a sleeve comes along
        let near = (0..<count).map { garment[$0] == garment[i] && simd_distance_squared(x[$0], x[i]) < 6 }
        var held = [Bool](repeating: false, count: count), grew = true; held[i] = true
        while grew {
            grew = false
            func spread(_ a: Int, _ b: Int) { if held[a] && !held[b] && near[b] { held[b] = true; grew = true } }
            for t in mesh.tri { let a = Int(t.x), b = Int(t.y), c = Int(t.z); spread(a, b); spread(b, a); spread(b, c); spread(c, b); spread(c, a); spread(a, c) }
            for g in mesh.weld where seamClosure >= 1 { for k in g { spread(g[0], k); spread(k, g[0]) } }
        }
        gripVertices = held.indices.filter { held[$0] }
        gripOffsets = gripVertices.map { x[$0] - p }
        gripTarget = p
    }
    public func release() { gripVertices = []; gripOffsets = [] }
}
