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
    private let queue: MTLCommandQueue
    private let main: MTLRenderPipelineState, shadow: MTLRenderPipelineState, line: MTLRenderPipelineState, floor: MTLRenderPipelineState
    private let depth: MTLDepthStencilState
    private let shadowMap: MTLTexture
    private var bodyVB: MTLBuffer?, bodyIB: MTLBuffer?, bodyCount = 0
    private var clothVB: MTLBuffer?, clothIB: MTLBuffer?, clothCount = 0, lineVB: MTLBuffer?, lineCount = 0

    private var mesh = ClothMesh(), colors: [V3] = [], weldOf: [Int32] = []
    struct Vert { var p: SIMD4<Float>; var n: SIMD4<Float>; var c: SIMD4<Float> }   // p.w,n.w = uv
    struct Uni { var vp: simd_float4x4; var light: simd_float4x4; var eye: SIMD4<Float>; var sun: SIMD4<Float> }

    static let source = """
    #include <metal_stdlib>
    using namespace metal;
    struct Vert { float4 p; float4 n; float4 c; };
    struct Uni { float4x4 vp; float4x4 light; float4 eye; float4 sun; };
    struct Out { float4 pos [[position]]; float3 w; float3 n; float4 c; float2 uv; float4 l; };
    vertex Out vs(uint i [[vertex_id]], const device Vert* v [[buffer(0)]], constant Uni& u [[buffer(1)]]) {
        Out o; o.w = v[i].p.xyz; o.n = v[i].n.xyz; o.c = v[i].c; o.uv = float2(v[i].p.w, v[i].n.w);
        o.pos = u.vp * float4(o.w, 1); o.l = u.light * float4(o.w + o.n * 0.4, 1); return o;
    }
    vertex float4 vshadow(uint i [[vertex_id]], const device Vert* v [[buffer(0)]], constant Uni& u [[buffer(1)]]) { return u.light * float4(v[i].p.xyz, 1); }
    static float lit(float4 l, depth2d<float> sm) {
        constexpr sampler s(compare_func::less_equal, filter::linear, address::clamp_to_edge);
        float2 q = l.xy * float2(0.5, -0.5) + 0.5; float a = 0;
        for (int y = -2; y <= 2; y++) for (int x = -2; x <= 2; x++) a += sm.sample_compare(s, q + float2(x, y) * 1.3 / 2048.0, l.z - 0.002);
        return a / 25;
    }
    fragment float4 fs(Out i [[stage_in]], bool front [[front_facing]], constant Uni& u [[buffer(1)]], depth2d<float> sm [[texture(0)]]) {
        float3 n = normalize(i.n), v = normalize(u.eye.xyz - i.w);
        bool cloth = i.c.w > 0.5;
        if (cloth && !front) n = -n;
        float3 base = i.c.xyz;
        if (cloth && i.c.w < 1.5) {
            float2 q = i.uv * 14; float f = saturate(1.2 - length(fwidth(q)));
            base *= 1 + 0.10 * f * sin(q.x * 3.14159) * sin(q.y * 3.14159);
            if (!front) base *= 0.72;
        }
        float nl = dot(n, u.sun.xyz);
        float key = saturate(nl * 0.85 + 0.15) * mix(0.25, 1.0, lit(i.l, sm));
        float3 sky = mix(float3(0.30, 0.28, 0.27), float3(0.52, 0.55, 0.60), n.y * 0.5 + 0.5);
        float fill = saturate(dot(n, normalize(float3(-0.7, 0.1, 0.6)))) * 0.16;
        float rim = pow(1 - saturate(dot(n, v)), 4) * 0.16;
        float3 h = normalize(v + u.sun.xyz); float spec = pow(saturate(dot(n, h)), cloth ? 18 : 40) * (cloth ? 0.04 : 0.10) * key;
        return float4(base * (sky * 0.62 + key * float3(0.62, 0.59, 0.55) + fill * 0.8) + rim * base + spec, 1);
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
        let v = b.verts.indices.map { i in Vert(p: SIMD4(b.verts[i], 0), n: SIMD4(b.normals[i], 0), c: SIMD4(0.60, 0.53, 0.48, 0)) }
        bodyVB = device.makeBuffer(bytes: v, length: v.count * MemoryLayout<Vert>.stride)
        bodyIB = device.makeBuffer(bytes: b.tris, length: b.tris.count * 4); bodyCount = b.tris.count
    }
    public func setCloth(_ doc: Document, _ m: ClothMesh) {
        mesh = m
        colors = m.pieceOf.map { k in let c = doc.fabrics[min(max(0, doc.pieces[k].fabric), doc.fabrics.count - 1)].color; return V3(pow(Float(c.x), 2.2), pow(Float(c.y), 2.2), pow(Float(c.z), 2.2)) }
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
        var n = [V3](repeating: .zero, count: x.count)
        for t in mesh.tri {
            let a = Int(t.x), b = Int(t.y), c = Int(t.z), f = simd_cross(x[b] - x[a], x[c] - x[a])
            n[a] += f; n[b] += f; n[c] += f
        }
        if closed { for g in mesh.weld {
            // Smooth the shading across a seam only when both sides face the same way
            let s = g.reduce(V3.zero) { $0 + simd_normalize(n[$1] + V3(0, 1e-9, 0)) }
            if simd_length(s) > 0.6 * Float(g.count) { for i in g { n[i] = s } }
        } }
        var v = [Vert](); v.reserveCapacity(x.count)
        for i in x.indices {
            let l = simd_length(n[i]); n[i] = l > 0 ? n[i] / l : V3(0, 1, 0)
            let c = strain.map { SIMD4(Self.strainColor($0[i]), 2) } ?? SIMD4(colors[i], 1)
            v.append(Vert(p: SIMD4(x[i], Float(mesh.uv[i].x)), n: SIMD4(n[i], Float(mesh.uv[i].y)), c: c))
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
        let sr = simd_normalize(simd_cross(V3(0, 1, 0), sun)), su = simd_cross(sun, sr), c = V3(0, 85, 0), R: Float = 125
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
