// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 watchan

import SwiftUI
import MetalKit
import KatagamiCore
import simd

struct SceneView: NSViewRepresentable {
    @ObservedObject var model: AppModel
    func makeNSView(context: Context) -> SceneCanvas { SceneCanvas(model) }
    func updateNSView(_ v: SceneCanvas, context: Context) {
        v.scene?.showBody = model.showBody
        let sofa = model.doc.sofa.map { Float(max($0.width, $0.chaiseDepth * 1.3)) }
        let h = Float(model.doc.body.height)
        if sofa != v.sofa { v.sofa = sofa; v.frameBody() }
        if h != v.height || model.fitRequest != v.fitSeen { v.fitSeen = model.fitRequest; v.height = h; v.frameBody() }
    }
}

final class SceneCanvas: MTKView, MTKViewDelegate {
    let model: AppModel
    let scene: SceneRenderer?
    var sofa: Float?
    var height: Float = 0, fitSeen = 0
    private enum Drag { case none, orbit, pan, cloth(Float), piece(Int, Float), garment(Int, Float) }
    private var dragPoint = V3.zero
    private var dragMode = Drag.none

    init(_ m: AppModel) {
        model = m
        let d = MTLCreateSystemDefaultDevice()
        scene = d.flatMap { SceneRenderer(device: $0) }
        super.init(frame: .zero, device: d)
        colorPixelFormat = SceneRenderer.colorFormat; depthStencilPixelFormat = .depth32Float; sampleCount = SceneRenderer.samples
        isPaused = true; enableSetNeedsDisplay = false; delegate = self
    }
    required init(coder: NSCoder) { fatalError() }
    func frameBody() {
        scene?.sceneRadius = sofa ?? 125
        if let w = sofa { scene?.camera = Camera(); scene?.camera.target = V3(0, 55, 0); scene?.camera.distance = w * 3.1; scene?.camera.pitch = 0.42; scene?.camera.yaw = 0.5; return }
        scene?.camera = Camera(); scene?.camera.target = V3(0, height * 0.52, 0); scene?.camera.distance = height * 2.1
    }
    /// MTKView's own timer never starts if the window is still hidden when the view is added, as happens when a file is double-clicked
    private var ticker: CADisplayLink?
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        ticker?.invalidate(); ticker = nil
        guard window != nil else { return }
        ticker = displayLink(target: self, selector: #selector(tick)); ticker?.add(to: .main, forMode: .common)
    }
    @objc private func tick() { draw() }
    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}
    func draw(in view: MTKView) {
        guard let scene, let p = currentRenderPassDescriptor, let d = currentDrawable else { return }
        model.sim.sync(scene)
        scene.draw(p, size: SIMD2(Float(drawableSize.width), Float(drawableSize.height)), present: d)
    }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private func ray(_ e: NSEvent) -> V3 {
        let p = convert(e.locationInWindow, from: nil)
        return scene!.camera.ray(SIMD2(Float(p.x / bounds.width) * 2 - 1, Float(p.y / bounds.height) * 2 - 1), aspect: Float(bounds.width / max(bounds.height, 1)))
    }
    override func mouseDown(with e: NSEvent) {
        window?.makeFirstResponder(self)
        guard let scene else { return }
        if e.modifierFlags.contains(.shift) { dragMode = .pan; return }
        let o = scene.camera.eye, d = ray(e)
        if model.running, !e.modifierFlags.contains(.option), let h = model.sim.pick(origin: o, dir: d) {
            model.sim.beginGrab(h.vertex, h.point)
            dragMode = .cloth(simd_dot(h.point - o, scene.camera.forward))
        } else if !model.running, !e.modifierFlags.contains(.option), let h = model.sim.pick(origin: o, dir: d), let id = model.sim.piece(of: h.vertex) {
            // Stopped: pieces and garments move stiffly. Before sewing that changes where the piece starts; afterwards it carries the garment as it hangs
            model.selection = .piece(id); dragPoint = h.point
            let z = simd_dot(h.point - o, scene.camera.forward)
            dragMode = model.status.dressed ? .garment(h.vertex, z) : .piece(id, z)
        } else { dragMode = .orbit }
    }
    /// How far the pointer has moved in space since the last event, at the depth where the drag began
    private func travel(_ e: NSEvent, _ z: Float) -> V3 {
        guard let c = scene?.camera else { return .zero }
        let d = ray(e), p = c.eye + d * (z / simd_dot(d, c.forward)); defer { dragPoint = p }
        return p - dragPoint
    }
    override func mouseDragged(with e: NSEvent) {
        guard let scene else { return }
        let dx = Float(e.deltaX), dy = Float(e.deltaY)
        switch dragMode {
        case .orbit: scene.camera.yaw -= dx * 0.008; scene.camera.pitch = min(1.4, max(-0.5, scene.camera.pitch + dy * 0.008))
        case .pan: let s = scene.camera.distance * 0.0007; scene.camera.target += (scene.camera.up * dy - scene.camera.right * dx) * s
        case .cloth(let z): let d = ray(e); model.sim.moveGrab(scene.camera.eye + d * (z / simd_dot(d, scene.camera.forward)))
        case .piece(let id, let z):
            let m = travel(e, z)
            model.editLive { d in if let k = d.pieceIndex(id) { d.pieces[k].arrangement.shift = (d.pieces[k].arrangement.shift ?? .zero) + m } }
        case .garment(let v, let z): model.sim.carryGarment(v, by: travel(e, z))
        case .none: break
        }
    }
    override func mouseUp(with e: NSEvent) { if case .cloth = dragMode { model.sim.endGrab() }; if case .piece = dragMode { model.endGroup() }; dragMode = .none }
    override func rightMouseDown(with e: NSEvent) { dragMode = .orbit }
    override func rightMouseDragged(with e: NSEvent) { mouseDragged(with: e) }
    override func rightMouseUp(with e: NSEvent) { dragMode = .none }
    override func otherMouseDown(with e: NSEvent) { dragMode = .pan }
    override func otherMouseDragged(with e: NSEvent) { mouseDragged(with: e) }
    override func otherMouseUp(with e: NSEvent) { dragMode = .none }
    override func scrollWheel(with e: NSEvent) { zoom(exp(Float(-e.scrollingDeltaY) * (e.hasPreciseScrollingDeltas ? 0.005 : 0.05)), e) }
    override func magnify(with e: NSEvent) { zoom(1 / (1 + Float(e.magnification)), e) }
    /// Zooms about the fabric under the pointer, so you can move right up to it
    private func zoom(_ f: Float, _ e: NSEvent) {
        guard let s = scene else { return }
        let d = min(900, max(14, s.camera.distance * f)), k = d / s.camera.distance
        if let h = model.sim.pick(origin: s.camera.eye, dir: ray(e)) { s.camera.target = h.point + (s.camera.target - h.point) * k }
        s.camera.distance = d
    }
}
