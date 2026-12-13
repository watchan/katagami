// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 watchan

import Foundation
import simd

public typealias Vec2 = SIMD2<Double>

/// Outline point, in cm. `hIn`/`hOut` are relative to the point; the edge is straight when both are zero.
/// Edge i runs from point i to point i+1 and is identified by the ID of its start point.
public struct PatternPoint: Codable, Identifiable, Equatable {
    public var id: Int
    public var p: Vec2
    public var hIn: Vec2 = .zero
    public var hOut: Vec2 = .zero
    /// Seam allowance (cm) of the edge starting at this point
    public var allowance: Double = 1.0
    public init(id: Int, p: Vec2, hIn: Vec2 = .zero, hOut: Vec2 = .zero, allowance: Double = 1.0) {
        self.id = id; self.p = p; self.hIn = hIn; self.hOut = hOut; self.allowance = allowance
    }
}

/// Where a piece is placed around the body before draping
public enum Slot: String, Codable, CaseIterable, Identifiable {
    case front, back, leftArm, rightArm, neck, skirtFront, skirtBack, waist, leftLeg, rightLeg
    public var id: String { rawValue }
    public var label: String {
        switch self {
        case .front: "Torso Front"; case .back: "Torso Back"
        case .leftArm: "Around Left Arm"; case .rightArm: "Around Right Arm"
        case .neck: "Around Neck"; case .waist: "Around Waist"
        case .skirtFront: "Hip Front"; case .skirtBack: "Hip Back"
        case .leftLeg: "Around Left Leg"; case .rightLeg: "Around Right Leg"
        }
    }
}

public struct Arrangement: Codable, Equatable {
    public var slot: Slot
    public var dx = 0.0      // sideways offset (cm)
    public var dy = 0.0      // vertical offset (cm)
    public var dist = 0.0    // extra distance from the body (cm)
    public var turn = 0.0    // rotation around the axis (degrees)
    /// Order in which pieces are worn: 1 (or nil) is next to the body, higher numbers go over lower ones
    public var layer: Int?
    /// Moved freely from that position, as by dragging it in 3D (cm)
    public var shift: V3?
    public var place: Placement?   // exact position; overrides everything above
    public init(_ slot: Slot, dx: Double = 0, dy: Double = 0, dist: Double = 0, turn: Double = 0) {
        self.slot = slot; self.dx = dx; self.dy = dy; self.dist = dist; self.turn = turn
    }
}

public struct Piece: Codable, Identifiable, Equatable {
    public var id: Int
    public var name: String
    public var points: [PatternPoint]
    /// Position on the pattern board. `points` are in piece-local coordinates (y up).
    public var board: Vec2 = .zero
    /// Edit symmetrically about the center line x=0
    public var symmetric = false
    /// Linked piece that mirrors this one
    public var link: Int? = nil
    public var fabric = 0
    public var arrangement: Arrangement
    /// How many to cut; nil means one
    public var copies: Int? = nil
    public init(id: Int, name: String, points: [PatternPoint], board: Vec2 = .zero, symmetric: Bool = false,
                link: Int? = nil, fabric: Int = 0, arrangement: Arrangement) {
        self.id = id; self.name = name; self.points = points; self.board = board
        self.symmetric = symmetric; self.link = link; self.fabric = fabric; self.arrangement = arrangement
    }
    public func edge(_ i: Int) -> Cubic {
        let a = points[i], b = points[(i + 1) % points.count]
        return Cubic(a.p, a.p + a.hOut, b.p + b.hIn, b.p)
    }
    public func edgeIsCurve(_ i: Int) -> Bool {
        points[i].hOut != .zero || points[(i + 1) % points.count].hIn != .zero
    }
    public var bounds: (min: Vec2, max: Vec2) {
        var lo = Vec2(repeating: .infinity), hi = Vec2(repeating: -.infinity)
        for i in points.indices { for q in edge(i).flatten(12) { lo = simd_min(lo, q); hi = simd_max(hi, q) } }
        return (lo, hi)
    }
}

public struct Seam: Codable, Identifiable, Equatable {
    public var id: Int
    public var a: Int          // edge ID
    public var b: Int
    /// true: the start of a meets the end of b
    public var reversed = true
    public init(id: Int, a: Int, b: Int, reversed: Bool = true) { self.id = id; self.a = a; self.b = b; self.reversed = reversed }
}

/// How the surface of a fabric is constructed. Only affects rendering.
public enum Weave: String, Codable, CaseIterable, Identifiable {
    case knit, plain, twill, satin, brushed, leather
    public var id: String { rawValue }
    public var label: String {
        switch self {
        case .knit: "Knit"; case .plain: "Plain Weave"; case .twill: "Twill"
        case .satin: "Satin"; case .brushed: "Brushed"; case .leather: "Leather Grain"
        }
    }
    var index: Int { Self.allCases.firstIndex(of: self)! }
}

/// Look of a fabric. Yarn sizes are somewhat larger than life so the texture reads on screen.
public struct Surface: Codable, Equatable {
    public var weave = Weave.plain
    public var yarn = 0.6       // size of one repeat, mm
    public var relief = 0.5     // depth of the texture, 0...1
    public var shine = 0.1      // 0...1
    public var fuzz = 0.2       // soft glow at grazing angles, 0...1
    public var slub = 0.2       // uneven yarn and color, 0...1
    public init(_ weave: Weave = .plain, yarn: Double = 0.6, relief: Double = 0.5, shine: Double = 0.1, fuzz: Double = 0.2, slub: Double = 0.2) {
        self.weave = weave; self.yarn = yarn; self.relief = relief; self.shine = shine; self.fuzz = fuzz; self.slub = slub
    }
}

public struct Fabric: Codable, Equatable {
    public var name: String
    public var density: Double      // g/m²
    public var stretch: Double      // stretch stiffness along warp and weft, dyn/cm
    public var shear: Double        // stiffness on the bias, dyn/cm
    public var bend: Double         // bending stiffness, dyn·cm
    public var color: SIMD3<Double>
    public var surface: Surface
    public init(_ name: String, density: Double, stretch: Double, shear: Double, bend: Double, color: SIMD3<Double>, surface: Surface = Surface()) {
        self.name = name; self.density = density; self.stretch = stretch; self.shear = shear; self.bend = bend; self.color = color; self.surface = surface
    }
    /// Whether two fabrics drape the same, whatever they look like
    public func drapesLike(_ o: Fabric) -> Bool { density == o.density && stretch == o.stretch && shear == o.shear && bend == o.bend }
    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        name = try c.decode(String.self, forKey: .name)
        density = try c.decode(Double.self, forKey: .density)
        stretch = try c.decode(Double.self, forKey: .stretch)
        shear = try c.decode(Double.self, forKey: .shear)
        bend = try c.decode(Double.self, forKey: .bend)
        color = try c.decode(SIMD3<Double>.self, forKey: .color)
        // Files saved before surfaces existed: borrow the look of the preset with the same mechanics
        let key = [density, stretch, bend]
        surface = try c.decodeIfPresent(Surface.self, forKey: .surface)
            ?? Self.presets.first { key == [$0.density, $0.stretch, $0.bend] }?.surface ?? Surface()
    }
    public static let presets: [Fabric] = [
        Fabric("Jersey Knit", density: 160, stretch: 6e4, shear: 3e4, bend: 15, color: [0.90, 0.89, 0.85], surface: Surface(.knit, yarn: 1.3, relief: 0.6, shine: 0.04, fuzz: 0.35, slub: 0.25)),
        Fabric("Cotton Broadcloth", density: 120, stretch: 8e5, shear: 1.2e5, bend: 60, color: [0.47, 0.62, 0.74], surface: Surface(.plain, yarn: 0.5, relief: 0.4, shine: 0.12, fuzz: 0.12, slub: 0.15)),
        Fabric("Wool", density: 260, stretch: 5e5, shear: 8e4, bend: 120, color: [0.42, 0.30, 0.30], surface: Surface(.brushed, yarn: 1.2, relief: 0.7, shine: 0.02, fuzz: 0.9, slub: 0.7)),
        Fabric("Denim", density: 400, stretch: 1.5e6, shear: 4e5, bend: 600, color: [0.22, 0.31, 0.46], surface: Surface(.twill, yarn: 0.7, relief: 0.8, shine: 0.06, fuzz: 0.1, slub: 0.8)),
        Fabric("Satin", density: 110, stretch: 6e5, shear: 4e4, bend: 8, color: [0.70, 0.40, 0.45], surface: Surface(.satin, yarn: 0.35, relief: 0.2, shine: 0.9, fuzz: 0.1, slub: 0.08)),
        Fabric("Interfaced Cotton", density: 200, stretch: 4e6, shear: 2e6, bend: 900, color: [0.40, 0.54, 0.66], surface: Surface(.plain, yarn: 0.5, relief: 0.4, shine: 0.12, fuzz: 0.12, slub: 0.15)),
        Fabric("Linen", density: 180, stretch: 1.2e6, shear: 1e5, bend: 150, color: [0.78, 0.71, 0.58], surface: Surface(.plain, yarn: 0.9, relief: 0.8, shine: 0.1, fuzz: 0.1, slub: 0.9)),
        Fabric("Leather", density: 550, stretch: 2.4e6, shear: 1.6e6, bend: 1200, color: [0.40, 0.23, 0.14], surface: Surface(.leather, yarn: 2.2, relief: 0.6, shine: 0.45, fuzz: 0.0, slub: 0.4)),
    ]
}

public struct BodySpec: Codable, Equatable {
    public var name: String
    public var height, bust, waist, hip, shoulder, arm, head: Double   // cm
    public var bustShape: Double   // 0...1
    /// A child: the mannequin stands with its feet apart and has no visible joints
    public var child: Bool?
    public init(_ name: String, height: Double, bust: Double, waist: Double, hip: Double, shoulder: Double, arm: Double, head: Double, bustShape: Double) {
        self.name = name; self.height = height; self.bust = bust; self.waist = waist; self.hip = hip
        self.shoulder = shoulder; self.arm = arm; self.head = head; self.bustShape = bustShape
    }
    public static let presets: [BodySpec] = [
        BodySpec("Women M", height: 158, bust: 83, waist: 66, hip: 91, shoulder: 38, arm: 52, head: 21.5, bustShape: 1),
        BodySpec("Men M", height: 171, bust: 92, waist: 78, hip: 93, shoulder: 43, arm: 57, head: 23, bustShape: 0),
    ] + children
    /// Typical measurements for Japanese children's sizes, named by height
    public static let children: [BodySpec] = [
        (90, 50, 47, 52, 24.0, 27, 17.6), (100, 54, 50, 56, 26, 31, 18.1), (110, 57, 52, 60, 28, 35, 18.5), (120, 60, 54, 64, 30, 38.5, 19.2), (130, 64, 56, 68, 32, 42, 20), (140, 68, 58, 73, 34.5, 45.5, 20.6),
    ].map { (h: Double, b: Double, w: Double, p: Double, s: Double, a: Double, d: Double) in
        var c = BodySpec("Child \(Int(h))", height: h, bust: b, waist: w, hip: p, shoulder: s, arm: a, head: d, bustShape: 0); c.child = true; return c
    }
    public var neckBaseY: Double { height - head * 1.12 }
    public var shoulderY: Double { neckBaseY * 0.952 }
    public var bustY: Double { neckBaseY * 0.843 }
    public var waistY: Double { neckBaseY * 0.731 }
    public var hipY: Double { neckBaseY * 0.584 }
    public var crotchY: Double { neckBaseY * 0.533 }
    public var kneeY: Double { neckBaseY * 0.30 }
    /// Girth of the head, which a pull-over neckline has to stretch over
    public var headGirth: Double { head * 2.78 }
    /// Radius at the base of the neck
    public var neckR: Double { 1.9 + bust * 0.041 }
}

public struct Document: Codable, Equatable {
    public var nextID = 1
    public var pieces: [Piece] = []
    public var seams: [Seam] = []
    public var fabrics: [Fabric] = Fabric.presets
    public var body = BodySpec.presets[0]
    /// When set, the pieces are fitted on this sofa instead of a body
    public var sofa: SofaSpec?
    /// Edges held in place on the form, as with hook-and-loop tape
    public var fixedEdges: [Int]?
    public init() {}

    public mutating func newID() -> Int { defer { nextID += 1 }; return nextID }
    public func pieceIndex(_ id: Int) -> Int? { pieces.firstIndex { $0.id == id } }
    public func locate(edge id: Int) -> (piece: Int, index: Int)? {
        for (k, p) in pieces.enumerated() { if let i = p.points.firstIndex(where: { $0.id == id }) { return (k, i) } }
        return nil
    }
    public func edgeLength(_ id: Int) -> Double {
        guard let l = locate(edge: id) else { return 0 }
        return pieces[l.piece].edge(l.index).length
    }

    public mutating func addPiece(name: String, _ pts: [(Vec2, Vec2, Vec2)], board: Vec2, symmetric: Bool = false,
                                  fabric: Int = 0, arrangement: Arrangement, allowance: [Double]? = nil) -> Int {
        let id = newID()
        var out: [PatternPoint] = []
        for (i, q) in pts.enumerated() {
            out.append(PatternPoint(id: newID(), p: q.0, hIn: q.1, hOut: q.2, allowance: allowance?[i] ?? 1))
        }
        pieces.append(Piece(id: id, name: name, points: out, board: board, symmetric: symmetric, fabric: fabric, arrangement: arrangement))
        return id
    }

    /// Edge on the opposite side of the garment. For a linked piece, the edge with the same index on its partner.
    public func mirrorEdge(_ id: Int) -> Int? {
        guard let l = locate(edge: id) else { return nil }
        let p = pieces[l.piece], n = p.points.count
        if let k = p.link, let m = pieceIndex(k) { return l.index < pieces[m].points.count ? pieces[m].points[l.index].id : nil }
        return ownMirror(id)
    }
    /// Mirrored edge within the same piece
    public func ownMirror(_ id: Int) -> Int? {
        guard let l = locate(edge: id), pieces[l.piece].symmetric else { return nil }
        let p = pieces[l.piece], n = p.points.count
        let f = Vec2(-1, 1), a = p.points[l.index].p * f, b = p.points[(l.index + 1) % n].p * f
        return (0..<n).first { simd_distance(p.points[$0].p, b) < 0.01 && simd_distance(p.points[($0 + 1) % n].p, a) < 0.01 }.map { p.points[$0].id }
            ?? (0..<n).first { simd_distance(p.points[$0].p, a) < 0.01 && simd_distance(p.points[($0 + 1) % n].p, b) < 0.01 }.map { p.points[$0].id }
    }
    /// Label number of each seam. Seams that mirror each other share a number.
    public func seamLabels() -> [Int] {
        var out = [Int](repeating: -1, count: seams.count), next = 0
        for i in seams.indices where out[i] < 0 {
            out[i] = next
            let a = mirrorEdge(seams[i].a), b = mirrorEdge(seams[i].b)
            // If only one side is symmetric (a waistband, say), pair the seams by that side alone
            if a != nil || b != nil, let j = seams.firstIndex(where: { s in
                func ok(_ x: Int, _ y: Int) -> Bool { (a == nil || a == x) && (b == nil || b == y) }
                return ok(s.a, s.b) || ok(s.b, s.a) }), out[j] < 0 { out[j] = next }
            next += 1
        }
        return out
    }

    /// Makes a linked, mirrored copy. The point order stays the same as the original.
    public mutating func addMirror(of id: Int, name: String, board: Vec2, slot: Slot) -> Int? {
        guard let k = pieceIndex(id), pieces[k].link == nil else { return nil }
        let nid = newID()
        var q = pieces[k]
        q.id = nid; q.name = name; q.board = board; q.link = id
        for i in q.points.indices { q.points[i].id = newID() }
        q.arrangement.slot = slot
        pieces[k].link = nid
        pieces.append(q)
        syncLink(from: id)
        return nid
    }
    /// Copies the mirrored outline to the linked piece
    public mutating func syncLink(from id: Int) {
        guard let k = pieceIndex(id), let l = pieces[k].link, let m = pieceIndex(l) else { return }
        let src = pieces[k]
        guard src.points.count == pieces[m].points.count else { return }
        let f = Vec2(-1, 1)
        for i in src.points.indices {
            let s = src.points[i]
            pieces[m].points[i] = PatternPoint(id: pieces[m].points[i].id, p: s.p * f, hIn: s.hIn * f, hOut: s.hOut * f, allowance: s.allowance)
        }
        pieces[m].fabric = src.fabric
    }

    /// Splits an edge at t (0...1, curve parameter). Edges sewn to it are split at the same length ratio so the seams survive.
    public mutating func splitEdge(_ id: Int, t: Double) {
        guard let l = locate(edge: id) else { return }
        let c = pieces[l.piece].edge(l.index)
        let total = c.length
        guard total > 0 else { return }
        var ratio = [id: Cubic(c.split(t).0).length / total]
        var queue = [id]
        // Follow seams, symmetry and links to collect every edge that must be split together
        while let e = queue.popLast() {
            let r = ratio[e]!
            func visit(_ o: Int, _ ro: Double) { if ratio[o] == nil { ratio[o] = ro; queue.append(o) } }
            for s in seams where s.a == e || s.b == e { visit(s.a == e ? s.b : s.a, s.reversed ? 1 - r : r) }
            if let o = ownMirror(e), o != e { visit(o, 1 - r) }
            if let q = locate(edge: e), let lk = pieces[q.piece].link, let m = pieceIndex(lk) { visit(pieces[m].points[q.index].id, r) }
        }
        var tail: [Int: Int] = [:]
        for (e, r) in ratio.sorted(by: { $0.key < $1.key }) {
            guard let q = locate(edge: e) else { continue }
            let cu = pieces[q.piece].edge(q.index)
            let curved = pieces[q.piece].edgeIsCurve(q.index)
            let (u, v) = cu.split(cu.parameter(atLengthRatio: r))
            let n = newID(); tail[e] = n
            let j = (q.index + 1) % pieces[q.piece].points.count
            var np = PatternPoint(id: n, p: u.d, allowance: pieces[q.piece].points[q.index].allowance)
            if curved {
                pieces[q.piece].points[q.index].hOut = u.b - u.a
                pieces[q.piece].points[j].hIn = v.c - v.d
                np.hIn = u.c - u.d; np.hOut = v.b - v.a
            }
            pieces[q.piece].points.insert(np, at: q.index + 1)
        }
        for s in seams {
            guard let ta = tail[s.a], let tb = tail[s.b] else { continue }
            if s.reversed {
                let k = seams.firstIndex { $0.id == s.id }!
                seams[k].b = tb
                seams.append(Seam(id: newID(), a: ta, b: s.b, reversed: true))
            } else {
                seams.append(Seam(id: newID(), a: ta, b: tb, reversed: false))
            }
        }
    }

    public mutating func deletePoint(_ id: Int) {
        guard let l = locate(edge: id), pieces[l.piece].points.count > 3 else { return }
        var victims = [(l.piece, l.index)]
        if let lk = pieces[l.piece].link, let m = pieceIndex(lk) { victims.append((m, l.index)) }
        for (p, i) in victims {
            let n = pieces[p].points.count
            let prev = pieces[p].points[(i + n - 1) % n].id, me = pieces[p].points[i].id
            seams.removeAll { [$0.a, $0.b].contains(me) || [$0.a, $0.b].contains(prev) }
            pieces[p].points.remove(at: i)
        }
    }
    public mutating func deletePiece(_ id: Int) {
        guard let k = pieceIndex(id) else { return }
        let ids = Set(pieces[k].points.map(\.id))
        seams.removeAll { ids.contains($0.a) || ids.contains($0.b) }
        if let l = pieces[k].link, let m = pieceIndex(l) { pieces[m].link = nil }
        pieces.removeAll { $0.id == id }
    }
}
