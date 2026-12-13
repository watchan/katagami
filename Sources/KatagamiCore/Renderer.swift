// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 watchan

import Foundation
import Metal
import simd

public struct Camera {
    public var target = V3(0, 95, 0), yaw: Float = 0.45, pitch: Float = 0.08, distance: Float = 300
    public init() {}
    public var eye: V3 { target + V3(sin(yaw) * cos(pitch), sin(pitch), cos(yaw) * cos(pitch)) * distance }
    public var right: V3 { V3(cos(yaw), 0, -sin(yaw)) }
    public var forward: V3 { simd_normalize(target - eye) }
    public var up: V3 { simd_cross(right, forward) }
    public static let fov: Float = 32 * .pi / 180
    func viewProj(_ aspect: Float) -> simd_float4x4 {
        let f = forward, r = right, u = up, e = eye
        let view = simd_float4x4(rows: [SIMD4(r, -simd_dot(r, e)), SIMD4(u, -simd_dot(u, e)), SIMD4(-f, simd_dot(f, e)), SIMD4(0, 0, 0, 1)])
        let s = 1 / tan(Self.fov / 2), n: Float = 5, fr: Float = 2500
        let proj = simd_float4x4(rows: [SIMD4(s / aspect, 0, 0, 0), SIMD4(0, s, 0, 0), SIMD4(0, 0, fr / (n - fr), n * fr / (n - fr)), SIMD4(0, 0, -1, 0)])
        return proj * view
    }
    /// View ray through a screen position (-1...1)
    public func ray(_ p: SIMD2<Float>, aspect: Float) -> V3 {
        let s = tan(Self.fov / 2)
        return simd_normalize(forward + right * (p.x * s * aspect) + up * (p.y * s))
    }
}

public final class SceneRenderer {
    public let device: MTLDevice
    public static let colorFormat = MTLPixelFormat.bgra8Unorm_srgb, samples = 4
    public var camera = Camera()
    public var showStrain = false
    public var showBody = true
    /// Area that receives shadows
    public var sceneRadius: Float = 125
    private let queue: MTLCommandQueue
    private let main: MTLRenderPipelineState, shadow: MTLRenderPipelineState, line: MTLRenderPipelineState, floor: MTLRenderPipelineState
    private let depth: MTLDepthStencilState
    private let shadowMap: MTLTexture
    private var bodyVB: MTLBuffer?, bodyIB: MTLBuffer?, bodyCount = 0
    private var clothVB: MTLBuffer?, clothIB: MTLBuffer?, clothCount = 0, lineVB: MTLBuffer?, lineCount = 0

    private var mesh = ClothMesh(), colors: [V3] = [], mats: [Mat] = [], weldOf: [Int32] = [], matOf: [Float] = []
    // p.w, n.w = uv in cm. c.w: 0 = not cloth, -1 = cloth in a flat color, k > 0 = cloth with material k-1. t = direction of +u
    struct Vert { var p: SIMD4<Float>; var n: SIMD4<Float>; var c: SIMD4<Float>; var t = SIMD4<Float>(1, 0, 0, 0) }
    struct Mat { var a: SIMD4<Float>; var b: SIMD4<Float> }
    struct Uni { var vp: simd_float4x4; var light: simd_float4x4; var eye: SIMD4<Float>; var sun: SIMD4<Float> }

    static let source = """
    #include <metal_stdlib>
    using namespace metal;
    struct Vert { float4 p; float4 n; float4 c; float4 t; };
    struct Uni { float4x4 vp; float4x4 light; float4 eye; float4 sun; };
    struct Out { float4 pos [[position]]; float3 w; float3 n; float4 c; float2 uv; float4 l; float3 t; };
    vertex Out vs(uint i [[vertex_id]], const device Vert* v [[buffer(0)]], constant Uni& u [[buffer(1)]]) {
        Out o; o.w = v[i].p.xyz; o.n = v[i].n.xyz; o.c = v[i].c; o.uv = float2(v[i].p.w, v[i].n.w); o.t = v[i].t.xyz;
        o.pos = u.vp * float4(o.w, 1); o.l = u.light * float4(o.w + o.n * 0.4, 1); return o;
    }
    vertex float4 vshadow(uint i [[vertex_id]], const device Vert* v [[buffer(0)]], constant Uni& u [[buffer(1)]]) { return u.light * float4(v[i].p.xyz, 1); }
    static float lit(float4 l, depth2d<float> sm) {
        constexpr sampler s(compare_func::less_equal, filter::linear, address::clamp_to_edge);
        float2 q = l.xy * float2(0.5, -0.5) + 0.5; float a = 0;
        for (int y = -2; y <= 2; y++) for (int x = -2; x <= 2; x++) a += sm.sample_compare(s, q + float2(x, y) * 1.3 / 2048.0, l.z - 0.002);
        return a / 25;
    }
    struct Mat { float4 a; float4 b; };   // a: weave, repeats per cm, relief, slub   b: shine, fuzz
    static float hash(float2 p) { p = fract(p * float2(123.34, 456.21)); p += dot(p, p + 45.32); return fract(p.x * p.y); }
    static float noise(float2 p) {
        float2 i = floor(p), f = fract(p); f = f * f * (3 - 2 * f);
        return mix(mix(hash(i), hash(i + float2(1, 0)), f.x), mix(hash(i + float2(0, 1)), hash(i + float2(1, 1)), f.x), f.y);
    }
    // Returns height (x, 0...1) and whether the crosswise yarn is on top (y). q counts yarn repeats.
    static float2 weave(int kind, float2 q) {
        float2 i = floor(q), f = fract(q) - 0.5;
        float cx = cos(f.x * M_PI_F), cy = cos(f.y * M_PI_F);
        if (kind == 0) {                                  // knit: columns of V-shaped loops
            float u = abs(f.x), v = fract(q.y * 1.25 - u * 1.5);
            float leg = saturate(1 - pow(abs(u - 0.25) * 4.2, 2.0));
            return float2(leg * (0.35 + 0.65 * pow(sin(v * M_PI_F), 0.6)), 0);
        }
        if (kind == 1) {                                  // plain: over one, under one
            bool warp = fmod(abs(i.x + i.y), 2.0) < 0.5;
            return float2(warp ? cx * (0.45 + 0.55 * cy) : cy * (0.45 + 0.55 * cx), warp ? 0 : 1);
        }
        if (kind == 2) {                                  // twill: the crosswise yarn surfaces along diagonals
            float m = i.x + i.y; m -= 3 * floor(m / 3);
            return m > 0.5 ? float2(0.35 + 0.65 * cx, 0) : float2(cy * 0.5 * cx, 1);
        }
        if (kind == 3) {                                  // satin: long floats, few tie-downs
            float m = i.x * 2 + i.y; m -= 5 * floor(m / 5);
            return float2(m > 0.5 ? 0.7 + 0.3 * cx : 0.45 * cx, 0);
        }
        if (kind == 4) {                                  // brushed: matted fibers
            float a = noise(q * float2(5, 1.6) + noise(q * 1.3) * 3), b = noise(q * float2(1.8, 6) + 17 + noise(q * 1.1 + 5) * 3);
            return float2(0.5 * a + 0.5 * b, 0);
        }
        float d1 = 9, d2 = 9;                             // leather: irregular pebbles
        for (int y = -1; y <= 1; y++) for (int x = -1; x <= 1; x++) {
            float2 c = float2(x, y), o = float2(hash(i + c), hash(i + c + 31.7));
            float d = length(c + o - fract(q)); if (d < d1) { d2 = d1; d1 = d; } else if (d < d2) d2 = d;
        }
        return float2(smoothstep(0.0, 0.35, d2 - d1), 0);
    }
    fragment float4 fs(Out i [[stage_in]], bool front [[front_facing]], constant Uni& u [[buffer(1)]], constant Mat* mats [[buffer(2)]], depth2d<float> sm [[texture(0)]]) {
        float3 n = normalize(i.n), v = normalize(u.eye.xyz - i.w), l = u.sun.xyz;
        bool cloth = abs(i.c.w) > 0.5, textured = i.c.w > 0.5;
        if (cloth && !front) n = -n;
        float3 base = i.c.xyz;
        float3 sky0 = float3(0.30, 0.28, 0.27), sky1 = float3(0.52, 0.55, 0.60);
        float shadow = mix(0.25, 1.0, lit(i.l, sm));
        if (!textured) {
            float key = saturate(dot(n, l) * 0.85 + 0.15) * shadow;
            float fill = saturate(dot(n, normalize(float3(-0.7, 0.1, 0.6)))) * 0.16;
            float rim = pow(1 - saturate(dot(n, v)), 4) * 0.16;
            float spec = pow(saturate(dot(n, normalize(v + l))), cloth ? 18 : 40) * (cloth ? 0.04 : 0.10) * key;
            return float4(base * (mix(sky0, sky1, n.y * 0.5 + 0.5) * 0.62 + key * float3(0.62, 0.59, 0.55) + fill * 0.8) + rim * base + spec, 1);
        }
        Mat m = mats[int(i.c.w + 0.5) - 1];
        int kind = int(m.a.x + 0.5); float relief = m.a.z, slub = m.a.w, shine = m.b.x, fuzz = m.b.y;
        float3 t = normalize(i.t - n * dot(n, i.t)), b = cross(n, t);
        if (!front) b = -b;

        // Uneven yarn: long streaks along the threads, softer clouds for brushed cloth
        float2 c = i.uv;
        float warpS = noise(float2(c.x * 11, c.y * 0.7)) - 0.5, weftS = noise(float2(c.x * 0.7 + 40, c.y * 11)) - 0.5;
        float cloud = noise(c * 3.1) + 0.5 * noise(c * 7.3 + 9) - 0.75;
        float uneven = kind == 2 ? warpS * 1.3 + cloud * 0.25 : kind == 1 ? (warpS + weftS) * 0.8 : kind >= 4 ? cloud * 0.8 : (warpS + cloud) * 0.35;
        base *= 1 + uneven * slub * 0.42;

        // Fine structure fades out before it gets smaller than a couple of pixels
        float2 q = c * m.a.y;
        if (kind == 1) q += float2(warpS, weftS) * slub * 0.5;
        float foot = max(length(dfdx(q)), length(dfdy(q)));
        float vis = 1 - smoothstep(0.22, 0.60, foot);
        float weft = kind == 2 ? 0.33 : 0.0, cavity = mix(1.0, 0.80, relief);
        if (vis > 0.001) {
            float e = max(0.04, foot * 0.5);
            float2 w = weave(kind, q);
            float hx = weave(kind, q + float2(e, 0)).x, hy = weave(kind, q + float2(0, e)).x;
            float2 g = clamp((float2(hx, hy) - w.x) / e, -4.0, 4.0) * relief * 0.30 * vis;
            n = normalize(n - t * g.x - b * g.y);
            cavity = mix(cavity, mix(1.0, 0.48 + 0.60 * w.x, relief), vis);
            if (kind == 2) weft = mix(weft, w.y, vis);
            float yarn = hash(floor(w.y > 0.5 ? float2(q.y, 3) : float2(q.x, 7))) - 0.5;
            if (kind != 0 && kind < 4) base *= 1 + yarn * 0.22 * slub * vis;
        }
        // Denim: dyed warp over an undyed weft, so the inside is much paler
        if (kind == 2) base = mix(base, float3(0.72, 0.71, 0.67), front ? weft * 0.34 : 0.62 - weft * 0.25);
        else if (!front) base *= kind == 5 ? float3(1.25, 1.15, 1.05) : float3(0.86);

        float nl = dot(n, l), nv = saturate(dot(n, v)) + 1e-3;
        float wrap = 0.12 + 0.30 * fuzz;
        float key = saturate((nl + wrap) / (1 + wrap)) * shadow;
        float fill = saturate(dot(n, normalize(float3(-0.7, 0.1, 0.6)))) * 0.13;
        float3 col = base * cavity * (mix(sky0, sky1, n.y * 0.5 + 0.5) * 0.66 + key * float3(0.68, 0.65, 0.60) + fill);

        // Highlight, stretched across the floats for satin
        float3 h = normalize(v + l);
        float rough = mix(0.75, 0.26, shine); float ax = rough, ay = rough;
        if (kind == 3) { ax = rough * 1.9; ay = rough * 0.75; }
        float ht = dot(h, t) / ax, hb = dot(h, b) / ay, nh = saturate(dot(n, h));
        float D = 1 / (M_PI_F * ax * ay * pow(ht * ht + hb * hb + nh * nh, 2.0));
        float F = 0.04 + 0.96 * pow(1 - saturate(dot(h, v)), 5);
        float3 tint = kind == 3 ? mix(float3(1), base * 2.2, 0.55) : float3(1);
        col += tint * min(D, 6.0) * F * saturate(nl) * shadow * shine * (kind == 3 ? 3.4 : 1.4);
        // Broad soft reflection of the surroundings
        float3 r = reflect(-v, n);
        float env = smoothstep(-0.2, 0.9, r.y) * 0.75 + pow(saturate(dot(r, normalize(float3(-0.75, 0.25, 0.6)))), 6) * 0.7;
        col += tint * env * shine * shine * (0.05 + 0.45 * pow(1 - nv, 4)) * (kind == 3 ? 2.0 : 1.0);
        // Loose fibers catch light at grazing angles
        float edge = pow(1 - nv, 2.5);
        col += (base * 0.9 + 0.05) * edge * fuzz * (0.35 + 0.75 * key);
        return float4(col, 1);
    }
    fragment float4 fline(Out i [[stage_in]]) { return float4(i.c.xyz, 1); }
    struct FOut { float4 pos [[position]]; float3 w; float4 l; };
    vertex FOut vfloor(uint i [[vertex_id]], constant Uni& u [[buffer(1)]]) {
        float2 c[6] = { {-1,-1},{1,-1},{1,1},{-1,-1},{1,1},{-1,1} }; FOut o; o.w = float3(c[i].x * 600, 0, c[i].y * 600);
        o.pos = u.vp * float4(o.w, 1); o.l = u.light * float4(o.w, 1); return o;
    }
    fragment float4 ffloor(FOut i [[stage_in]], depth2d<float> sm [[texture(0)]]) {
        float r = length(i.w.xz); float3 bg = float3(0.105, 0.115, 0.13);
        float2 g = abs(fract(i.w.xz / 20 - 0.5) - 0.5) / fwidth(i.w.xz / 20);
        float ln = (1 - saturate(min(g.x, g.y))) * 0.05;
        float3 c = float3(0.17, 0.18, 0.20) * (r < 230 ? mix(0.5, 1.0, lit(i.l, sm)) : 1.0) + ln;
        return float4(mix(c, bg, smoothstep(80, 420, r)), 1);
    }
    """

    public init?(device: MTLDevice) {
        self.device = device
        guard let q = device.makeCommandQueue() else { return nil }
        queue = q
        do {
            let lib = try device.makeLibrary(source: Self.source, options: nil)
            func pipe(_ v: String, _ f: String?, _ color: Bool) throws -> MTLRenderPipelineState {
                let d = MTLRenderPipelineDescriptor()
                d.vertexFunction = lib.makeFunction(name: v); d.fragmentFunction = f.flatMap { lib.makeFunction(name: $0) }
                d.depthAttachmentPixelFormat = .depth32Float
                if color { d.colorAttachments[0].pixelFormat = Self.colorFormat; d.rasterSampleCount = Self.samples }
                return try device.makeRenderPipelineState(descriptor: d)
            }
            main = try pipe("vs", "fs", true); line = try pipe("vs", "fline", true)
            floor = try pipe("vfloor", "ffloor", true); shadow = try pipe("vshadow", nil, false)
        } catch { NSLog("Metal: \(error)"); return nil }
        let dd = MTLDepthStencilDescriptor(); dd.depthCompareFunction = .lessEqual; dd.isDepthWriteEnabled = true
        depth = device.makeDepthStencilState(descriptor: dd)!
        let t = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .depth32Float, width: 2048, height: 2048, mipmapped: false)
        t.usage = [.renderTarget, .shaderRead]; t.storageMode = .private
        shadowMap = device.makeTexture(descriptor: t)!
    }

    public func setBody(_ b: Body) {
        let v = b.verts.indices.map { i in Vert(p: SIMD4(b.verts[i], 0), n: SIMD4(b.normals[i], 0), c: SIMD4(V3(0.60, 0.53, 0.48), 0)) }
        bodyVB = device.makeBuffer(bytes: v, length: v.count * MemoryLayout<Vert>.stride)
        bodyIB = device.makeBuffer(bytes: b.tris, length: b.tris.count * 4); bodyCount = b.tris.count
    }
    public func setCloth(_ doc: Document, _ m: ClothMesh) {
        mesh = m
        colors = m.pieceOf.map { k in let c = doc.fabrics[min(max(0, doc.pieces[k].fabric), doc.fabrics.count - 1)].color; return V3(pow(Float(c.x), 2.2), pow(Float(c.y), 2.2), pow(Float(c.z), 2.2)) }
        mats = doc.fabrics.map { f in let s = f.surface; return Mat(a: SIMD4(Float(s.weave.index), Float(10 / max(0.1, s.yarn)), Float(s.relief), Float(s.slub)), b: SIMD4(Float(s.shine), Float(s.fuzz), 0, 0)) }
        matOf = m.pieceOf.map { Float(min(max(0, doc.pieces[$0].fabric), doc.fabrics.count - 1) + 1) }
        weldOf = [Int32](repeating: -1, count: m.uv.count)
        for (g, v) in m.weld.enumerated() { for i in v { weldOf[i] = Int32(g) } }
        clothCount = m.tri.count * 3; clothVB = nil; lineVB = nil
        guard clothCount > 0 else { clothIB = nil; return }
        let idx = m.tri.flatMap { [UInt32($0.x), UInt32($0.y), UInt32($0.z)] }
        clothIB = device.makeBuffer(bytes: idx, length: idx.count * 4)
    }
    public static func strainColor(_ e: Float) -> V3 {
        let stops: [(Float, V3)] = [(-0.05, V3(0.05, 0.15, 0.55)), (0, V3(0.06, 0.40, 0.42)), (0.04, V3(0.25, 0.55, 0.12)), (0.10, V3(0.85, 0.60, 0.05)), (0.20, V3(0.75, 0.06, 0.04))]
        if e <= stops[0].0 { return stops[0].1 }
        for i in 1..<stops.count where e < stops[i].0 { let t = (e - stops[i - 1].0) / (stops[i].0 - stops[i - 1].0); return stops[i - 1].1 + (stops[i].1 - stops[i - 1].1) * t }
        return stops.last!.1
    }
    /// Uploads the current shape. Seams and hems are drawn as thin lines.
    public func updateCloth(_ x: [V3], strain: [Float]?, closed: Bool) {
        guard x.count == mesh.uv.count, !x.isEmpty else { return }
        var n = [V3](repeating: .zero, count: x.count), tan = n
        for t in mesh.tri {
            let a = Int(t.x), b = Int(t.y), c = Int(t.z), f = simd_cross(x[b] - x[a], x[c] - x[a])
            n[a] += f; n[b] += f; n[c] += f
            let u1 = mesh.uv[b] - mesh.uv[a], u2 = mesh.uv[c] - mesh.uv[a]
            let g = (x[b] - x[a]) * Float(u2.y) - (x[c] - x[a]) * Float(u1.y)      // positive multiple of dx/du
            tan[a] += g; tan[b] += g; tan[c] += g
        }
        if closed { for g in mesh.weld {
            // Smooth the shading across a seam only when both sides face the same way
            let s = g.reduce(V3.zero) { $0 + simd_normalize(n[$1] + V3(0, 1e-9, 0)) }
            if simd_length(s) > 0.6 * Float(g.count) { for i in g { n[i] = s } }
        } }
        var v = [Vert](); v.reserveCapacity(x.count)
        for i in x.indices {
            let l = simd_length(n[i]); n[i] = l > 0 ? n[i] / l : V3(0, 1, 0)
            let c = strain.map { SIMD4(Self.strainColor($0[i]), -1) } ?? SIMD4(colors[i], matOf[i])
            v.append(Vert(p: SIMD4(x[i], Float(mesh.uv[i].x)), n: SIMD4(n[i], Float(mesh.uv[i].y)), c: c, t: SIMD4(simd_length(tan[i]) > 1e-9 ? simd_normalize(tan[i]) : V3(1, 0, 0), 0)))
        }
        clothVB = device.makeBuffer(bytes: v, length: v.count * MemoryLayout<Vert>.stride)
        var lv = [Vert]()
        for c in mesh.contour { for i in c.indices {
            let a = c[i], b = c[(i + 1) % c.count]
            for q in [a, b] { lv.append(Vert(p: SIMD4(x[q] + n[q] * 0.12, 0), n: SIMD4(n[q], 0), c: SIMD4(colors[q] * 0.32, 0))) }
        } }
        lineCount = lv.count; lineVB = device.makeBuffer(bytes: lv, length: lv.count * MemoryLayout<Vert>.stride)
    }

    public func draw(_ pass: MTLRenderPassDescriptor, size: SIMD2<Float>, present: MTLDrawable? = nil, wait: Bool = false) {
        guard let cb = queue.makeCommandBuffer() else { return }
        // The sun partly follows the camera so the back view is not dark
        let sun = simd_normalize(camera.right * -0.45 + V3(0, 0.75, 0) - V3(camera.forward.x, 0, camera.forward.z) * 0.8)
        let sr = simd_normalize(simd_cross(V3(0, 1, 0), sun)), su = simd_cross(sun, sr), c = V3(0, 85, 0), R = sceneRadius
        let light = simd_float4x4(rows: [SIMD4(sr / R, -simd_dot(sr, c) / R), SIMD4(su / R, -simd_dot(su, c) / R), SIMD4(-sun / 500, 0.5 + simd_dot(sun, c) / 500), SIMD4(0, 0, 0, 1)])
        var u = Uni(vp: camera.viewProj(size.x / max(size.y, 1)), light: light, eye: SIMD4(camera.eye, 1), sun: SIMD4(sun, 0))
        func things(_ e: MTLRenderCommandEncoder) {
            if showBody, let vb = bodyVB, let ib = bodyIB { e.setVertexBuffer(vb, offset: 0, index: 0); e.drawIndexedPrimitives(type: .triangle, indexCount: bodyCount, indexType: .uint32, indexBuffer: ib, indexBufferOffset: 0) }
            if let vb = clothVB, let ib = clothIB { e.setVertexBuffer(vb, offset: 0, index: 0); e.drawIndexedPrimitives(type: .triangle, indexCount: clothCount, indexType: .uint32, indexBuffer: ib, indexBufferOffset: 0) }
        }
        let sp = MTLRenderPassDescriptor(); sp.depthAttachment.texture = shadowMap; sp.depthAttachment.loadAction = .clear; sp.depthAttachment.storeAction = .store; sp.depthAttachment.clearDepth = 1
        if let e = cb.makeRenderCommandEncoder(descriptor: sp) {
            e.setRenderPipelineState(shadow); e.setDepthStencilState(depth); e.setDepthBias(2, slopeScale: 2, clamp: 0.01)
            e.setVertexBytes(&u, length: MemoryLayout<Uni>.stride, index: 1); things(e); e.endEncoding()
        }
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0.105, green: 0.115, blue: 0.13, alpha: 1)
        if let e = cb.makeRenderCommandEncoder(descriptor: pass) {
            e.setDepthStencilState(depth); e.setFrontFacing(.counterClockwise)
            e.setVertexBytes(&u, length: MemoryLayout<Uni>.stride, index: 1); e.setFragmentBytes(&u, length: MemoryLayout<Uni>.stride, index: 1); e.setFragmentTexture(shadowMap, index: 0)
            e.setRenderPipelineState(floor); e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 6)
            if !mats.isEmpty { e.setFragmentBytes(mats, length: min(mats.count, 128) * MemoryLayout<Mat>.stride, index: 2) } else { var z = Mat(a: .zero, b: .zero); e.setFragmentBytes(&z, length: MemoryLayout<Mat>.stride, index: 2) }
            e.setRenderPipelineState(main); things(e)
            if let l = lineVB, lineCount > 0 { e.setRenderPipelineState(line); e.setVertexBuffer(l, offset: 0, index: 0); e.drawPrimitives(type: .line, vertexStart: 0, vertexCount: lineCount) }
            e.endEncoding()
        }
        if let p = present { cb.present(p) }
        cb.commit()
        if wait { cb.waitUntilCompleted() }
    }

    /// Renders off screen (used by the checks)
    public func image(width: Int, height: Int) -> [UInt8] {
        func tex(_ f: MTLPixelFormat, _ n: Int, _ m: MTLStorageMode) -> MTLTexture {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: f, width: width, height: height, mipmapped: false)
            d.usage = [.renderTarget]; d.storageMode = m; if n > 1 { d.textureType = .type2DMultisample; d.sampleCount = n }
            return device.makeTexture(descriptor: d)!
        }
        let out = tex(Self.colorFormat, 1, .shared), p = MTLRenderPassDescriptor()
        p.colorAttachments[0].texture = tex(Self.colorFormat, Self.samples, .private); p.colorAttachments[0].resolveTexture = out
        p.colorAttachments[0].loadAction = .clear; p.colorAttachments[0].storeAction = .multisampleResolve
        p.depthAttachment.texture = tex(.depth32Float, Self.samples, .private); p.depthAttachment.loadAction = .clear; p.depthAttachment.clearDepth = 1
        draw(p, size: SIMD2(Float(width), Float(height)), wait: true)
        var px = [UInt8](repeating: 0, count: width * height * 4)
        out.getBytes(&px, bytesPerRow: width * 4, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
        return px
    }
}
