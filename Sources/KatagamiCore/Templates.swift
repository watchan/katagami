// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 watchan

import Foundation
import simd

/// Basic, sewable patterns generated from body measurements
public enum Templates {
    private static func P(_ x: Double, _ y: Double, _ i: Vec2 = .zero, _ o: Vec2 = .zero) -> (Vec2, Vec2, Vec2) { (Vec2(x, y), i, o) }

    /// Point IDs of a piece, in outline order
    private static func ids(_ d: Document, _ piece: Int) -> [Int] { d.pieces[d.pieceIndex(piece)!].points.map(\.id) }

    public static func tshirt(_ d: inout Document, ease: Double = 10, board: Vec2 = .zero, fabric: Int = 0) {
        let s = d.body, NB = s.neckBaseY, k = NB / 134
        let w = (s.bust + ease) / 4
        let kid = s.child == true, fr = kid ? 0.83 : 0.92
        var nw = s.neckR + 1.9, fd = NB * 0.058, bd = 2.0 * k
        // A child's head is large for the neck: widen the neckline until the finished band, stretched by 55 %, passes over it
        if kid {
            func line() -> Double { Cubic(Vec2(nw, 0), Vec2(nw * 0.88, -fd * 1.33), Vec2(-nw * 0.88, -fd * 1.33), Vec2(-nw, 0)).length + 2 * Cubic(Vec2(nw, 0), Vec2(nw * 0.85, -bd * 0.9), Vec2(nw * 0.55, -bd), Vec2(0, -bd)).length }
            while line() * fr * 1.55 < s.headGirth { nw += 0.05; fd += 0.03 }
        }
        let sh = max(s.shoulder / 2 + 0.6, nw + (kid ? 4 : 5))
        let drop = (sh - nw) * 0.36, uy = -(NB * 0.155 + 2), len = NB * 0.46
        let hemA = 2.5
        let depth = -uy - drop, inw = w - sh
        func armUp(_ m: Double) -> (Vec2, Vec2) { (Vec2(-m * max(inw + 1, 2.5), 0), Vec2(-m * (inw > 2 ? 0.6 : 1.4), -depth * 0.52)) }
        let r = armUp(1), l = armUp(-1)

        let front = d.addPiece(name: "Front", [
            P(-w, -len), P(w, -len), P(w, uy, .zero, r.0), P(sh, -drop, r.1),
            P(nw, 0, .zero, Vec2(-nw * 0.12, -fd * 1.33)), P(-nw, 0, Vec2(nw * 0.12, -fd * 1.33)),
            P(-sh, -drop, .zero, l.1), P(-w, uy, l.0),
        ], board: board, symmetric: true, fabric: fabric, arrangement: Arrangement(.front), allowance: [hemA, 1, 1, 1, 0.7, 1, 1, 1])
        let back = d.addPiece(name: "Back", [
            P(-w, -len), P(w, -len), P(w, uy, .zero, r.0), P(sh, -drop, r.1),
            P(nw, 0, .zero, Vec2(-nw * 0.15, -bd * 0.9)), P(0, -bd, Vec2(nw * 0.55, 0), Vec2(-nw * 0.55, 0)), P(-nw, 0, Vec2(nw * 0.15, -bd * 0.9)),
            P(-sh, -drop, .zero, l.1), P(-w, uy, l.0),
        ], board: board + Vec2(2 * w + 8, 0), symmetric: true, fabric: fabric, arrangement: Arrangement(.back), allowance: [hemA, 1, 1, 1, 0.7, 0.7, 1, 1, 1])
        let f = ids(d, front), b = ids(d, back)

        // Choose the sleeve width so the sleeve cap matches the armhole
        let target = (d.edgeLength(f[2]) + d.edgeLength(b[2])) / 2 * 1.01
        let cap = depth * 0.62
        var lo = 4.0, hi = 40.0
        func capCurve(_ h: Double) -> Cubic { Cubic(Vec2(h, -cap), Vec2(h * 0.62, -cap), Vec2(h * 0.52, 0), Vec2(0, 0)) }
        for _ in 0..<40 { let m = (lo + hi) / 2; if capCurve(m).length < target { lo = m } else { hi = m } }
        let h = lo, sl = cap + 9 * k, cuff = h * 0.93
        let sleeve = d.addPiece(name: "Left Sleeve", [
            P(-cuff, -sl), P(cuff, -sl), P(h, -cap, .zero, Vec2(-h * 0.38, 0)), P(0, 0, Vec2(h * 0.52, 0), Vec2(-h * 0.52, 0)), P(-h, -cap, Vec2(h * 0.38, 0)),
        ], board: board + Vec2(0, -len - 12 * k - 4), symmetric: true, fabric: fabric, arrangement: Arrangement(.leftArm, dy: -4 * k), allowance: [hemA, 1, 1, 1, 1])
        let right = d.addMirror(of: sleeve, name: "Right Sleeve", board: board + Vec2(2 * w + 8, -len - 12 * k - 4), slot: .rightArm)!
        let sL = ids(d, sleeve), sR = ids(d, right)

        // Neckband: slightly shorter than the neckline so it pulls in
        let hf = d.edgeLength(f[4]) / 2 * fr, hb = d.edgeLength(b[4]) * fr, bh = 1.8
        let band = d.addPiece(name: "Neckband (fold along top)", [
            P(-hf - hb, 0), P(-hf, 0), P(hf, 0), P(hf + hb, 0), P(hf + hb, bh), P(-hf - hb, bh),
        ], board: board + Vec2(w + 4, 8), symmetric: true, fabric: fabric, arrangement: Arrangement(.neck, dy: 0.5), allowance: [0.7, 0.7, 0.7, 1, bh + 0.7, 1])
        let n = ids(d, band)
        func sew(_ a: Int, _ b: Int, _ rev: Bool = true) { d.seams.append(Seam(id: d.newID(), a: a, b: b, reversed: rev)) }
        sew(f[3], b[6]); sew(f[5], b[3]); sew(f[1], b[8]); sew(f[7], b[1])
        sew(sL[2], b[7]); sew(sL[3], f[2]); sew(sL[1], sL[4])
        sew(sR[2], b[2], false); sew(sR[3], f[6], false); sew(sR[1], sR[4])
        sew(n[1], f[4]); sew(n[2], b[5]); sew(n[0], b[4]); sew(n[3], n[5])
    }

    public static func skirt(_ d: inout Document, length: Double? = nil, board: Vec2 = .zero, fabric: Int = 1) {
        let s = d.body, k = s.neckBaseY / 134
        let len = length ?? s.waistY * 0.56, hipD = s.waistY - s.hipY
        let hw = (s.hip + 6) / 4, waist = (s.waist + 1.5) / 2          // finished waist of one panel
        let dart = max(0.8, (hw * 2 - waist) / 6), ww = waist / 2 + dart
        let flare = hw + (len - hipD) * 0.13, up = 0.8 * k
        func wy(_ x: Double) -> Double { up * pow(abs(x) / ww, 2) }
        func panel(_ name: String, _ dl: Double, _ at: Vec2, _ slot: Slot) -> [Int] {
            let c = ww * 0.5, o = c + dart / 2, i = c - dart / 2
            let id = d.addPiece(name: name, [
                P(-flare, -len + 0.8), P(flare, -len + 0.8), P(hw, -hipD, .zero, Vec2(0, hipD * 0.35)), P(ww, up, Vec2(0.5, -hipD * 0.3)),
                P(o, wy(o)), P(c, -dl), P(i, wy(i)), P(-i, wy(i)), P(-c, -dl), P(-o, wy(o)),
                P(-ww, up, .zero, Vec2(-0.5, -hipD * 0.3)), P(-hw, -hipD, Vec2(0, hipD * 0.35)),
            ], board: at, symmetric: true, fabric: fabric, arrangement: Arrangement(slot), allowance: [3, 1.5, 1.5, 1, 1, 1, 1, 1, 1, 1, 1.5, 1.5])
            return ids(d, id)
        }
        let f = panel("Skirt Front", 9 * k, board, .skirtFront)
        let b = panel("Skirt Back", 12 * k, board + Vec2(flare * 2 + 8, 0), .skirtBack)
        let parts = [b[9], b[6], b[3], f[9], f[6], f[3]]
        let L = parts.map { d.edgeLength($0) * 0.98 }, total = L.reduce(0, +), bh = 3.0 * k
        var x = -total / 2, pts: [(Vec2, Vec2, Vec2)] = [P(x, 0)]
        for l in L { x += l; pts.append(P(x, 0)) }
        pts += [P(total / 2, bh), P(-total / 2, bh)]
        let band = d.addPiece(name: "Waistband (fold along top, open at left side, interface)", pts, board: board + Vec2(flare + 4, 8), fabric: 5,
                              arrangement: Arrangement(.waist, dy: 0.6, turn: -90), allowance: [1, 1, 1, 1, 1, 1, 1.5, bh + 1, 1.5])
        let n = ids(d, band)
        func sew(_ a: Int, _ b: Int) { d.seams.append(Seam(id: d.newID(), a: a, b: b)) }
        sew(f[1], b[11]); sew(f[2], b[10]); sew(f[10], b[2]); sew(f[11], b[1])
        for q in [f, b] { sew(q[4], q[5]); sew(q[7], q[8]) }
        for (i, e) in parts.enumerated() { sew(n[i], e) }
        sew(n[6], n[8])
    }

    /// Pull-on shorts with a ribbed waistband that holds an elastic
    public static func shorts(_ d: inout Document, ease: Double = 11, length: Double? = nil, board: Vec2 = .zero, fabric: Int = 1, rib: Int = 0) {
        let s = d.body
        let w = (s.hip + ease) / 4, D = s.waistY - s.crotchY + 2.2 * s.neckBaseY / 89, bh = 2.4 * s.neckBaseY / 89
        let L = D + (length ?? (s.crotchY - s.kneeY) * 0.78), fe = w * 0.22, be = w * 0.42, up = w * 0.13, hemA = 2.5
        func inseam(_ e: Double, _ y: Double) -> Cubic { Cubic(Vec2(-e, y), Vec2(-e * 0.62, y - (L - D) * 0.35), Vec2(-e + e * 0.5, -L + (L - D) * 0.3), Vec2(-e * 0.5, -L)) }
        // Lower the back crotch point until both inside leg seams are equally long
        let target = inseam(fe, -D).length; var lo = -L + 1, hi = -D + 1
        for _ in 0..<40 { let m = (lo + hi) / 2; if inseam(be, m).length > target { hi = m } else { lo = m } }
        func panel(_ name: String, _ e: Double, _ y: Double, _ rise: Double, _ lean: Double, _ at: Vec2, _ slot: Slot) -> Int {
            let i = inseam(e, y)
            return d.addPiece(name: name, [
                P(-e * 0.5, -L, i.c - i.d), P(w, -L), P(w, 0), P(lean, rise, .zero, Vec2((0 - lean) * 0.7, (y - rise) * 0.62)), P(-e, y, Vec2(e * 0.85, 0.2), i.b - i.a),
            ], board: at, fabric: fabric, arrangement: Arrangement(slot, dist: 0.5), allowance: [hemA, 1, 1, 1, 1])
        }
        let fl = panel("Shorts Front Left", fe, -D, 0, 0.5, board + Vec2(fe + 2, 0), .skirtFront)
        let fR = d.addMirror(of: fl, name: "Shorts Front Right", board: board + Vec2(-fe - 2, 0), slot: .skirtFront)!
        let bx = 2 * w + fe + be + 12
        let br = panel("Shorts Back Right", be, (lo + hi) / 2, up, w * 0.13, board + Vec2(bx + be + 2, 0), .skirtBack)
        let bl = d.addMirror(of: br, name: "Shorts Back Left", board: board + Vec2(bx - be - 2, 0), slot: .skirtBack)!
        let FL = ids(d, fl), FR = ids(d, fR), BR = ids(d, br), BL = ids(d, bl)
        // Around the waist from the center back: back right, front right, front left, back left
        let parts = [BR[2], FR[2], FL[2], BL[2]], len = parts.map { d.edgeLength($0) }, total = s.waist * 0.94, g = total / len.reduce(0, +)
        var x = -total / 2, pts = [P(x, 0)]
        for l in len { x += l * g; pts.append(P(x, 0)) }
        pts[0].0.x = -total / 2; pts[4].0.x = total / 2; pts[2].0.x = 0
        pts += [P(total / 2, bh), P(-total / 2, bh)]
        let band = d.addPiece(name: "Shorts Waistband (rib, fold along top, elastic inside)", pts, board: board + Vec2(bx / 2, up + bh + 6), symmetric: true, fabric: rib,
                              arrangement: Arrangement(.waist, dy: 0.5, dist: 0.5), allowance: [1, 1, 1, 1, 1, bh + 1, 1])
        let n = ids(d, band)
        func sew(_ a: Int, _ b: Int, _ rev: Bool) { d.seams.append(Seam(id: d.newID(), a: a, b: b, reversed: rev)) }
        sew(FL[1], BL[1], false); sew(FR[1], BR[1], false); sew(FL[4], BL[4], false); sew(FR[4], BR[4], false)
        sew(FL[3], FR[3], false); sew(BL[3], BR[3], false)
        sew(n[0], parts[0], true); sew(n[1], parts[1], false); sew(n[2], parts[2], true); sew(n[3], parts[3], false)
        sew(n[4], n[6], true)
    }

    /// T-shirt and shorts for a child
    public static func childSet(_ body: BodySpec) -> Document {
        var d = Document(); d.body = body
        d.fabrics[0].color = [0.93, 0.91, 0.86]
        tshirt(&d, ease: 12)
        for i in d.pieces.indices where [.front, .back].contains(d.pieces[i].arrangement.slot) { d.pieces[i].arrangement.dist = 5 }
        addShorts(&d)
        return d
    }

    /// A T-shirt to wear under whatever is already in the document
    public static func addTshirt(_ d: inout Document, color: SIMD3<Double>) {
        var t = Document(); t.body = d.body; tshirt(&t, ease: 6)
        let shift = d.nextID, base = d.fabrics.count; t.fabrics[0].color = color; d.fabrics.append(t.fabrics[0])
        for var p in t.pieces { p.id += shift; p.link = p.link.map { $0 + shift }; for i in p.points.indices { p.points[i].id += shift }; p.fabric = base; p.board.x -= 200; d.pieces.append(p) }
        for var s in t.seams { s.id += shift; s.a += shift; s.b += shift; d.seams.append(s) }
        d.nextID += t.nextID
    }
    /// Elastic-waist shorts to go with whatever is already in the document
    public static func addShorts(_ d: inout Document) {
        let body = d.body
        let rib = d.fabrics.count; var r = d.fabrics[0]; r.name = "Rib Knit with Elastic"; r.stretch = 6e5; r.shear = 2e5; r.bend = 60; r.color = [0.20, 0.27, 0.38]; d.fabrics.append(r)
        let twill = d.fabrics.count; d.fabrics.append(Fabric("Cotton Twill", density: 210, stretch: 9e5, shear: 1.6e5, bend: 130, color: [0.20, 0.27, 0.38], surface: Surface(.twill, yarn: 0.6, relief: 0.5, shine: 0.08, fuzz: 0.15, slub: 0.3)))
        shorts(&d, board: Vec2(body.bust * 1.2 + 24, 0), fabric: twill, rib: rib)
    }

    public static func document(_ body: BodySpec, shirt: Bool, skirt sk: Bool) -> Document {
        var d = Document(); d.body = body
        if shirt { tshirt(&d) }
        // When layering, the garment worn on top starts further out
        if shirt && sk { for i in d.pieces.indices where [.front, .back].contains(d.pieces[i].arrangement.slot) { d.pieces[i].arrangement.dist = 5 } }
        if sk { skirt(&d, board: shirt ? Vec2(body.bust * 1.35 + 20, 0) : .zero) }
        return d
    }
}
