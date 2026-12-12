// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 watchan

import Foundation
import simd

/// Editing operations. Changes also propagate to symmetric counterparts and linked mirror pieces.
extension Document {
    static let flip = Vec2(-1, 1)

    /// Index of the mirrored point; a point on the center line is its own partner.
    public func partner(_ p: Piece, _ i: Int) -> Int? {
        guard p.symmetric else { return nil }
        return p.points.indices.first { simd_distance(p.points[$0].p, p.points[i].p * Self.flip) < 0.01 }
    }
    public func isSymmetric(_ p: Piece) -> Bool { p.symmetric && p.points.indices.allSatisfy { partner(p, $0) != nil } }

    /// Turns on symmetric editing: puts the center line in the middle of the piece and evens out small differences
    /// between the two sides (up to `tolerance` cm). Returns false, changing nothing, if the piece isn't close to symmetric.
    public mutating func makeSymmetric(_ id: Int, tolerance: Double = 0.5) -> Bool {
        guard let k = pieceIndex(id) else { return false }
        var p = pieces[k]
        let c = Vec2((p.bounds.min.x + p.bounds.max.x) / 2, 0), n = p.points.count
        for i in 0..<n { p.points[i].p -= c }
        // Mirroring reverses the outline, so point i pairs with s - i for some fixed s
        func error(_ s: Int) -> Double { (0..<n).map { simd_distance(p.points[$0].p * Self.flip, p.points[(s - $0 + 2 * n) % n].p) }.max()! }
        guard let s = (0..<n).min(by: { error($0) < error($1) }), error(s) <= tolerance else { return false }
        let o = p.points
        for i in 0..<n {
            let m = o[(s - i + 2 * n) % n]
            p.points[i].p = (o[i].p + m.p * Self.flip) / 2
            p.points[i].hIn = (o[i].hIn + m.hOut * Self.flip) / 2
            p.points[i].hOut = (o[i].hOut + m.hIn * Self.flip) / 2
        }
        p.symmetric = true; p.board += c
        guard isSymmetric(p) else { return false }
        pieces[k] = p
        if let l = p.link, let m = pieceIndex(l) { pieces[m].symmetric = true; pieces[m].board -= c }
        syncLink(from: id)
        return true
    }

    /// Changes several points of one piece at once
    private mutating func edit(_ k: Int, _ idx: [Int], _ f: (inout PatternPoint, Int) -> Void) {
        let mates = idx.map { partner(pieces[k], $0) }
        for i in idx { f(&pieces[k].points[i], i) }
        for (j, i) in idx.enumerated() {
            guard let m = mates[j] else { continue }
            let s = pieces[k].points[i]
            if m == i {
                pieces[k].points[i].p.x = 0
            } else if !idx.contains(m) {
                pieces[k].points[m].p = s.p * Self.flip
                pieces[k].points[m].hIn = s.hOut * Self.flip
                pieces[k].points[m].hOut = s.hIn * Self.flip
            }
        }
        syncLink(from: pieces[k].id)
    }

    public mutating func movePoint(_ id: Int, to q: Vec2) {
        guard let l = locate(edge: id) else { return }
        edit(l.piece, [l.index]) { p, _ in p.p = q }
    }
    /// Moves a handle. If the point was smooth, the opposite handle is kept aligned.
    public mutating func moveHandle(_ id: Int, out: Bool, to h: Vec2) {
        guard let l = locate(edge: id) else { return }
        let onAxis = partner(pieces[l.piece], l.index) == l.index
        edit(l.piece, [l.index]) { p, _ in
            let mine = out ? p.hOut : p.hIn, other = out ? p.hIn : p.hOut
            let lm = simd_length(mine), lo = simd_length(other), ln = simd_length(h)
            let smooth = lm > 0 && lo > 0 && simd_dot(mine, other) / (lm * lo) < -0.999
            var o = other
            if onAxis && lo > 0 { o = h * Self.flip } else if smooth && ln > 0 { o = h * (-lo / ln) }
            if out { p.hOut = h; p.hIn = o } else { p.hIn = h; p.hOut = o }
        }
    }
    public mutating func setAllowance(_ id: Int, _ w: Double) {
        var ids = [id]
        if let o = ownMirror(id) { ids.append(o) }
        for e in ids { if let l = locate(edge: e) { pieces[l.piece].points[l.index].allowance = w; syncLink(from: pieces[l.piece].id) } }
    }

    private mutating func setHandles(_ id: Int, _ a: Vec2, _ b: Vec2) {
        guard let l = locate(edge: id) else { return }
        let n = pieces[l.piece].points.count
        pieces[l.piece].points[l.index].hOut = a
        pieces[l.piece].points[(l.index + 1) % n].hIn = b
    }
    public mutating func toggleCurve(_ id: Int) {
        guard let l = locate(edge: id) else { return }
        let p = pieces[l.piece], c = p.edge(l.index), m = ownMirror(id)
        var a = Vec2.zero, b = Vec2.zero
        if !p.edgeIsCurve(l.index) {
            let e = c.d - c.a, nrm = Vec2(-e.y, e.x) * 0.12
            a = e / 3 + nrm; b = -e / 3 + nrm
        }
        setHandles(id, a, b)
        if let m, m != id { setHandles(m, b * Self.flip, a * Self.flip) }
        syncLink(from: p.id)
    }
    /// Changes the length while keeping the start point, direction and shape. A symmetric edge across the center line grows both ways.
    public mutating func setEdgeLength(_ id: Int, _ len: Double) {
        guard let l = locate(edge: id), len > 0.1 else { return }
        let p = pieces[l.piece], c = p.edge(l.index), f = len / max(c.length, 1e-6), j = (l.index + 1) % p.points.count
        if ownMirror(id) == id {
            let mid = (c.a + c.d) / 2
            edit(l.piece, [j]) { q, _ in q.p = mid + (c.d - mid) * f; q.hIn *= f }
        } else {
            edit(l.piece, [l.index, j]) { q, i in if i == j { q.p = c.a + (c.d - c.a) * f; q.hIn *= f } else { q.hOut *= f } }
        }
    }
    /// Adds a point to an edge. An edge across the center line gets one on each side (or a single center point when close to it).
    public mutating func split(_ id: Int, t: Double) {
        guard let l = locate(edge: id) else { return }
        guard ownMirror(id) == id else { splitEdge(id, t: t); return }
        let c = pieces[l.piece].edge(l.index)
        var r = Cubic(c.split(t).0).length / max(c.length, 1e-9)
        if abs(r - 0.5) < 0.06 { splitEdge(id, t: c.parameter(atLengthRatio: 0.5)); return }
        r = min(r, 1 - r)
        splitEdge(id, t: c.parameter(atLengthRatio: r))
        guard let m = locate(edge: id) else { return }
        let second = pieces[m.piece].points[(m.index + 1) % pieces[m.piece].points.count].id
        let d = pieces[m.piece].edge((m.index + 1) % pieces[m.piece].points.count)
        splitEdge(second, t: d.parameter(atLengthRatio: (1 - 2 * r) / (1 - r)))
    }
    /// Sews two edges together, and their mirrored counterparts if any. Returns the number of seams made.
    @discardableResult
    public mutating func sew(_ a: Int, _ b: Int, reversed: Bool) -> Int {
        guard a != b else { return 0 }
        func flips(_ e: Int) -> Bool { locate(edge: e).map { pieces[$0.piece].link == nil } ?? true }
        var add = [(a, b, reversed)]
        if let ma = mirrorEdge(a), let mb = mirrorEdge(b), Set([ma, mb]) != Set([a, b]), ma != mb, Set([ma, mb]).isDisjoint(with: [a, b]) {
            add.append((ma, mb, flips(a) == flips(b) ? reversed : !reversed))
        }
        for s in add { seams.removeAll { [s.0, s.1].contains($0.a) || [s.0, s.1].contains($0.b) } }
        for s in add { seams.append(Seam(id: newID(), a: s.0, b: s.1, reversed: s.2)) }
        return add.count
    }
    public mutating func unsew(_ edge: Int) {
        let es = [edge, mirrorEdge(edge) ?? edge]
        seams.removeAll { es.contains($0.a) || es.contains($0.b) }
    }
    public mutating func flipSeam(_ edge: Int) {
        let es = [edge, mirrorEdge(edge) ?? edge]
        for i in seams.indices where es.contains(seams[i].a) || es.contains(seams[i].b) { seams[i].reversed.toggle() }
    }
    /// Where a new piece starts: on the back if something already covers the front, so pieces don't land on top of each other
    private var freeSlot: Slot { pieces.contains { $0.arrangement.slot == .front } && !pieces.contains { $0.arrangement.slot == .back } ? .back : .front }
    /// Copies a piece as an independent one, without its seams. A copied front becomes the back if there is none yet.
    public mutating func duplicate(_ id: Int) -> Int? {
        guard let k = pieceIndex(id) else { return nil }
        let p = pieces[k]; var a = p.arrangement
        if a.slot == .front { a.slot = freeSlot }
        return addPiece(name: p.name + " copy", p.points.map { ($0.p, $0.hIn, $0.hOut) }, board: p.board + Vec2(p.bounds.max.x - p.bounds.min.x + 6, 0),
                        symmetric: p.symmetric, fabric: p.fabric, arrangement: a, allowance: p.points.map(\.allowance))
    }
    /// Makes a piece from a polygon drawn in board coordinates. The origin is the center of its top edge.
    public mutating func addPolygon(_ q: [Vec2], name: String) -> Int {
        var lo = q[0], hi = q[0]; for p in q { lo = simd_min(lo, p); hi = simd_max(hi, p) }
        let o = Vec2((lo.x + hi.x) / 2, hi.y)
        let ccw = signedArea(q) >= 0 ? q : q.reversed()
        return addPiece(name: name, ccw.map { ($0 - o, .zero, .zero) }, board: o, arrangement: Arrangement(freeSlot, dist: 4))
    }
}
