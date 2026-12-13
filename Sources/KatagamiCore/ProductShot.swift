// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 watchan

import Foundation
import SceneKit
import Metal
import CoreGraphics
import simd

/// Catalog-style picture of a garment laid flat, drawn with SceneKit.
/// Soft light is built up from many exposures, each lit from a slightly different direction.
public enum ProductShot {
    /// How a piece is finished, beyond its seams and hems. All positions are in the piece's own coordinates.
    public struct Finish {
        public var stitches: [[Vec2]] = [], grooves: [[Vec2]] = []
        public var hems = true              // topstitch open edges that have a deep allowance
        public var thickness: Float = 0.10
        public var thread: SIMD3<Double>?   // stitching; a lighter shade of the fabric when nil
        public var lining: SIMD3<Double>?   // color of the inside
        public var print: (@Sendable (SIMD2<Float>) -> SIMD3<Float>)?      // color at a point
        public var relief: (@Sendable (SIMD2<Float>) -> Float)?            // extra height, cm
        public init() {}
    }
    public struct Button {
        public var piece: Int, at: Vec2, radius: Float, color: SIMD3<Double>
        public init(piece: Int, at: Vec2, radius: Float = 0.6, color: SIMD3<Double> = [0.92, 0.90, 0.85]) { self.piece = piece; self.at = at; self.radius = radius; self.color = color }
    }
    /// Anything in the picture that is not cloth
    public struct Prop {
        public var verts: [V3], normals: [V3], tris: [UInt32], color: SIMD3<Double>, roughness: Double
        public init(verts: [V3], normals: [V3], tris: [UInt32], color: SIMD3<Double>, roughness: Double = 0.9) { self.verts = verts; self.normals = normals; self.tris = tris; self.color = color; self.roughness = roughness }
    }
    private static func lin(_ c: Double) -> Float { Float(c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)) }
    private static func hash(_ x: Int, _ y: Int) -> Float { var h = UInt32(truncatingIfNeeded: x &* 374761393 &+ y &* 668265263); h = (h ^ (h >> 13)) &* 1274126177; return Float((h ^ (h >> 16)) & 0xffff) / 65535 }
    private static func noise(_ x: Float, _ y: Float) -> Float {
        let i = Int(x.rounded(.down)), j = Int(y.rounded(.down)); var f = SIMD2(x - Float(i), y - Float(j)); f = f * f * (3 - 2 * f)
        let a = hash(i, j) + (hash(i + 1, j) - hash(i, j)) * f.x, b = hash(i, j + 1) + (hash(i + 1, j + 1) - hash(i, j + 1)) * f.x; return a + (b - a) * f.y
    }
    /// Height of the fabric surface, 0...1, at a position counted in yarn repeats
    private static func yarn(_ s: Surface, rib: Bool, _ x: Float, _ y: Float) -> Float {
        let i = x.rounded(.down), j = y.rounded(.down), u = x - i - 0.5, v = y - j - 0.5, cu = cos(u * .pi), cv = cos(v * .pi)
        switch s.weave {
        case .knit:
            let a = abs(u), w = y * 1.25 - a * 1.5, l = max(0, 1 - pow(abs(a - 0.25) * 4.2, 2)), loop = l * (0.35 + 0.65 * pow(max(0, sin((w - w.rounded(.down)) * .pi)), 0.6))
            return rib ? 0.3 * loop + 0.7 * min(1, max(0, abs(sin(x * .pi * 0.5)) * 1.7 - 0.2)) : loop
        case .twill:
            let m = Int(i + j); return ((m % 3) + 3) % 3 != 0 ? 0.35 + 0.65 * cu : 0.5 * cu * cv
        case .brushed: return noise(x * 3, y * 3)
        case .leather: return noise(x * 1.3, y * 1.3)
        default: return Int(abs(i + j)) % 2 == 0 ? cu * (0.45 + 0.55 * cv) : cv * (0.45 + 0.55 * cu)
        }
    }
    private static func image(_ w: Int, _ h: Int, _ px: [UInt8]) -> CGImage {
        CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue), provider: CGDataProvider(data: Data(px) as CFData)!, decode: nil, shouldInterpolate: true, intent: .defaultIntent)!
    }

    /// Color and relief of one pattern piece, including seams and hem stitching
    private static func fabric(_ d: Document, _ p: Piece, _ fin: Finish, density: Float) -> (color: CGImage, relief: [UInt8], w: Int, h: Int, lo: SIMD2<Float>, size: SIMD2<Float>) {
        let b = p.bounds, lo = SIMD2(Float(b.min.x), Float(b.min.y)) - 0.3, size = SIMD2(Float(b.max.x), Float(b.max.y)) + 0.3 - lo
        let w = Int(size.x * density), h = Int(size.y * density), f = d.fabrics[min(max(p.fabric, 0), d.fabrics.count - 1)], rib = f.name.contains("Rib") || p.arrangement.slot == .neck
        let sewn = Set(d.seams.flatMap { [$0.a, $0.b] })
        struct L { var a: SIMD2<Float>, b: SIMD2<Float>, hem: Float, s: Float }
        var lines: [L] = [], rows: [L] = []
        for (g, set) in [fin.grooves, fin.stitches].enumerated() { for line in set { var s: Float = 0; for k in 1..<max(line.count, 1) {
            let a = SIMD2(Float(line[k - 1].x), Float(line[k - 1].y)), b = SIMD2(Float(line[k].x), Float(line[k].y))
            if g == 0 { lines.append(L(a: a, b: b, hem: 0, s: 0)) } else { rows.append(L(a: a, b: b, hem: 0, s: s)) }; s += simd_distance(a, b)
        } } }
        for i in p.points.indices {
            let q = p.edge(i).flatten(24).map { SIMD2(Float($0.x), Float($0.y)) }, al = Float(p.points[i].allowance); var s: Float = 0
            let isSewn = sewn.contains(p.points[i].id); if !isSewn && (!fin.hems || al < 1.5 || [.neck, .waist].contains(p.arrangement.slot)) { continue }
            for k in 1..<q.count { lines.append(L(a: q[k - 1], b: q[k], hem: isSewn ? 0 : al, s: s)); s += simd_distance(q[k - 1], q[k]) }
        }
        let per = Float(10 / max(0.1, f.surface.yarn)) * (rib ? 0.8 : 1), slub = Float(f.surface.slub), thread = fin.thread ?? f.color * 0.55 + SIMD3(0.42, 0.41, 0.39)
        var H = [Float](repeating: 0, count: w * h), C = [UInt8](repeating: 255, count: w * h * 4)
        H.withUnsafeMutableBufferPointer { hb in C.withUnsafeMutableBufferPointer { cb in
            nonisolated(unsafe) let H = hb, C = cb
            DispatchQueue.concurrentPerform(iterations: h) { y in for x in 0..<w {
                let c = lo + (SIMD2(Float(x), Float(h - 1 - y)) + 0.5) / density
                var seam: Float = 9, hem: Float = 9, width: Float = 0, along: Float = 0
                for l in lines {
                    let e = l.b - l.a, L2 = max(simd_length_squared(e), 1e-9), t = min(max(simd_dot(c - l.a, e) / L2, 0), 1), dd = simd_distance(c, l.a + e * t)
                    if l.hem == 0 { seam = min(seam, dd) } else if dd < hem { hem = dd; width = l.hem; along = l.s + t * L2.squareRoot() }
                }
                let yh = yarn(f.surface, rib: rib, c.x * per, c.y * per), streak = noise(c.x * 11, c.y * 0.8) + noise(c.x * 0.8 + 40, c.y * 11) - 1, cloud = noise(c.x * 2.7, c.y * 2.7) - 0.5
                var height = yh * Float(f.surface.relief) * 0.030, tone = 1 + streak * slub * 0.18 + cloud * 0.035 + (yh - 0.6) * 0.16 * Float(f.surface.relief), mix: Float = 0
                height -= 0.10 * exp(-seam * seam / 0.006); tone *= 1 - 0.30 * exp(-seam * seam / 0.004)      // the seam sinks in
                height += 0.018 * noise(c.x * 3.2 + 9, c.y * 3.2) * exp(-seam * seam / 0.5)
                if width > 0 && hem < width + 0.6 {
                    height += hem < width ? 0.035 : 0
                    for r in 0..<2 {
                        let z = hem - (width - 0.2 - 0.55 * Float(r)), q = along / 0.32, g = q - q.rounded(.down), on: Float = g > 0.10 && g < 0.84 ? 1 : 0
                        height -= 0.045 * exp(-z * z / 0.010) * (1 - 0.5 * on); height += 0.030 * on * max(0, 1 - pow(z / 0.032, 2)) * sin((g - 0.10) / 0.74 * .pi)
                        tone *= 1 - 0.12 * exp(-z * z / 0.006); if on > 0 && abs(z) < 0.032 { mix = 0.8 }
                    }
                }
                var row: Float = 9, rs: Float = 0
                for l in rows {
                    let e = l.b - l.a, L2 = max(simd_length_squared(e), 1e-9), t = min(max(simd_dot(c - l.a, e) / L2, 0), 1), dd = simd_distance(c, l.a + e * t)
                    if dd < row { row = dd; rs = l.s + t * L2.squareRoot() }
                }
                if row < 0.4 {
                    let q = rs / 0.30, g = q - q.rounded(.down), on: Float = g > 0.10 && g < 0.84 ? 1 : 0
                    height -= 0.040 * exp(-row * row / 0.010) * (1 - 0.5 * on); height += 0.030 * on * max(0, 1 - pow(row / 0.032, 2)) * sin((g - 0.10) / 0.74 * .pi)
                    tone *= 1 - 0.12 * exp(-row * row / 0.006); if on > 0 && row < 0.032 { mix = 0.8 }
                }
                if let r = fin.relief { let z = r(c); height += z; tone *= 1 + (z - 0.02) * 4 }
                let base = fin.print?(c) ?? SIMD3(Float(f.color.x), Float(f.color.y), Float(f.color.z))
                H[y * w + x] = height
                for k in 0..<3 { let a = base[k] * pow(max(tone, 0.1), 0.45), v = a + (Float(thread[k]) - a) * mix; C[(y * w + x) * 4 + k] = UInt8(min(max(v, 0), 1) * 255) }
            } }
        } }
        var N = [UInt8](repeating: 255, count: w * h * 4)
        for y in 0..<h { for x in 0..<w {
            let dx = (H[y * w + min(x + 1, w - 1)] - H[y * w + max(x - 1, 0)]) * density / 2, dy = (H[max(y - 1, 0) * w + x] - H[min(y + 1, h - 1) * w + x]) * density / 2
            let n = simd_normalize(V3(-dx, -dy, 1)) * 0.5 + 0.5; for k in 0..<3 { N[(y * w + x) * 4 + k] = UInt8(n[k] * 255) }
        } }
        return (image(w, h, C), N, w, h, lo, size)
    }

    private static func geometry(_ x: [V3], _ n: [V3], _ uv: [SIMD2<Float>], _ tri: [SIMD3<Int32>]) -> SCNGeometry {
        // Tangents follow the fabric's crosswise direction
        var tan = [V3](repeating: .zero, count: x.count)
        for t in tri { let a = Int(t.x), b = Int(t.y), c = Int(t.z), u = uv[b] - uv[a], w = uv[c] - uv[a], g = (x[b] - x[a]) * -w.y - (x[c] - x[a]) * -u.y, s: Float = u.x * -w.y + w.x * u.y < 0 ? -1 : 1
            tan[a] += g * s; tan[b] += g * s; tan[c] += g * s }
        let tg = x.indices.map { i -> SIMD4<Float> in let t = tan[i] - n[i] * simd_dot(n[i], tan[i]); return SIMD4(simd_length(t) > 1e-9 ? simd_normalize(t) : V3(1, 0, 0), 1) }
        let src = [SCNGeometrySource(vertices: x.map { SCNVector3($0) }), SCNGeometrySource(normals: n.map { SCNVector3($0) }), SCNGeometrySource(textureCoordinates: uv.map { CGPoint(x: CGFloat($0.x), y: CGFloat($0.y)) }),
                   SCNGeometrySource(data: tg.withUnsafeBytes { Data($0) }, semantic: .tangent, vectorCount: tg.count, usesFloatComponents: true, componentsPerVector: 4, bytesPerComponent: 4, dataOffset: 0, dataStride: 16)]
        return SCNGeometry(sources: src, elements: [SCNGeometryElement(indices: tri.flatMap { [UInt32($0.x), UInt32($0.y), UInt32($0.z)] }, primitiveType: .triangles)])
    }

    public static func render(_ d: Document, mesh: ClothMesh, positions x: [V3], finish: [Finish] = [], buttons: [Button] = [], props: [Prop] = [], view: (center: V3, half: Float)? = nil, width W: Int = 1800, height Hh: Int = 1200, exposures: Int = 160,
                              table: SIMD3<Double> = [0.86, 0.835, 0.79]) -> CGImage? {
        guard let dev = MTLCreateSystemDefaultDevice(), let queue = dev.makeCommandQueue() else { return nil }
        let scene = SCNScene(); let density: Float = 46
        // Smooth normals, shared across seams where both sides face the same way
        var n = [V3](repeating: .zero, count: x.count)
        for t in mesh.tri { let a = Int(t.x), b = Int(t.y), c = Int(t.z), f = simd_cross(x[b] - x[a], x[c] - x[a]); n[a] += f; n[b] += f; n[c] += f }
        n = n.map { simd_length($0) > 1e-9 ? simd_normalize($0) : V3(0, 1, 0) }
        for g in mesh.weld { let s = g.reduce(V3.zero) { $0 + n[$1] }; if simd_length(s) > 0.7 * Float(g.count) { for i in g { n[i] = simd_normalize(s) } } }
        // Where the garment is folded along a seam there is no room inside: the layers get thinner towards it
        var edge: [V3] = []
        for g in mesh.weld where g.contains(where: { n[$0].y > 0.3 }) && g.contains(where: { n[$0].y < -0.3 }) { edge.append(x[g[0]]) }
        let room: [Float] = x.map { p in let q = edge.reduce(Float(1e9)) { min($0, simd_distance_squared($1, p)) }; return min(1, 0.06 + q.squareRoot() / 3.5) }
        for (k, p) in d.pieces.enumerated() {
            let r = mesh.range[k], o = Int32(r.lowerBound), fin = k < finish.count ? finish[k] : Finish(), (color, bumps, tw, th, lo, size) = fabric(d, p, fin, density: density)
            let uv = r.map { i in let q = (SIMD2(Float(mesh.uv[i].x), Float(mesh.uv[i].y)) - lo) / size; return SIMD2(q.x, 1 - q.y) }
            let tri = mesh.tri[mesh.triRange[k]].map { $0 &- SIMD3(repeating: o) }, f = d.fabrics[min(max(p.fabric, 0), d.fabrics.count - 1)]
            // Handed over as a raw texture: as an image, SceneKit would apply a color conversion and tilt every normal
            let td = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: tw, height: th, mipmapped: true); td.usage = .shaderRead
            guard let relief = dev.makeTexture(descriptor: td), let cb = queue.makeCommandBuffer(), let blit = cb.makeBlitCommandEncoder() else { return nil }
            relief.replace(region: MTLRegionMake2D(0, 0, tw, th), mipmapLevel: 0, withBytes: bumps, bytesPerRow: tw * 4)
            blit.generateMipmaps(for: relief); blit.endEncoding(); cb.commit(); cb.waitUntilCompleted()
            func material(_ inside: Bool) -> SCNMaterial {
                let m = SCNMaterial(); m.lightingModel = .physicallyBased; if inside, let l = fin.lining { m.diffuse.contents = CGColor(srgbRed: l.x, green: l.y, blue: l.z, alpha: 1) } else { m.diffuse.contents = color }; m.normal.contents = relief; m.normal.intensity = inside ? 0.5 : 1
                m.roughness.contents = NSNumber(value: 0.95 - 0.6 * f.surface.shine); m.metalness.contents = NSNumber(value: 0)
                for q in [m.diffuse, m.normal] { q.mipFilter = .linear; q.minificationFilter = .linear; q.magnificationFilter = .linear; q.maxAnisotropy = 8; q.wrapS = .clamp; q.wrapT = .clamp }
                m.isDoubleSided = false; return m
            }
            let X = r.map { x[$0] }, Nn = r.map { n[$0] }, thick = fin.thickness
            let out = geometry(X, Nn, uv, tri); out.materials = [material(false)]; scene.rootNode.addChildNode(SCNNode(geometry: out))
            // The inside, a little below, joined along the outline so that edges look like cloth and not like paper
            let C = mesh.contour[k].map { Int($0) - r.lowerBound }, N0 = Int32(X.count)
            let back = X.indices.map { X[$0] - Nn[$0] * (thick * (fin.lining == nil ? 1 : room[r.lowerBound + $0])) }
            var t2 = tri.map { SIMD3($0.x, $0.z, $0.y) }, xs = back, ns = Nn.map { -$0 }, us = uv
            let cen = C.map { X[$0] }
            for (j, i) in C.enumerated() {
                let a = cen[(j + 1) % C.count] - cen[(j + C.count - 1) % C.count], e = simd_cross(a, Nn[i]), en = simd_length(e) > 1e-9 ? simd_normalize(e) : Nn[i]
                xs += [X[i], back[i]]; ns += [en, en]; us += [uv[i], uv[i]]
                let q = N0 + Int32(j) * 2, w = N0 + Int32((j + 1) % C.count) * 2; t2 += [SIMD3(q, q + 1, w), SIMD3(w, q + 1, w + 1)]
            }
            let inn = geometry(xs, ns, us, t2), im = material(true); im.isDoubleSided = true; inn.materials = [im]; scene.rootNode.addChildNode(SCNNode(geometry: inn))
        }
        for b in buttons {
            guard let t = mesh.tri[mesh.triRange[b.piece]].first(where: { t in
                let a = mesh.uv[Int(t.x)], q = mesh.uv[Int(t.y)], c = mesh.uv[Int(t.z)]
                return cross2(q - a, b.at - a) >= -1e-9 && cross2(c - q, b.at - q) >= -1e-9 && cross2(a - c, b.at - c) >= -1e-9 }) else { continue }
            let a = Int(t.x), q = Int(t.y), c = Int(t.z), up = simd_normalize(n[a] + n[q] + n[c] + V3(0, 1, 0)), den = cross2(mesh.uv[q] - mesh.uv[a], mesh.uv[c] - mesh.uv[a])
            let u = Float(cross2(b.at - mesh.uv[a], mesh.uv[c] - mesh.uv[a]) / den), w = Float(cross2(mesh.uv[q] - mesh.uv[a], b.at - mesh.uv[a]) / den)
            let root = SCNNode(); root.simdPosition = x[a] * (1 - u - w) + x[q] * u + x[c] * w + up * 0.10; root.simdOrientation = simd_quatf(from: V3(0, 1, 0), to: up)
            func add(_ g: SCNGeometry, _ at: V3, _ col: SIMD3<Double>, _ rough: Double) {
                let m = SCNMaterial(); m.lightingModel = .physicallyBased; m.diffuse.contents = CGColor(srgbRed: col.x, green: col.y, blue: col.z, alpha: 1); m.roughness.contents = NSNumber(value: rough); m.metalness.contents = NSNumber(value: 0)
                g.materials = [m]; let o = SCNNode(geometry: g); o.simdPosition = at; root.addChildNode(o)
            }
            let r = CGFloat(b.radius), disc = SCNCylinder(radius: r, height: 0.16); disc.radialSegmentCount = 64; add(disc, .zero, b.color, 0.45)
            let rim = SCNTorus(ringRadius: r * 0.86, pipeRadius: r * 0.13); rim.ringSegmentCount = 64; add(rim, V3(0, 0.07, 0), b.color, 0.4)
            for (i, j) in [(-1, -1), (1, -1), (-1, 1), (1, 1)] as [(Float, Float)] { add(SCNCylinder(radius: r * 0.11, height: 0.02), V3(i * b.radius * 0.24, 0.085, j * b.radius * 0.24), b.color * 0.25, 0.9) }
            scene.rootNode.addChildNode(root)
        }
        for p in props {
            let g = SCNGeometry(sources: [SCNGeometrySource(vertices: p.verts.map { SCNVector3($0) }), SCNGeometrySource(normals: p.normals.map { SCNVector3($0) })], elements: [SCNGeometryElement(indices: p.tris, primitiveType: .triangles)])
            let m = SCNMaterial(); m.lightingModel = .physicallyBased; m.diffuse.contents = CGColor(srgbRed: p.color.x, green: p.color.y, blue: p.color.z, alpha: 1); m.roughness.contents = NSNumber(value: p.roughness); m.metalness.contents = NSNumber(value: 0); m.isDoubleSided = true
            g.materials = [m]; scene.rootNode.addChildNode(SCNNode(geometry: g))
        }
        // Table: matte paper with a faint tooth
        let plane = SCNPlane(width: 600, height: 600), pm = SCNMaterial(); pm.lightingModel = .physicallyBased
        let pw = 512; var pc = [UInt8](repeating: 255, count: pw * pw * 4)
        for y in 0..<pw { for q in 0..<pw { let v = 1 + (hash(q, y) - 0.5) * 0.022 + (hash(q / 2, y / 2) - 0.5) * 0.014; for k in 0..<3 { pc[(y * pw + q) * 4 + k] = UInt8(min(max(Float(table[k]) * v, 0), 1) * 255) } } }
        pm.diffuse.contents = image(pw, pw, pc); pm.diffuse.wrapS = .repeat; pm.diffuse.wrapT = .repeat; pm.diffuse.contentsTransform = SCNMatrix4MakeScale(40, 40, 1); pm.diffuse.mipFilter = .linear
        pm.roughness.contents = NSNumber(value: 0.95); plane.materials = [pm]
        let floor = SCNNode(geometry: plane); floor.eulerAngles.x = -.pi / 2; scene.rootNode.addChildNode(floor)

        // Straight down, from far enough away that nothing looks distorted
        let lo = x.reduce(x[0]) { simd_min($0, $1) }, hi = x.reduce(x[0]) { simd_max($0, $1) }, asp = Float(W) / Float(Hh)
        let mid: V3 = view?.center ?? (lo + hi) / 2
        let tall: Float = (hi.z - lo.z) / 2 * 1.20, wide: Float = (hi.x - lo.x) / 2 * 1.14 / asp
        let half: Float = view?.half ?? max(tall, wide)
        let cam = SCNCamera(), eye = SCNNode(); cam.zNear = 100; cam.zFar = 600; cam.fieldOfView = CGFloat(2 * atan(half / 320) * 180 / .pi); cam.projectionDirection = .vertical
        eye.camera = cam; eye.eulerAngles.x = -.pi / 2; scene.rootNode.addChildNode(eye)
        let sun = SCNNode(), light = SCNLight(); light.type = .directional; light.castsShadow = true; light.shadowMapSize = CGSize(width: 4096, height: 4096); light.shadowMode = .forward; light.automaticallyAdjustsShadowProjection = false
        let spread: Float = view == nil ? max(hi.x - lo.x, hi.z - lo.z) / 2 + 14 : half * 1.15
        light.orthographicScale = CGFloat(spread); light.zNear = 10; light.zFar = 400; light.shadowBias = 0.4; light.shadowSampleCount = 4; light.shadowRadius = 1; light.shadowColor = CGColor(gray: 0, alpha: 1)
        sun.light = light; scene.rootNode.addChildNode(sun)

        let ren = SCNRenderer(device: dev, options: nil); ren.scene = scene; ren.pointOfView = eye; ren.autoenablesDefaultLighting = false
        scene.background.contents = CGColor(gray: 0, alpha: 1)
        func tex(_ f: MTLPixelFormat, _ u: MTLTextureUsage, _ s: MTLStorageMode) -> MTLTexture? { let t = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: f, width: W, height: Hh, mipmapped: false); t.usage = u; t.storageMode = s; return dev.makeTexture(descriptor: t) }
        guard let target = tex(.rgba16Float, [.renderTarget, .shaderRead], .shared), let depth = tex(.depth32Float, .renderTarget, .private) else { return nil }
        var sum = [Float](repeating: 0, count: W * Hh * 3), raw = [Float16](repeating: 0, count: W * Hh * 4)
        func halton(_ i: Int, _ b: Int) -> Float { var f: Float = 1, r: Float = 0, i = i; while i > 0 { f /= Float(b); r += f * Float(i % b); i /= b }; return r }
        let px = 2 * half / Float(Hh)
        for k in 0..<exposures {
            // Two thirds of the light comes from a window at the upper left, the rest from the whole room
            let a = halton(k + 1, 2), b = halton(k + 1, 3), win = k % 5 < 3; var dir: V3, e: Float, tint: V3
            if win { dir = simd_normalize(V3(-1.05 + (a - 0.5) * 0.75, 0.95 + (b - 0.5) * 0.4, -0.80 + (b - 0.5) * 0.75)); e = 1.05; tint = V3(1, 0.975, 0.94) }
            else { let ph = 2 * .pi * a, r = (b * 0.93).squareRoot(); dir = V3(r * cos(ph), (1 - r * r).squareRoot(), r * sin(ph)); e = 0.95 / max(dir.y, 0.25) * dir.y + 0.25; tint = V3(0.95, 0.975, 1) }
            sun.simdPosition = mid + dir * 200; sun.simdLook(at: mid, up: V3(0, 0, -1), localFront: V3(0, 0, -1))
            light.intensity = CGFloat(1000 * e); light.color = CGColor(colorSpace: CGColorSpace(name: CGColorSpace.linearSRGB)!, components: [CGFloat(tint.x), CGFloat(tint.y), CGFloat(tint.z), 1])!
            eye.simdPosition = V3(mid.x + (halton(k + 1, 5) - 0.5) * px * 1.3, 320, mid.z + (halton(k + 1, 7) - 0.5) * px * 1.3)
            SCNTransaction.flush()
            let pass = MTLRenderPassDescriptor(); pass.colorAttachments[0].texture = target; pass.colorAttachments[0].loadAction = .clear; pass.colorAttachments[0].storeAction = .store; pass.depthAttachment.texture = depth; pass.depthAttachment.loadAction = .clear; pass.depthAttachment.clearDepth = ren.usesReverseZ ? 0 : 1
            guard let cb = queue.makeCommandBuffer() else { return nil }
            ren.render(atTime: Double(k), viewport: CGRect(x: 0, y: 0, width: W, height: Hh), commandBuffer: cb, passDescriptor: pass); cb.commit(); cb.waitUntilCompleted()
            target.getBytes(&raw, bytesPerRow: W * 8, from: MTLRegionMake2D(0, 0, W, Hh), mipmapLevel: 0)
            raw.withUnsafeBufferPointer { R in sum.withUnsafeMutableBufferPointer { S in nonisolated(unsafe) let S = S, R = R; DispatchQueue.concurrentPerform(iterations: Hh) { y in for q in y * W..<(y + 1) * W { for c in 0..<3 { S[q * 3 + c] += Float(R[q * 4 + c]) } } } } }
        }
        // Expose for the table, then roll off the highlights gently
        func corner() -> Float { var v: [Float] = []; for y in stride(from: 10, to: Hh / 14, by: 7) { for q in stride(from: 10, to: W - 10, by: 11) { v.append(sum[(y * W + q) * 3 + 1]) } }; return v.sorted()[v.count / 2] }
        let gain = lin(table.y) * 1.0 / max(corner(), 1e-6)
        var out = [UInt8](repeating: 255, count: W * Hh * 4)
        for y in 0..<Hh { for q in 0..<W { let i = y * W + q, dx = (Float(q) / Float(W) - 0.5), dy = (Float(y) / Float(Hh) - 0.5), vig = 1 - 0.22 * (dx * dx + dy * dy), gr = (hash(q, y) + hash(q + 911, y + 37) - 1) * 0.008
            for c in 0..<3 { var v = sum[i * 3 + c] * gain * vig; if v > 0.7 { v = 0.7 + 0.3 * (1 - exp(-(v - 0.7) / 0.3)) }
                v = v <= 0.0031308 ? v * 12.92 : 1.055 * pow(v, 1 / 2.4) - 0.055; v += (v * v * (3 - 2 * v) - v) * 0.15; out[i * 4 + c] = UInt8(min(max(v + gr, 0), 1) * 255) } } }
        return image(W, Hh, out)
    }
}
