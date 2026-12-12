// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 watchan

import Foundation
import simd

/// Measurements of a corner sofa-bed, in cm. The covers are drafted from these, and the 3D form is built from them.
public struct SofaSpec: Codable, Equatable {
    public var name = "Corner Sofa-Bed"
    public var width = 230.0            // outside to outside of the arms
    public var depth = 90.0             // back to front at the short arm
    public var chaiseDepth = 151.0      // back to front at the long arm
    public var frameHeight = 66.0       // floor to top of the arms and backrest
    public var frameBase = 13.0         // thickness of the arms and backrest at the floor
    public var frameTop = 9.0           // thickness just below the rounded top
    public var innerDrop = 36.0         // how far the cover reaches down on the seat side, from the top
    public var seatHeight = 44.0        // floor to top of the seat
    public var seatThickness = 16.0     // thickness of the seat that the cover wraps
    public var seatWidth = 138.0        // width of the wide seat
    public var pullWidth = 138.0, pullDepth = 62.0, pullThickness = 16.0     // pull-out mattress
    public var floorGap = 2.0
    public var smallCushion = 50.0, largeCushion = 60.0, flange = 2.0        // finished size including the flange
    public var smallCount = 3, largeCount = 2
    public var ease = 1.0               // added to widths, lengths and thicknesses
    public var chaiseOnLeft = true      // as seen from the front
    public init() {}

    public var innerWidth: Double { width - 2 * frameBase }
    public var chaiseWidth: Double { innerWidth - seatWidth }
    public var baseHeight: Double { seatHeight - seatThickness - floorGap }
    /// Dimensions that cannot be drafted are reported here
    public var problem: String? {
        if chaiseWidth < 20 { return "The seat is too wide for the space between the arms." }
        if frameTop > frameBase || frameTop < 4 { return "The top thickness must be between 4 cm and the thickness at the floor." }
        if baseHeight < 5 { return "The seat is too thick for its height." }
        if innerDrop < 12 || innerDrop > frameHeight - floorGap - 2 { return "The seat-side drop does not fit the height of the arms." }
        if chaiseDepth <= depth + 5 { return "The chaise must be deeper than the rest of the sofa." }
        return nil
    }

    /// Cross-section of an arm, from the outer bottom over the top to the inner bottom. x: 0 at the outer face, growing towards the seat.
    func profile(grow e: Double) -> [Cubic] {
        let b = frameBase + e, t = frameTop + e, H = frameHeight + e / 2, g = floorGap
        let r = min(5, t * 0.55), k = 0.5523
        func line(_ a: Vec2, _ b: Vec2) -> Cubic { Cubic(a, a, b, b) }
        // The inner face leans outwards towards the top
        let dir = simd_normalize(Vec2(t - b, H - g)), A = Vec2(0, H - r), M = Vec2(t / 2, H), B = Vec2(b, g) + dir * ((H - r - g) / dir.y)
        let top = B.x - M.x
        let split = Vec2(b, g) + dir * ((frameHeight - innerDrop - g) / dir.y)
        return [line(Vec2(0, g), A),
                Cubic(A, A + Vec2(0, r * k), M - Vec2(t / 2 * k, 0), M),
                Cubic(M, M + Vec2(top * k, 0), B + dir * (r * k), B),
                line(B, split), line(split, Vec2(b, g))]
    }
}

/// Exact position of a piece before draping. The piece runs along `across`; its height follows `path` from v = `from` to v = `to`.
public struct Placement: Codable, Equatable {
    public var across: V3, path: [V3], from: Double, to: Double
    /// Half width and half height of a lid: anything beyond it is folded straight down
    public var lid: Vec2?
    public init(across: V3, path: [V3], from: Double, to: Double) { self.across = across; self.path = path; self.from = from; self.to = to }
    public func place(_ u: Float, _ v: Float) -> V3 {
        guard let lid else { return along(u, v) }
        let a = Float(lid.x), b = Float(lid.y), down = max(0, abs(u) - a) + max(0, abs(v) - b)
        // Spread slightly outwards so the sides start clear of the form
        let k = 1 + min(down, 1) * 0.8 / max(a, b)
        return along(min(a, max(-a, u)) * k, min(b, max(-b, v)) * k) - V3(0, down, 0)
    }
    private func along(_ u: Float, _ v: Float) -> V3 {
        var total: Float = 0
        for i in 1..<path.count { total += simd_distance(path[i], path[i - 1]) }
        var s = (v - Float(from)) / Float(to - from) * total
        for i in 1..<path.count {
            let l = simd_distance(path[i], path[i - 1])
            if s <= l || i == path.count - 1 { return path[i - 1] + (path[i] - path[i - 1]) * (s / max(l, 1e-6)) + across * u }
            s -= l
        }
        return path[0]
    }
}

/// Solid that covers are fitted on
enum FormPart {
    case box(center: V3, half: V3)
    case prism(origin: V3, out: V3, half: Float, outline: [SIMD2<Float>])     // outline x grows against `out`
    case pillow(center: V3, half: Float, thick: Float)

    static func rounded(_ a: Float, _ b: Float, _ r: Float) -> Float {
        let p = SIMD2(a + r, b + r)
        return simd_length(simd_max(p, .zero)) + min(max(p.x, p.y), 0) - r
    }
    func d(_ p: V3) -> Float {
        switch self {
        case .box(let c, let h):
            let r: Float = 1.5, q = simd_abs(p - c) - h + V3(repeating: r)
            return simd_length(simd_max(q, .zero)) + min(max(q.x, q.y, q.z), 0) - r
        case .prism(let o, let out, let h, let poly):
            let q = p - o, s = SIMD2(-simd_dot(q, out), q.y), a = simd_dot(q, simd_cross(V3(0, 1, 0), out))
            var best = Float.infinity, inside = false, j = poly.count - 1
            for i in poly.indices {
                let e = poly[j] - poly[i], w = s - poly[i], t = min(1, max(0, simd_dot(w, e) / max(simd_dot(e, e), 1e-9)))
                best = min(best, simd_length_squared(w - e * t))
                if (poly[i].y > s.y) != (poly[j].y > s.y), s.x < (poly[j].x - poly[i].x) * (s.y - poly[i].y) / (poly[j].y - poly[i].y) + poly[i].x { inside.toggle() }
                j = i
            }
            return Self.rounded(best.squareRoot() * (inside ? -1 : 1), abs(a) - h, 1.0)
        case .pillow(let c, let h, let t):
            let q = simd_abs(p - c), x = min(1, q.x / h), y = min(1, q.y / h)
            let z = t / 2 * ((1 - x * x) * (1 - y * y)).squareRoot()
            return max(max(q.x, q.y) - h, (q.z - z) * 0.75)
        }
    }
}

public struct SofaDraft {
    public var document: Document
    /// Moves each piece from the exploded view back to where it sits on the sofa
    public var assemble: [V3]
    var form: [FormPart]
    var lo: V3, hi: V3
}

extension Templates {
    private static func P(_ x: Double, _ y: Double, _ i: Vec2 = .zero, _ o: Vec2 = .zero) -> (Vec2, Vec2, Vec2) { (Vec2(x, y), i, o) }

    /// Covers for a corner sofa-bed. The parts are shown pulled apart so that each cover can be checked on its own.
    public static func sofa(_ s: SofaSpec) -> SofaDraft {
        var d = Document(); d.sofa = s; d.fixedEdges = []
        var form: [FormPart] = [], moved: [V3] = []
        let e = s.ease, X = V3(1, 0, 0), Y = V3(0, 1, 0), Z = V3(0, 0, 1), side: Float = s.chaiseOnLeft ? 1 : -1
        let zc = -70.0, fabric = d.fabrics.firstIndex { $0.name == "Linen" } ?? 0
        func ids(_ p: Int) -> [Int] { d.pieces[d.pieceIndex(p)!].points.map(\.id) }
        func sew(_ a: Int, _ b: Int, _ rev: Bool = true) { d.seams.append(Seam(id: d.newID(), a: a, b: b, reversed: rev)) }
        func piece(_ name: String, _ pts: [(Vec2, Vec2, Vec2)], at b: Vec2, symmetric: Bool = true, place: Placement, _ allow: [Double], from shift: V3) -> Int {
            var a = Arrangement(.front); a.place = place
            moved.append(-shift)
            return d.addPiece(name: name, pts, board: b, symmetric: symmetric, fabric: fabric, arrangement: a, allowance: allow)
        }
        /// Positions are given for the sofa with its chaise on the left and mirrored when it is on the right
        func at(_ x: Double, _ y: Double, _ z: Double) -> V3 { V3(Float(x) * side, Float(y), Float(z + zc)) }

        // Arms and backrest: one strip over the top plus a panel at each end
        let hem = 5.0, outline = s.profile(grow: 0), cover = s.profile(grow: e)
        func frame(_ name: String, length: Double, center: V3, out: V3, shift: V3, board: Vec2) {
            let o = center + shift, across = simd_cross(Y, out), L = length + e, h = L / 2
            form.append(.prism(origin: o, out: out, half: Float(length / 2), outline: outline.flatMap { $0.flatten(12).dropLast() }.map { SIMD2(Float($0.x), Float($0.y)) } + [SIMD2(Float(s.frameBase), Float(s.floorGap))]))
            func world(_ q: Vec2, _ off: Float = 0) -> V3 { o + out * Float(e / 2 - q.x) + Y * Float(q.y) }
            var v = [0.0]; for c in cover[0..<4] { v.append(v.last! + c.length) }
            var path: [V3] = []
            for c in cover[0..<4] { path += c.flatten(8).dropLast().map { world($0) } }; path.append(world(cover[3].d))
            // Start slightly outside the form
            let mid = world(Vec2(s.frameBase / 2, s.frameHeight / 2))
            path = path.map { p in let w = simd_dot(p - mid, out); return p + out * (w > 0 ? 0.8 : -0.8) + Y * (p.y > o.y + Float(s.frameHeight) - 6 ? 0.8 : 0) }
            let strip = piece(name, [P(-h, 0), P(h, 0)] + (1...4).map { P(h, v[$0]) } + (1...4).reversed().map { P(-h, v[$0]) },
                              at: board, place: Placement(across: across, path: path, from: 0, to: v[4]), [hem, 1, 1, 1, 1, hem, 1, 1, 1, 1], from: shift)
            let c = cover
            let pts = [(c[4].d, Vec2.zero, Vec2.zero), (c[4].a, .zero, .zero), (c[2].d, .zero, c[2].c - c[2].d), (c[2].a, c[2].b - c[2].a, c[1].c - c[1].d), (c[1].a, c[1].b - c[1].a, .zero), (c[0].a, .zero, .zero)]
            func end(_ m: Float) -> Placement {
                let b = o + across * (m * Float(h + 0.8)) + out * Float(e / 2)
                return Placement(across: out * -m, path: [b, b + Y * 10], from: 0, to: 10)
            }
            let g = piece(name + " End", pts, at: board + Vec2(h + 12, 0), symmetric: false, place: end(1), [hem, 1, 1, 1, 1, hem], from: shift)
            // Edges of the end panel: 0 below the cover on the seat side, 1 seat side, 2 and 3 over the top, 4 outside, 5 bottom
            let m = d.addMirror(of: g, name: name + " End (mirrored)", board: board + Vec2(h + 12 + s.frameBase * 2 + 18, 0), slot: .front)!
            d.pieces[d.pieceIndex(m)!].arrangement.place = end(-1); moved.append(-shift)
            let a = ids(strip), p = ids(g), q = ids(m)
            for i in 0..<4 { sew(a[1 + i], p[4 - i]); sew(a[9 - i], q[4 - i], false) }
        }
        let W = s.width / 2, IW = s.innerWidth / 2, gap = 30.0, gf = Float(gap)
        var y = 0.0
        let strip = cover[0..<4].reduce(0) { $0 + $1.length } + 2 * hem + 8
        frame("Backrest", length: s.innerWidth, center: at(0, 0, 0), out: -Z, shift: Z * -gf, board: Vec2(0, y)); y -= strip
        frame("Long Arm", length: s.chaiseDepth, center: at(-W, 0, s.chaiseDepth / 2), out: X * -side, shift: X * (-side * gf), board: Vec2(0, y)); y -= strip
        frame("Short Arm", length: s.depth, center: at(W, 0, s.depth / 2), out: X * side, shift: X * (side * gf), board: Vec2(0, y)); y -= s.chaiseDepth / 2 + 40

        // Seats: a single panel folded down on all four sides, with a seam at each corner
        func box(_ name: String, _ w: Double, _ dp: Double, _ h: Double, center: V3, shift: V3, board: Vec2) {
            let a = (w + e) / 2, b = (dp + e) / 2, c = center + shift
            form.append(.box(center: c, half: V3(Float(w / 2), Float(h / 2), Float(dp / 2))))
            let o = c + Y * Float(h / 2 + 0.8)
            let pts = [P(-a, -b - h), P(a, -b - h), P(a, -b), P(a + h, -b), P(a + h, b), P(a, b), P(a, b + h), P(-a, b + h), P(-a, b), P(-a - h, b), P(-a - h, -b), P(-a, -b)]
            var lid = Placement(across: X, path: [o, o - Z * 10], from: 0, to: 10); lid.lid = Vec2(a, b)
            let k = ids(piece(name, pts, at: board, place: lid, [hem, 1, 1, hem, 1, 1, hem, 1, 1, hem, 1, 1], from: shift))
            for i in stride(from: 1, to: 12, by: 3) { sew(k[i], k[i + 1]) }
        }
        let cw = s.chaiseWidth, sw = s.seatWidth, fb = s.frameBase, t = s.seatThickness, cx = -IW + cw / 2, sx = IW - sw / 2
        let right = -110 + (cw + max(sw, s.pullWidth)) / 2 + t + max(t, s.pullThickness) + 2 * hem + 10
        box("Chaise Seat", cw, s.chaiseDepth - fb, t, center: at(cx, s.seatHeight - t / 2, (fb + s.chaiseDepth) / 2), shift: V3(-20 * side, 40, 0), board: Vec2(-110, y))
        box("Seat", sw, s.depth - fb, t, center: at(sx, s.seatHeight - t / 2, (fb + s.depth) / 2), shift: V3(20 * side, 40, 0), board: Vec2(right, y))
        box("Pull-Out Mattress", s.pullWidth, s.pullDepth, s.pullThickness, center: at(sx, s.floorGap + s.pullThickness / 2, fb + s.pullDepth / 2 + 4),
            shift: V3(26 * side, 0, Float(s.depth - fb + 34)), board: Vec2(right, y - s.depth - t - 20))

        // Fronts below the seats, held along the top edge with hook-and-loop tape
        let bh = s.baseHeight, by = s.floorGap
        form.append(.box(center: at(cx, by + bh / 2, (fb + s.chaiseDepth) / 2), half: V3(Float(cw / 2), Float(bh / 2), Float((s.chaiseDepth - fb) / 2))))
        form.append(.box(center: at(sx, by + bh / 2, (fb + s.depth) / 2), half: V3(Float(sw / 2) - 1, Float(bh / 2), Float((s.depth - fb) / 2))))
        func skirt(_ name: String, _ w: Double, center: V3, across: V3, board: Vec2, symmetric: Bool, _ allow: [Double]) -> [Int] {
            let n = simd_cross(across, Y), o = center + n * 0.6
            let k = ids(piece(name, [P(-w / 2, 0), P(w / 2, 0), P(w / 2, bh), P(-w / 2, bh)], at: board, symmetric: symmetric, place: Placement(across: across, path: [o, o + Y * 10], from: 0, to: 10), allow, from: .zero))
            d.fixedEdges!.append(k[2]); return k
        }
        y = min(y - (s.chaiseDepth - fb) / 2 - t, y - s.depth - t - 20 - s.pullDepth / 2 - s.pullThickness) - bh - 24
        let ret = s.chaiseDepth - s.depth
        _ = skirt("Seat Front", sw, center: at(sx, by, s.depth), across: X, board: Vec2(-130 + cw / 2 + ret + 30 + sw / 2, y), symmetric: true, [2, hem, hem, hem])
        let f = skirt("Chaise Front", cw + e / 2, center: at(cx + e / 4, by, s.chaiseDepth), across: X, board: Vec2(-130, y), symmetric: false, s.chaiseOnLeft ? [2, 1, hem, hem] : [2, hem, hem, 1])
        let r = skirt("Chaise Side", ret + e / 2, center: at(-IW + cw, by, (s.depth + s.chaiseDepth + e / 2) / 2), across: Z * -side, board: Vec2(-130 + (cw + ret) / 2 + 14, y), symmetric: false, s.chaiseOnLeft ? [2, hem, hem, 1] : [2, 1, hem, hem])
        if s.chaiseOnLeft { sew(f[1], r[3]) } else { sew(f[3], r[1]) }

        // Loose cushions: plain front, back in two parts with a zipper
        y -= max(s.smallCushion, s.largeCushion) + 24
        func cushion(_ name: String, _ size: Double, count: Int, x: Double, board: Vec2) {
            guard count > 0 else { return }
            let h = size / 2, zip = 12.0, shift = V3(0, 80, -20), c = at(x, s.seatHeight + size / 2, fb + 5) + shift, inner = h - s.flange
            form.append(.pillow(center: c, half: Float(inner - 0.6), thick: Float(size * 0.26)))
            let th = Float(size * 0.13) + 0.8, o = c - Y * Float(h)
            func pl(_ n: V3) -> Placement { let b = o + n * th; return Placement(across: simd_cross(Y, n), path: [b, b + Y * 10], from: 0, to: 10) }
            let a = ids(piece(name + " Front", [P(-h, 0), P(h, 0), P(h, zip), P(h, size), P(-h, size), P(-h, zip)], at: board, place: pl(Z), [1, 1, 1, 1, 1, 1], from: shift))
            let l = ids(piece(name + " Back, Lower", [P(-h, 0), P(h, 0), P(h, zip), P(-h, zip)], at: board + Vec2(size + 10, 0), place: pl(-Z), [1, 1, 2, 1], from: shift))
            let u = ids(piece(name + " Back, Upper", [P(-h, zip), P(h, zip), P(h, size), P(-h, size)], at: board + Vec2(size + 10, 10), place: pl(-Z), [2, 1, 1, 1], from: shift))
            sew(a[0], l[0]); sew(a[1], l[3]); sew(a[5], l[1]); sew(a[2], u[3]); sew(a[4], u[1]); sew(a[3], u[2]); sew(l[2], u[0])
            if count > 1 { for i in d.pieces.indices.suffix(3) { d.pieces[i].copies = count } }
        }
        cushion("Small Cushion", s.smallCushion, count: s.smallCount, x: -35, board: Vec2(-130, y))
        cushion("Large Cushion", s.largeCushion, count: s.largeCount, x: 35, board: Vec2(20, y))

        let ex = Float(s.width / 2 + gap + 8)
        return SofaDraft(document: d, assemble: moved, form: form, lo: V3(-ex, -2, Float(zc - gap - 12)),
                         hi: V3(ex, Float(s.seatHeight + max(s.largeCushion, s.smallCushion) + 80 + 6), Float(zc + max(s.chaiseDepth, s.depth + 38 + s.pullDepth) + 12)))
    }
}
