// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 watchan

import Foundation
import simd

public typealias V3 = SIMD3<Float>

@inline(__always) private func smin(_ a: Float, _ b: Float, _ k: Float) -> Float {
    let h = max(k - abs(a - b), 0) / k
    return min(a, b) - h * h * k * 0.25
}
/// Capsule with a different radius at each end
private struct Cone {
    var a: V3, b: V3, r1: Float, r2: Float
    private var ba: V3, l2: Float, rr: Float, a2: Float, il2: Float
    init(_ a: V3, _ b: V3, _ r1: Float, _ r2: Float) {
        self.a = a; self.b = b; self.r1 = r1; self.r2 = r2
        ba = b - a; l2 = simd_dot(ba, ba); rr = r1 - r2; a2 = l2 - rr * rr; il2 = 1 / l2
    }
    func d(_ p: V3) -> Float {
        let pa = p - a, y = simd_dot(pa, ba), z = y - l2
        let x = pa * l2 - ba * y
        let x2 = simd_dot(x, x), y2 = y * y * l2, z2 = z * z * l2
        let k = (rr > 0 ? 1 : (rr < 0 ? -1 : 0)) * rr * rr * x2
        if (z > 0 ? 1 : (z < 0 ? -1 : 0)) * a2 * z2 > k { return (x2 + z2).squareRoot() * il2 - r2 }
        if (y > 0 ? 1 : (y < 0 ? -1 : 0)) * a2 * y2 < k { return (x2 + y2).squareRoot() * il2 - r1 }
        return ((x2 * a2 * il2).squareRoot() + y * rr) * il2 - r1
    }
}
@inline(__always) private func ellipsoid(_ p: V3, _ c: V3, _ r: V3) -> Float {
    let q = p - c, k0 = simd_length(q / r), k1 = simd_length(q / (r * r))
    return k1 < 1e-6 ? -r.min() : k0 * (k0 - 1) / k1
}

public struct SlotFrame {
    public var origin: V3, x: V3, y: V3, n: V3, radius: Float, wrap: Bool
    /// Maps piece-local coordinates (u across, v up) into 3D
    public func place(_ u: Float, _ v: Float) -> V3 {
        let t = u / radius
        return origin + y * v + x * (radius * sin(t)) + n * (radius * (cos(t) - 1))
    }
}

/// Parametric body built from measurements. Stored as a signed distance field shared by rendering and collision.
public final class Body {
    public let spec: BodySpec
    public let n: SIMD3<Int32>
    public let origin: V3
    public let cell: Float
    public let grid: UnsafeMutablePointer<Float>
    public private(set) var verts: [V3] = []
    public private(set) var normals: [V3] = []
    public private(set) var tris: [UInt32] = []
    public let shoulderL: V3, wristL: V3

    // Torso cross-sections: height, half width, half depth, z offset
    private var rows: [(y: Float, a: Float, b: Float, z: Float)] = []
    private var limbs: [(Cone, Float)] = []
    private var bustE: [(V3, V3)] = []
    private var headC = V3.zero, headR = V3.one
    private var form: [FormPart] = []

    deinit { grid.deallocate() }

    public convenience init(_ s: BodySpec) {
        self.init(mannequin: s, cell: s.child == true ? 0.6 : 0.8, smooth: s.child == true)
    }
    /// `smooth` leaves out the joints and stands with the feet apart
    public init(mannequin s: BodySpec, cell: Float = 0.8, smooth: Bool = false) {
        spec = s
        self.cell = cell
        let nb = Float(s.neckBaseY), sy = Float(s.shoulderY), k = Float(s.bust / 83)
        let jx = Float(s.shoulder / 2) - 3.2 * k
        let ang: Float = 40 * .pi / 180                 // arms open 40 degrees from straight down
        let dir = V3(sin(ang), -cos(ang), 0)
        shoulderL = V3(jx, sy - 3.0 * k, -0.5)
        wristL = shoulderL + dir * (Float(s.arm) - 2)
        let reach = wristL.x + 18 * k + 4
        origin = V3(-reach, -2, -22 - Float(s.hip) * 0.06)
        let hi = V3(reach, Float(s.height) + 4, 22 + Float(s.hip) * 0.06)
        let e = (hi - origin) / cell
        n = SIMD3(Int32(e.x) + 2, Int32(e.y) + 2, Int32(e.z) + 2)
        grid = .allocate(capacity: Int(n.x) * Int(n.y) * Int(n.z))

        // Convert a girth to ellipse radii
        func row(_ y: Double, _ c: Double, _ ratio: Double, _ z: Float) {
            let h = pow((1 - ratio) / (1 + ratio), 2)
            let per = Double.pi * (1 + ratio) * (1 + 3 * h / (10 + (4 - 3 * h).squareRoot()))
            rows.append((Float(y), Float(c / per), Float(c / per * ratio), z))
        }
        let NB = s.neckBaseY
        row(s.crotchY - 5, s.hip * 0.50, 0.75, -0.8)
        row(s.crotchY + 2, s.hip * 0.90, 0.72, -0.8)
        row(s.hipY, s.hip, 0.71, -0.8)
        row(NB * 0.665, s.waist * 0.42 + s.hip * 0.58, 0.71, -0.2)
        row(s.waistY, s.waist, 0.74, 0)
        row(NB * 0.785, s.waist * 0.45 + s.bust * 0.50, 0.73, 0)
        row(s.bustY, s.bust * (1 - 0.06 * s.bustShape), 0.72, 0)
        row(NB * 0.90, s.bust * 0.93, 0.62, -0.6)
        row(NB * 0.955, s.bust * 0.74, 0.50, -1.0)
        row(NB * 1.0, s.bust * 0.42, 0.70, -1.2)
        if s.bustShape > 0 {
            let r = Float(s.bust) * 0.068
            for sx in [Float(-1), 1] { bustE.append((V3(sx * Float(s.bust) * 0.098, Float(s.bustY) + 0.5, Float(s.bust) * 0.088), V3(r, r * 1.05, r * 0.95) * Float(0.6 + 0.4 * s.bustShape))) }
        }

        let nr = Float(s.neckR), H = Float(s.height), hd = Float(s.head)
        limbs.append((Cone(V3(0, nb - 6 * k, -1.5), V3(0, nb + hd * 0.30, 0.5), nr * 1.08, nr * 0.98), 3))
        let elbow = shoulderL + (wristL - shoulderL) * 0.55 + V3(0, 0, -0.8)
        let wr = wristL + V3(0, 0, 1.5), tip = wr + dir * (17 * k) + V3(0, 0, 1.5)
        let hipJ = V3(Float(s.hip) * 0.094, Float(s.crotchY) + 5 * k, -0.6), thighR = Float(s.hip) * 0.088
        let knee = V3(Float(s.hip) * (smooth ? 0.18 : 0.098), Float(s.kneeY), 0.2), ankle = V3(Float(s.hip) * (smooth ? 0.26 : 0.10), Float(NB) * 0.06, -1.5)
        for m in [V3(1, 1, 1), V3(-1, 1, 1)] {
            limbs.append((Cone(V3(nr * 0.55, nb - 2.5 * k, -1.4) * m, shoulderL * m, 3.6 * k, 4.6 * k), 4))
            limbs.append((Cone(shoulderL * m, elbow * m, 4.6 * k, 3.7 * k), 2.5))
            limbs.append((Cone(elbow * m, wr * m, (smooth ? 3.7 : 3.8) * k, 2.5 * k), smooth ? 0.4 : 1.5))
            limbs.append((Cone(wr * m, tip * m, (smooth ? 2.5 : 3.0) * k, 1.6 * k), smooth ? 0.4 : 2))
            limbs.append((Cone(hipJ * m, knee * m, thighR, thighR * 0.66), 3))
            limbs.append((Cone(knee * m, (knee + (ankle - knee) * 0.35 + V3(0, 0, -1.2)) * m, thighR * (smooth ? 0.66 : 0.64), thighR * (smooth ? 0.62 : 0.66)), smooth ? 0.4 : 2))
            limbs.append((Cone((knee + (ankle - knee) * 0.35 + V3(0, 0, -1.2)) * m, ankle * m, thighR * (smooth ? 0.62 : 0.66), thighR * 0.42), smooth ? 0.4 : 2))
            let foot = H * 0.085
            limbs.append((Cone(V3(ankle.x, 3.4 * k, -1.5) * m, V3(ankle.x + 1.5, 2.3 * k, foot) * m, 3.4 * k, 2.3 * k), 2))
        }
        headR = V3(hd * 0.35, hd * 0.51, hd * 0.43)
        headC = V3(0, H - headR.y, 1.2)

        // Scale the cross-sections until they match the requested girths
        for _ in 0..<5 {
            for (i, c) in [(2, s.hip), (4, s.waist), (6, s.bust)] {
                let g = Float(c / Double(torsoGirth(rows[i].y)))
                rows[i].a *= g; rows[i].b *= g
            }
        }
        fill()
    }

    /// What the document is fitted on: its sofa, or the body
    public convenience init(for d: Document) {
        if let s = d.sofa { self.init(sofa: s) } else { self.init(d.body) }
    }
    /// A flat table at height 0
    init(table lo: V3, _ hi: V3) {
        spec = BodySpec.presets[0]; cell = 1; origin = lo; shoulderL = .zero; wristL = V3(0, -1, 0)
        let e = hi - lo; n = SIMD3(Int32(e.x) + 2, Int32(e.y) + 2, Int32(e.z) + 2)
        let nx = Int(n.x), ny = Int(n.y), nz = Int(n.z); grid = .allocate(capacity: nx * ny * nz)
        for z in 0..<nz { for y in 0..<ny { for x in 0..<nx { grid[(z * ny + y) * nx + x] = lo.y + Float(y) } } }
    }
    public init(sofa: SofaSpec, cell: Float = 1.4) {
        let s = Templates.sofa(sofa)
        spec = BodySpec.presets[0]; self.cell = cell; form = s.form; origin = s.lo
        shoulderL = .zero; wristL = V3(0, -1, 0)
        let e = (s.hi - s.lo) / cell
        n = SIMD3(Int32(e.x) + 2, Int32(e.y) + 2, Int32(e.z) + 2)
        grid = .allocate(capacity: Int(n.x) * Int(n.y) * Int(n.z))
        fill()
    }

    private func fill() {
        let g = grid, nx = Int(n.x), ny = Int(n.y), nz = Int(n.z)
        // Sample coarsely every 4 cells and interpolate wherever the surface is far away
        let B = 4, bx = (nx - 1) / B + 2, by = (ny - 1) / B + 2, bz = (nz - 1) / B + 2
        let coarse = UnsafeMutablePointer<Float>.allocate(capacity: bx * by * bz)
        defer { coarse.deallocate() }
        DispatchQueue.concurrentPerform(iterations: bz) { z in
            for y in 0..<by { for x in 0..<bx { coarse[(z * by + y) * bx + x] = self.field(self.origin + V3(Float(x), Float(y), Float(z)) * (cell * Float(B))) } }
        }
        let far = cell * Float(B) * 2.2
        DispatchQueue.concurrentPerform(iterations: bz - 1) { kz in
            for ky in 0..<by - 1 { for kx in 0..<bx - 1 {
                let i = (kz * by + ky) * bx + kx, q = bx * by
                let c = [coarse[i], coarse[i + 1], coarse[i + bx], coarse[i + bx + 1], coarse[i + q], coarse[i + q + 1], coarse[i + q + bx], coarse[i + q + bx + 1]]
                let skip = c.allSatisfy { $0 > far } || c.allSatisfy { $0 < -far }
                for z in kz * B..<min(nz, kz * B + B) { for y in ky * B..<min(ny, ky * B + B) { for x in kx * B..<min(nx, kx * B + B) {
                    if skip {
                        let f = V3(Float(x - kx * B), Float(y - ky * B), Float(z - kz * B)) / Float(B)
                        func l(_ a: Float, _ b: Float, _ t: Float) -> Float { a + (b - a) * t }
                        g[(z * ny + y) * nx + x] = l(l(l(c[0], c[1], f.x), l(c[2], c[3], f.x), f.y), l(l(c[4], c[5], f.x), l(c[6], c[7], f.x), f.y), f.z)
                    } else {
                        g[(z * ny + y) * nx + x] = self.field(self.origin + V3(Float(x), Float(y), Float(z)) * cell)
                    }
                } } }
            } }
        }
        surfaceNets()
    }

    private func torso(_ p: V3) -> Float {
        let y = min(max(p.y, rows[0].y), rows[rows.count - 1].y)
        var i = 0
        while i < rows.count - 2 && rows[i + 1].y < y { i += 1 }
        func at(_ j: Int) -> V3 { let r = rows[min(max(j, 0), rows.count - 1)]; return V3(r.a, r.b, r.z) }
        func yy(_ j: Int) -> Float { rows[min(max(j, 0), rows.count - 1)].y }
        // Monotone cubic interpolation (no overshoot)
        let h = yy(i + 1) - yy(i), t = (y - yy(i)) / h
        func slope(_ j: Int) -> V3 {
            if j <= 0 || j >= rows.count - 1 { return .zero }
            let d0 = (at(j) - at(j - 1)) / (yy(j) - yy(j - 1)), d1 = (at(j + 1) - at(j)) / (yy(j + 1) - yy(j))
            var m = V3.zero
            for c in 0..<3 where d0[c] * d1[c] > 0 { m[c] = 2 * d0[c] * d1[c] / (d0[c] + d1[c]) }
            return m
        }
        let t2 = t * t, t3 = t2 * t
        let r = at(i) * (2 * t3 - 3 * t2 + 1) + slope(i) * (h * (t3 - 2 * t2 + t)) + at(i + 1) * (3 * t2 - 2 * t3) + slope(i + 1) * (h * (t3 - t2))
        let q = SIMD2(p.x, p.z - r.z), ab = SIMD2(r.x, r.y)
        let k0 = simd_length(q / ab), k1 = simd_length(q / (ab * ab))
        let d = k1 < 1e-6 ? -r.y : k0 * (k0 - 1) / k1
        let over = abs(p.y - y)
        var out = over > 0 ? (max(d, 0) * max(d, 0) + over * over).squareRoot() + min(d, 0) * 0 : d
        for b in bustE { out = smin(out, ellipsoid(p, b.0, b.1), 4) }
        return out
    }
    private func field(_ p: V3) -> Float {
        if !form.isEmpty { return form.reduce(Float.infinity) { min($0, $1.d(p)) } }
        var d = torso(p)
        for (c, k) in limbs { d = smin(d, c.d(p), k) }
        return smin(d, ellipsoid(p, headC, headR), 2)
    }
    /// Torso-only girth at a height (spans hollows, like a tape measure)
    private func torsoGirth(_ y: Float) -> Float {
        var pts: [Vec2] = []
        for i in 0..<120 {
            let a = Float(i) / 120 * 2 * .pi, u = V3(cos(a), 0, sin(a))
            var lo: Float = 0, hi: Float = 40
            for _ in 0..<24 { let m = (lo + hi) / 2; if torso(V3(0, y, 0) + u * m) < 0 { lo = m } else { hi = m } }
            pts.append(Vec2(Double(u.x * lo), Double(u.z * lo)))
        }
        return Float(Self.hullLength(pts))
    }
    static func hullLength(_ p: [Vec2]) -> Double {
        let s = p.sorted { $0.x != $1.x ? $0.x < $1.x : $0.y < $1.y }
        func half(_ q: [Vec2]) -> [Vec2] {
            var h: [Vec2] = []
            for c in q { while h.count > 1 && cross2(h[h.count - 1] - h[h.count - 2], c - h[h.count - 2]) <= 0 { h.removeLast() }; h.append(c) }
            return h
        }
        let h = half(s).dropLast() + half(s.reversed()).dropLast()
        var L = 0.0
        for i in h.indices { L += simd_distance(h[i], h[(i + 1) % h.count]) }
        return L
    }
    public func measuredGirths() -> (bust: Double, waist: Double, hip: Double) {
        return (Double(torsoGirth(Float(spec.bustY))), Double(torsoGirth(Float(spec.waistY))), Double(torsoGirth(Float(spec.hipY))))
    }

    /// Distance and gradient
    @inline(__always) public func sample(_ p: V3) -> (Float, V3) {
        let q = (p - origin) / cell
        let x = Int32(q.x.rounded(.down)), y = Int32(q.y.rounded(.down)), z = Int32(q.z.rounded(.down))
        if x < 0 || y < 0 || z < 0 || x >= n.x - 1 || y >= n.y - 1 || z >= n.z - 1 { return (100, V3(0, 1, 0)) }
        let f = q - V3(Float(x), Float(y), Float(z))
        let nx = Int(n.x), nxy = nx * Int(n.y), i = Int(z) * nxy + Int(y) * nx + Int(x)
        let a = SIMD4(grid[i], grid[i + nx], grid[i + nxy], grid[i + nx + nxy])
        let b = SIMD4(grid[i + 1], grid[i + nx + 1], grid[i + nxy + 1], grid[i + nx + nxy + 1])
        let dx = b - a, c = a + dx * f.x
        let dx0 = dx.x + (dx.y - dx.x) * f.y, dx1 = dx.z + (dx.w - dx.z) * f.y
        let dy0 = c.y - c.x, dy1 = c.w - c.z
        let c0 = c.x + dy0 * f.y, c1 = c.z + dy1 * f.y
        return (c0 + (c1 - c0) * f.z, V3(dx0 + (dx1 - dx0) * f.z, dy0 + (dy1 - dy0) * f.z, c1 - c0) / cell)
    }

    private func surfaceNets() {
        let nx = Int(n.x), ny = Int(n.y), nz = Int(n.z)
        var id = [Int32](repeating: -1, count: nx * ny * nz)
        func at(_ x: Int, _ y: Int, _ z: Int) -> Float { grid[(z * ny + y) * nx + x] }
        for z in 0..<nz - 1 { for y in 0..<ny - 1 { for x in 0..<nx - 1 {
            var s = V3.zero, c: Float = 0
            let v0 = at(x, y, z)
            if abs(v0) > cell * 3 { continue }
            for ax in 0..<3 { for u in 0..<2 { for w in 0..<2 {
                var p = SIMD3<Int>(0, 0, 0); p[(ax + 1) % 3] = u; p[(ax + 2) % 3] = w
                var q = p; q[ax] = 1
                let a = at(x + p.x, y + p.y, z + p.z), b = at(x + q.x, y + q.y, z + q.z)
                if (a < 0) != (b < 0) {
                    var r = V3(Float(p.x), Float(p.y), Float(p.z)); r[ax] = a / (a - b); s += r; c += 1
                }
            } } }
            if c > 0 {
                id[(z * ny + y) * nx + x] = Int32(verts.count)
                verts.append(origin + (V3(Float(x), Float(y), Float(z)) + s / c) * cell)
            }
        } } }
        let st = [1, nx, nx * ny]
        for z in 1..<nz - 1 { for y in 1..<ny - 1 { for x in 1..<nx - 1 {
            let i = (z * ny + y) * nx + x
            for ax in 0..<3 where (grid[i] < 0) != (grid[i + st[ax]] < 0) {
                let u = st[(ax + 1) % 3], w = st[(ax + 2) % 3]
                let q = [id[i], id[i - u], id[i - u - w], id[i - w]]
                if q.contains(-1) { continue }
                let f = q.map { UInt32($0) }
                tris += grid[i] < 0 ? [f[0], f[1], f[2], f[0], f[2], f[3]] : [f[0], f[2], f[1], f[0], f[3], f[2]]
            }
        } } }
        normals = verts.map { simd_normalize(sample($0).1) }
    }

    /// Surface a piece is placed on. `width` is the piece width, used when wrapping it into a tube.
    public func frame(_ a: Arrangement, width: Double) -> SlotFrame {
        let s = spec, k = Float(s.bust / 83), off = Float(a.dist) + 3 * Float(max((a.layer ?? 1) - 1, 0))       // outer layers start further out
        let X = V3(1, 0, 0), Y = V3(0, 1, 0), Z = V3(0, 0, 1)
        func tube(_ c: V3, _ y: V3, _ nrm: V3, _ minR: Float) -> SlotFrame {
            let R = max(Float(width) / (2 * .pi) * 1.03, minR) + off
            let q = simd_quatf(angle: Float(a.turn) * .pi / 180, axis: y)
            let m = q.act(nrm)
            return SlotFrame(origin: c + m * R, x: simd_cross(y, m), y: y, n: m, radius: R, wrap: true)
        }
        var f: SlotFrame
        let deep = Float(s.bust) * 0.21
        let legR = Float(s.hip) * 0.088 + 1
        switch a.slot {
        case .front: f = SlotFrame(origin: V3(0, Float(s.neckBaseY), deep + off), x: X, y: Y, n: Z, radius: 42 * k, wrap: false)
        case .back: f = SlotFrame(origin: V3(0, Float(s.neckBaseY), -deep - off), x: -X, y: Y, n: -Z, radius: 42 * k, wrap: false)
        case .skirtFront: f = SlotFrame(origin: V3(0, Float(s.waistY), deep + off), x: X, y: Y, n: Z, radius: 42 * k, wrap: false)
        case .skirtBack: f = SlotFrame(origin: V3(0, Float(s.waistY), -deep - off), x: -X, y: Y, n: -Z, radius: 42 * k, wrap: false)
        case .neck: f = tube(V3(0, Float(s.neckBaseY), -0.8), Y, Z, 1)
        case .waist: f = tube(V3(0, Float(s.waistY), 0), Y, Z, 1)
        case .leftArm, .rightArm:
            let m: Float = a.slot == .leftArm ? 1 : -1
            let d = simd_normalize(wristL - shoulderL) * V3(m, 1, 1), up = simd_normalize(V3(m * -d.y, abs(d.x), 0))
            f = tube(shoulderL * V3(m, 1, 1), -d, up, 5 * k)
        case .leftLeg, .rightLeg:
            let m: Float = a.slot == .leftLeg ? 1 : -1
            f = tube(V3(m * Float(s.hip) * 0.10, Float(s.waistY), 0), Y, Z, legR)
        }
        f.origin += f.y * Float(a.dy)
        if a.dx != 0 {          // slide sideways along the surface
            let t = Float(a.dx) / f.radius, c = f.origin - f.n * f.radius
            let m = simd_quatf(angle: t, axis: f.y)
            f.n = m.act(f.n); f.x = m.act(f.x); f.origin = c + f.n * f.radius
        }
        if let s = a.shift { f.origin += s }
        return f
    }
}
