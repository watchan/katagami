// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 watchan

import Foundation
import simd

/// 編集操作。左右対称の相手と、左右連動の型紙へも同時に反映する。
extension Document {
    static let flip = Vec2(-1, 1)

    /// 対称の相手の点番号。中心線上の点なら自分自身。
    public func partner(_ p: Piece, _ i: Int) -> Int? {
        guard p.symmetric else { return nil }
        return p.points.indices.first { simd_distance(p.points[$0].p, p.points[i].p * Self.flip) < 0.01 }
    }
    public func isSymmetric(_ p: Piece) -> Bool { p.symmetric && p.points.indices.allSatisfy { partner(p, $0) != nil } }

    /// 同じ型紙のいくつかの点をまとめて変える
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
    /// ハンドルを動かす。なめらかにつながっていた点は、反対側の向きもそろえる。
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
    /// 始点を固定し、向きと形を保って長さを変える。中心線をまたぐ対称な辺は両側へ伸ばす。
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
    /// 辺に点を足す。中心線をまたぐ辺では左右に 1 点ずつ (中央付近なら中央に 1 点)。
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
    /// 2 辺を縫い合わせる。左右対称・左右連動の相手があれば反対側も縫う。戻り値は縫った本数。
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
    /// 型紙台の座標で描いた多角形から型紙を作る。上端の中央を原点にする。
    public mutating func addPolygon(_ q: [Vec2], name: String) -> Int {
        var lo = q[0], hi = q[0]; for p in q { lo = simd_min(lo, p); hi = simd_max(hi, p) }
        let o = Vec2((lo.x + hi.x) / 2, hi.y)
        let ccw = signedArea(q) >= 0 ? q : q.reversed()
        return addPiece(name: name, ccw.map { ($0 - o, .zero, .zero) }, board: o, arrangement: Arrangement(.front, dist: 4))
    }
}
