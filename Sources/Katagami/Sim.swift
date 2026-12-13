// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 watchan

import Foundation
import KatagamiCore
import Metal
import simd

/// Runs the simulation on its own thread and hands the latest shape to the view
final class SimController: @unchecked Sendable {
    struct Frame { var x: [V3] = []; var strain: [Float]?; var closed = false; var meshID = -1 }
    struct Status: Equatable { var running = false, dressed = false, seam: Float = 0, vertices = 0, ms = 0.0, building = false }

    private let lock = NSCondition()
    private var pendingDoc: Document?, pendingBody: BodySpec?, wantReset = false, wantStrain = false
    private var running = false
    private var grab: (Int, V3)?, grabMove: V3?, dropGrip = false
    private var carry: (Int, V3)?           // vertex of a garment to move as it is, and how far
    private var spacing = 1.4, spacingDirty = false

    private var frame = Frame()
    private var sceneDoc = Document(), sceneMesh = ClothMesh(), sceneBody: Body?
    private var meshID = 0, bodyID = 0
    private var status = Status()
    var onStatus: ((Status) -> Void)?

    init() {
        let t = Thread { [unowned self] in self.loop() }
        t.qualityOfService = .userInteractive; t.stackSize = 8 << 20; t.start()
    }
    private func signal(_ f: () -> Void) { lock.lock(); f(); lock.signal(); lock.unlock() }
    func setDocument(_ d: Document) { signal { pendingDoc = d } }
    func setRunning(_ r: Bool) { signal { running = r } }
    func reset() { signal { wantReset = true; running = false } }
    func setStrain(_ s: Bool) { signal { wantStrain = s } }
    func setSpacing(_ s: Double) { signal { spacing = s; spacingDirty = true } }
    func beginGrab(_ i: Int, _ p: V3) { signal { grab = (i, p) } }
    func moveGrab(_ p: V3) { signal { grabMove = p } }
    func carryGarment(_ i: Int, by d: V3) { signal { carry = (i, (carry?.1 ?? .zero) + d) } }
    func endGrab() { signal { dropGrip = true } }

    /// Called by the renderer. Uploads only what changed.
    private var drawnMesh = -1, drawnBody = -1, drawnFrame = -1, frameID = 0
    func sync(_ r: SceneRenderer) {
        lock.lock()
        let f = frame, doc = sceneDoc, mesh = sceneMesh, body = sceneBody, mid = meshID, bid = bodyID, fid = frameID
        lock.unlock()
        if bid != drawnBody, let body { r.setBody(body); drawnBody = bid }
        if mid != drawnMesh { r.setCloth(doc, mesh); drawnMesh = mid; drawnFrame = -1 }
        if fid != drawnFrame, f.meshID == mid { r.updateCloth(f.x, strain: f.strain, closed: f.closed); drawnFrame = fid }
    }
    /// The piece a vertex belongs to
    func piece(of v: Int) -> Int? { lock.lock(); defer { lock.unlock() }; let m = sceneMesh; guard m.pieceOf.indices.contains(v), sceneDoc.pieces.indices.contains(m.pieceOf[v]) else { return nil }; return sceneDoc.pieces[m.pieceOf[v]].id }
    func pick(origin o: V3, dir d: V3) -> (vertex: Int, point: V3)? {
        lock.lock(); let x = frame.x, m = sceneMesh, body = sceneBody; lock.unlock()
        guard x.count == m.uv.count else { return nil }
        var best = Float.infinity, hit: (Int, V3)?
        for t in m.tri {
            let a = x[Int(t.x)], e1 = x[Int(t.y)] - a, e2 = x[Int(t.z)] - a
            let p = simd_cross(d, e2), det = simd_dot(e1, p)
            if abs(det) < 1e-9 { continue }
            let s = o - a, u = simd_dot(s, p) / det; if u < 0 || u > 1 { continue }
            let q = simd_cross(s, e1), v = simd_dot(d, q) / det; if v < 0 || u + v > 1 { continue }
            let k = simd_dot(e2, q) / det
            if k > 0 && k < best { best = k; hit = (Int(u > 0.5 ? t.y : (v > 0.5 ? t.z : t.x)), o + d * k) }
        }
        // Do not grab fabric hidden behind the body
        if let body, best.isFinite {
            var k: Float = 0
            while k < best - 1.5 { let s = body.sample(o + d * k).0; if s < 0.1 { return nil }; k += min(max(s * 0.8, 0.4), 20) }
        }
        return hit.map { (vertex: $0.0, point: $0.1) }
    }

    private func loop() {
        var doc = Document(), mesh = ClothMesh(), body: Body?, solver: ClothSolver?
        var dressed = false, lastStrain = false, gripping = false, avg = 0.0
        while true {
            lock.lock()
            while pendingDoc == nil && !wantReset && !spacingDirty && !(running && solver != nil) && wantStrain == lastStrain && carry == nil { lock.wait() }
            let nd = pendingDoc; pendingDoc = nil
            let doReset = wantReset; wantReset = false
            let sp = spacing, spd = spacingDirty; spacingDirty = false
            let run = running, strain = wantStrain
            let g = grab; grab = nil
            let gm = grabMove; grabMove = nil
            let drop = dropGrip; dropGrip = false
            let move = carry; carry = nil
            lock.unlock()
            let t0 = CFAbsoluteTimeGetCurrent()

            var remesh = spd, newBody = false, newLook = false
            let old = doc
            if let nd {
                if body == nil || (nd.sofa == nil && nd.body != doc.body) || nd.sofa != doc.sofa { publish { $0.building = true }; body = Body(for: nd); newBody = true }
                remesh = remesh || nd.fixedEdges != doc.fixedEdges || nd.pieces != doc.pieces || nd.seams != doc.seams || solver == nil
                    || nd.fabrics.count != doc.fabrics.count || !zip(nd.fabrics, doc.fabrics).allSatisfy { $0.drapesLike($1) }
                newLook = nd.fabrics != doc.fabrics
                doc = nd
            }
            guard let body else { continue }
            if doReset { dressed = false }
            if run { dressed = true }
            if remesh || doReset || newBody {
                let sp = doc.sofa == nil ? sp : sp * 2.2        // a sofa has many times the area of a garment
                let m = ClothMesh(doc, spacing: sp)
                let start = dressed && solver != nil ? solver!.transfer(to: m, oldDoc: old, newDoc: doc) : nil
                solver = ClothSolver(doc: doc, mesh: m, body: body, spacing: sp, initial: start)
                gripping = false
                mesh = m
            }
            guard let s = solver else { continue }
            if let g { s.grab(g.0, at: g.1); gripping = true }
            if let gm, gripping { s.gripTarget = gm }
            if let move, move.0 < s.count { s.translate(garmentOf: move.0, by: move.1) }
            if drop { s.release(); gripping = false }
            if run { s.step() }
            lastStrain = strain
            let x = s.positions(), e = strain ? s.strain() : nil
            lock.lock()
            if remesh || doReset || newBody || newLook { sceneDoc = doc; sceneMesh = mesh; meshID += 1 }
            if newBody { sceneBody = body; bodyID += 1 }
            frame = Frame(x: x, strain: e, closed: s.seamClosure >= 1, meshID: meshID); frameID += 1
            lock.unlock()
            let dt = CFAbsoluteTimeGetCurrent() - t0
            avg = avg * 0.9 + dt * 100
            let seam = (s.seamClosure * 50).rounded() / 50, n = s.count, isDressed = dressed, ms = run ? (avg).rounded() : 0
            publish { $0 = Status(running: run, dressed: isDressed, seam: seam, vertices: n, ms: ms) }
            if run { let rest = 1.0 / 60 - dt; if rest > 0 { Thread.sleep(forTimeInterval: rest) } }
        }
    }
    private func publish(_ f: (inout Status) -> Void) {
        var s = status; f(&s)
        if s != status { status = s; DispatchQueue.main.async { self.onStatus?(s) } }
    }
}
