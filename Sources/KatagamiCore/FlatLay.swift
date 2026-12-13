// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 watchan

import Foundation
import simd

/// Sews a garment lying flat on a table, with nobody in it
public enum FlatLay {
    /// Where each vertex starts. The page is seen from above: x to the right, z towards the viewer, y up.
    static func start(_ d: Document, _ m: ClothMesh) -> [V3] {
        func hash(_ x: Float, _ y: Float) -> Float { let s = sin(x * 0.31 + 1.7) * cos(y * 0.23 + 0.6) + 0.6 * sin(x * 0.17 - y * 0.29 + 2.1); return s * 0.5 }
        let front = d.pieces.firstIndex { $0.arrangement.slot == .front }
        let pants = d.pieces.contains { $0.arrangement.slot == .skirtFront }
        let shirtW = front.map { d.pieces[$0].bounds.max.x } ?? 0, pantsW = d.pieces.filter { $0.arrangement.slot == .skirtFront }.map { $0.bounds.max.x }.max() ?? 0
        let both = front != nil && pants
        let shirtX = both ? Float(-pantsW - 6) : 0, pantsX = both ? Float(shirtW + 10) : 0
        // Shoulder point and neckline of the shirt
        var shoulder = Vec2(14, -3)
        if let f = front { let p = d.pieces[f].points; shoulder = p[3].p }
        let neck = front.map { d.pieces[$0].points[4].p } ?? Vec2(7, 0)
        func curve(_ c: [Vec2]) -> (Double) -> Double {       // height of the neckline at a fraction of its half width
            { t in let x = t * neck.x; for i in 1..<c.count where (c[i - 1].x - x) * (c[i].x - x) <= 0 { let w = c[i].x - c[i - 1].x; return abs(w) < 1e-9 ? c[i].y : c[i - 1].y + (c[i].y - c[i - 1].y) * (x - c[i - 1].x) / w }; return 0 }
        }
        let frontNeck = curve(front.map { d.pieces[$0].edge(4).flatten(40) } ?? [.zero])
        let backNeck = curve(d.pieces.first { $0.arrangement.slot == .back }.map { $0.edge(4).flatten(40) } ?? [.zero])
        var out = [V3](repeating: .zero, count: m.uv.count)
        for (k, r) in m.range.enumerated() {
            let p = d.pieces[k], half = (p.bounds.max.x - p.bounds.min.x) / 2
            for i in r {
                let u = m.uv[i].x, v = m.uv[i].y; var x = 0.0, y = 0.0, up: Float = 1.6, shift = shirtX
                switch p.arrangement.slot {
                case .front: (x, y) = (u, v)
                case .back: (x, y, up) = (-u, v, 0.45)
                case .leftArm, .rightArm:
                    // Folded along the top; the front half lies on top
                    let s = p.arrangement.slot == .leftArm ? 1.0 : -1.0, a = 52.0 * .pi / 180, q = Vec2(cos(a), -sin(a)), n = Vec2(-sin(a), -cos(a))
                    let e = shoulder + q * -v + n * abs(u); (x, y) = (e.x * s, e.y); up = u * s < 0 ? 1.6 : 0.45
                case .neck:
                    // Right on the neckline, front part on top
                    let hf = p.points.map { abs($0.p.x) }.filter { $0 < half - 0.5 }.min() ?? half / 2, f = abs(u) < hf
                    let t = f ? u / hf : (u > 0 ? 1 : -1) * (half - abs(u)) / (half - hf)
                    x = neck.x * t; y = (f ? frontNeck : backNeck)(abs(t)) + v; up = f ? 1.7 : 0.45
                case .skirtFront, .skirtBack:
                    // Legs slightly apart, so that the inside leg seams lie next to each other
                    let side = p.bounds.max.x > -p.bounds.min.x ? 1.0 : -1.0, ext = side > 0 ? -p.bounds.min.x : p.bounds.max.x, crotch = p.points[4].p.y, t = min(max(v / crotch, 0), 1)
                    x = u + side * ext * 0.05 * t * t * (3 - 2 * t); y = v; shift = pantsX
                    if p.arrangement.slot == .skirtBack { x = -x; up = 0.45 }
                case .waist: let f = abs(u) < half / 2; x = f ? u : (u > 0 ? 1 : -1) * half - u; y = v + 0.5; up = f ? 1.7 : 0.45; shift = pantsX
                default: (x, y) = (u, v)
                }
                // Laid down by hand: not perfectly smooth
                out[i] = V3(Float(x) * 0.985 + shift, up + 0.35 * hash(Float(x), Float(y)) * (up > 1 ? 1 : 0.2), -Float(y) * 0.985)
            }
        }
        return out
    }
    /// `place` gives the starting position of a point of a piece: x to the right, y above 1 for the upper layer and below for the lower, z towards the viewer.
    public static func sew(_ d: Document, spacing h: Double = 0.8, place: ((Int, Vec2) -> V3)? = nil) -> (mesh: ClothMesh, positions: [V3], solver: ClothSolver) {
        let m = ClothMesh(d, spacing: h), x = place.map { f in m.uv.indices.map { f(m.pieceOf[$0], m.uv[$0]) } } ?? start(d, m)
        let lo = x.reduce(x[0]) { simd_min($0, $1) } - 12, hi = x.reduce(x[0]) { simd_max($0, $1) } + 12
        let S = ClothSolver(doc: d, mesh: m, body: Body(table: V3(lo.x, -3, lo.z), V3(hi.x, 8, hi.z)), spacing: h, initial: x)
        let sewn = Set(m.weld.flatMap { $0 })
        S.upper = x.indices.map { i in
            let s = d.pieces[m.pieceOf[i]].arrangement.slot
            if sewn.contains(i) || ([.leftArm, .rightArm].contains(s) && abs(m.uv[i].x) < h * 0.9) { return 0 }     // along folds and seams
            return x[i].y > 1.02 ? 1 : -1
        }
        var f = 0; while S.seamClosure < 1 && f < 900 { S.step(); f += 1 }
        for _ in 0..<420 { S.step() }
        return (m, smooth(m, S.positions()), S)
    }
    /// Strokes out the small crumples, as one does by hand, without shrinking the garment
    static func smooth(_ m: ClothMesh, _ p: [V3], passes: Int = 14) -> [V3] {
        var id = Array(p.indices); for g in m.weld { for i in g { id[i] = g[0] } }
        // Inside a piece, weights come from the flat pattern, so an uneven mesh does not show.
        // Open edges and folded side seams are only smoothed along themselves; corners of the open edges stay put.
        var near = [[(Int, Float)]](repeating: [], count: p.count), line = [Set<Int>](repeating: [], count: p.count)
        for t in m.tri {
            let v = [Int(t.x), Int(t.y), Int(t.z)]
            for k in 0..<3 {
                let a = v[k], b = v[(k + 1) % 3], c = v[(k + 2) % 3], u = m.uv[a] - m.uv[c], w = m.uv[b] - m.uv[c]
                let cot = Float(max(0.02, (u.x * w.x + u.y * w.y) / max(abs(u.x * w.y - u.y * w.x), 1e-9)))
                near[id[a]].append((id[b], cot)); near[id[b]].append((id[a], cot))
            }
        }
        for c in m.contour { for (k, i) in c.enumerated() { let a = id[Int(i)], b = id[Int(c[(k + 1) % c.count])]; if a != b { line[a].insert(b); line[b].insert(a) } } }
        var count: [SIMD2<Int>: Int] = [:], open = Set<Int>()
        for t in m.tri { for (a, b) in [(t.x, t.y), (t.y, t.z), (t.z, t.x)] { let a = id[Int(a)], b = id[Int(b)]; count[SIMD2(min(a, b), max(a, b)), default: 0] += 1 } }
        for (e, c) in count where c == 1 { open.insert(e.x); open.insert(e.y) }
        var up = [Float](repeating: 0, count: p.count), folded = Set<Int>()       // which way the cloth faces at each vertex
        for t in m.tri { let a = Int(t.x), b = Int(t.y), c = Int(t.z), y = simd_cross(p[b] - p[a], p[c] - p[a]).y; up[a] += y; up[b] += y; up[c] += y }
        for g in m.weld where g.contains(where: { up[$0] > 0 }) && g.contains(where: { up[$0] < 0 }) { folded.insert(g[0]) }
        var x = p
        for k in 0..<passes * 2 {
            let f: Float = k % 2 == 0 ? 0.5 : -0.52, q = x
            for i in p.indices where id[i] == i {
                if line[i].isEmpty || !(open.contains(i) || folded.contains(i)) {
                    let w = near[i].reduce(Float(0)) { $0 + $1.1 }; if w <= 0 { continue }
                    x[i] = q[i] + (near[i].reduce(V3.zero) { $0 + q[$1.0] * $1.1 } / w - q[i]) * f
                } else if line[i].count == 2 {
                    let n = Array(line[i]), a = simd_distance(q[n[0]], q[i]), b = simd_distance(q[n[1]], q[i]); if a + b < 1e-5 { continue }
                    x[i] = q[i] + ((q[n[0]] * b + q[n[1]] * a) / (a + b) - q[i]) * f
                }
            }
        }
        return p.indices.map { x[id[$0]] }
    }
}
