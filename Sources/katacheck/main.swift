// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 watchan

import Foundation
import KatagamiCore
import AppKit
import Metal
import simd

// Headless checks: prints simulation figures and writes images
let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "."
var failed = 0
func check(_ ok: Bool, _ s: String) { print((ok ? "OK   " : "NG   ") + s); if !ok { failed += 1 } }
func savePNG(_ r: SceneRenderer, _ w: Int, _ h: Int, _ name: String) {
    var px = r.image(width: w, height: h)
    let ctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
    try! NSBitmapImageRep(cgImage: ctx.makeImage()!).representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out + "/" + name))
}
let R = SceneRenderer(device: MTLCreateSystemDefaultDevice()!)!
// Fabric close-ups: the same T-shirt in every preset
if CommandLine.arguments.contains("--fabrics") {
    var doc = Templates.document(BodySpec.presets[0], shirt: true, skirt: false)
    let body = Body(doc.body); R.setBody(body)
    for (k, f) in Fabric.presets.enumerated() {
        for i in doc.pieces.indices { doc.pieces[i].fabric = k }
        let mesh = ClothMesh(doc, spacing: 1.2), S = ClothSolver(doc: doc, mesh: mesh, body: body, spacing: 1.2)
        for _ in 0..<260 { S.step() }
        R.setCloth(doc, mesh); R.updateCloth(S.positions(), strain: nil, closed: true)
        R.camera = Camera(); R.camera.target = V3(0, 104, 0); R.camera.distance = 130; savePNG(R, 600, 600, "fabric_\(k)_far.png")
        R.camera.target = V3(5, 112, 9); R.camera.distance = 24; savePNG(R, 600, 600, "fabric_\(k)_near.png")
        print(f.name)
    }
    exit(0)
}
do {
    var d = Document(); d.pieces = []; d.seams = []
    let sq = [Vec2(0, 0), Vec2(20, 0), Vec2(20, 30), Vec2(0, 30)]
    _ = d.addPolygon(sq, name: "A"); _ = d.addPolygon(sq, name: "B")
    check(d.pieces.map(\.arrangement.slot) == [.front, .back], "second drawn piece starts on the back")
    // Resize a drawn piece unevenly, as happens with a mouse, then make it symmetric
    var g = d; let a = g.pieces[0].id, far = g.pieces[0].points.first { $0.p.x > 0 && $0.p.y < -1 }!
    g.movePoint(far.id, to: far.p + Vec2(6, 0.2))
    let up = g.pieces[0].points.first { $0.p.x > 0 && $0.p.y > -1 }!; g.movePoint(up.id, to: up.p + Vec2(5.8, 0))
    check(g.makeSymmetric(a) && g.isSymmetric(g.pieces[0]), "a slightly uneven piece can be made symmetric")
    var bad = d; bad.movePoint(far.id, to: far.p + Vec2(9, 0)); let was = bad.pieces
    check(!bad.makeSymmetric(a) && bad.pieces == was, "a lopsided piece is refused and left alone")
    for q in Templates.document(BodySpec.presets[0], shirt: true, skirt: true).pieces.map(\.id) {
        var t = Templates.document(BodySpec.presets[0], shirt: true, skirt: true); let k = t.pieceIndex(q)!
        if t.pieces[k].symmetric { check(t.makeSymmetric(q), "template piece \(t.pieces[k].name) stays symmetric") }
    }
    var e = Templates.document(BodySpec.presets[0], shirt: true, skirt: false)
    let src = e.pieces[0], before = e.seams, n = e.duplicate(src.id)!, c = e.pieces[e.pieceIndex(n)!]
    check(c.points.map(\.p) == src.points.map(\.p) && c.points.map(\.allowance) == src.points.map(\.allowance) && c.symmetric == src.symmetric
          && Set(c.points.map(\.id)).isDisjoint(with: src.points.map(\.id)) && e.seams == before, "duplicate copies the shape but not the seams")
}
let quick = CommandLine.arguments.contains("--quick")

for (bi, b) in BodySpec.presets.enumerated() where !quick || bi == 0 {
    let t0 = Date(); let body = Body(b)
    let g = body.measuredGirths()
    print("== \(b.name)  body built in \(String(format: "%.2f", Date().timeIntervalSince(t0))) s, vertices: \(body.verts.count)")
    check(abs(g.bust - b.bust) < 0.6 && abs(g.waist - b.waist) < 0.6 && abs(g.hip - b.hip) < 0.6, String(format: "girths: bust %.1f waist %.1f hips %.1f (requested %.0f/%.0f/%.0f)", g.bust, g.waist, g.hip, b.bust, b.waist, b.hip))
    R.setBody(body); R.camera.target.y = Float(b.height) * 0.52; R.camera.distance = Float(b.height) * 2.05
    for (name, sh, sk) in [("tshirt", true, false), ("skirt", false, true), ("both", true, true)] where bi == 0 || name == "both" {
        let doc = Templates.document(b, shirt: sh, skirt: sk)
        let t1 = Date(); let h = ProcessInfo.processInfo.environment["H"].flatMap(Double.init) ?? 1.4
        let mesh = ClothMesh(doc, spacing: h)
        let tm = Date().timeIntervalSince(t1)
        // The triangles must cover exactly the outline area
        for (k, p) in doc.pieces.enumerated() {
            let A = abs(signedArea(mesh.contour[k].map { mesh.uv[$0] }))
            let T = mesh.tri[mesh.triRange[k]].reduce(0.0) { $0 + cross2(mesh.uv[Int($1.y)] - mesh.uv[Int($1.x)], mesh.uv[Int($1.z)] - mesh.uv[Int($1.x)]) / 2 }
            if abs(A - T) > 0.01 * A { check(false, "\(p.name): outline area \(A) does not match mesh area \(T)") }
        }
        for s in doc.seams { let a = doc.edgeLength(s.a), c = doc.edgeLength(s.b); if abs(a - c) / max(a, c) > 0.1 { check(false, "seam lengths differ: \(a) / \(c)") } }
        let S = ClothSolver(doc: doc, mesh: mesh, body: body, spacing: h)
        R.setCloth(doc, mesh)
        if bi == 0 { R.updateCloth(S.positions(), strain: nil, closed: false); savePNG(R, 700, 900, "\(name)_0.png") }
        let t2 = Date(); var f = 0
        while S.seamClosure < 1 && f < 600 { S.step(); f += 1 }
        let sew = f
        for _ in 0..<300 { S.step(); f += 1 }
        let ms = Date().timeIntervalSince(t2) / Double(f) * 1000
        let st = S.strain().sorted()
        let p = S.positions()
        print(String(format: "%@: %d vertices, %d triangles, meshed in %.2f s, sewn in %d frames, %.1f ms/frame, speed %.1f cm/s, penetration %.2f cm, strain median %.3f, 99th percentile %.3f", name, mesh.uv.count, mesh.tri.count, tm, sew, ms, S.meanSpeed(), S.maxPenetration(), st[st.count / 2], st[st.count * 99 / 100]))
        check(S.seamClosure >= 1 && S.maxSeamGap() < 0.01, "seams closed")
        check(p.allSatisfy { $0.x.isFinite && $0.y.isFinite && $0.z.isFinite }, "simulation is stable")
        check(p.map(\.y).min()! > 5, String(format: "garment stays on (lowest %.1f, highest %.1f)", p.map(\.y).min()!, p.map(\.y).max()!))
        check(S.maxPenetration() < 0.5, "no penetration into the body"); check(ms < 16, "fast enough for 60 fps")
        R.updateCloth(p, strain: nil, closed: true)
        for (i, y) in [Float(0.45), 2.2, 3.6].enumerated() where bi == 0 || i == 0 { R.camera.yaw = y; savePNG(R, 700, 900, "\(bi)_\(name)_\(i + 1).png") }
        R.camera.yaw = 0.45
        if bi == 0 && name == "tshirt" {
            R.updateCloth(p, strain: S.strain(), closed: true); savePNG(R, 700, 900, "strain.png")
            // Grab the fabric, pull it forward, let go
            let i = p.indices.filter { mesh.pieceOf[$0] == 0 }.min { simd_distance(p[$0], V3(0, 85, 14)) < simd_distance(p[$1], V3(0, 85, 14)) }!
            S.grab(i, at: p[i]); S.gripTarget = p[i] + V3(0, 0, 20)
            for _ in 0..<60 { S.step() }
            let pulled = S.positions()[i].z - p[i].z
            S.release(); for _ in 0..<150 { S.step() }
            check(pulled > 8 && abs(S.positions()[i].z - p[i].z) < 5, String(format: "fabric follows a pull by %.1f cm and returns when released (%.1f cm left)", pulled, S.positions()[i].z - p[i].z))
            // Change the body while the garment is worn
            var fat = doc; fat.body.waist = 88; fat.body.bust = 98; fat.body.hip = 104
            let fb = Body(fat.body), SF = ClothSolver(doc: fat, mesh: mesh, body: fb, spacing: h, initial: S.transfer(to: mesh, oldDoc: doc, newDoc: fat))
            for _ in 0..<200 { SF.step() }
            check(SF.seamClosure >= 1 && SF.maxPenetration() < 0.5 && SF.positions().map(\.y).min()! > 50, "garment stays outside the body when the body grows")
            let s0 = S.strain().sorted(), s1 = SF.strain().sorted()
            check(s1[s1.count / 2] > s0[s0.count / 2], String(format: "a tighter fit raises strain (median %.1f%% → %.1f%%)", s0[s0.count / 2] * 100, s1[s1.count / 2] * 100))
            R.setBody(fb); R.updateCloth(SF.positions(), strain: SF.strain(), closed: true); savePNG(R, 700, 900, "fat.png"); R.setBody(body)
            // Lengthen the garment while it is worn
            var d2 = doc
            for i in [0, 1] { d2.pieces[0].points[i].p.y -= 15; d2.pieces[1].points[i].p.y -= 15 }
            let m2 = ClothMesh(d2, spacing: h), S2 = ClothSolver(doc: d2, mesh: m2, body: body, spacing: h, initial: S.transfer(to: m2, oldDoc: doc, newDoc: d2))
            for _ in 0..<200 { S2.step() }
            let lo = p.map(\.y).min()!, lo2 = S2.positions().map(\.y).min()!
            check(S2.seamClosure >= 1 && lo - lo2 > 10 && lo - lo2 < 20, String(format: "lengthening by 15 cm while worn lowers the hem by %.1f cm", lo - lo2))
        }
        if bi == 0 && name == "both" {
            for (m, n) in [(Exporter.Mode.a4Tiles, "a4.pdf"), (.onePage, "full.pdf")] { try! Exporter.pdf(doc, mode: m).write(to: URL(fileURLWithPath: out + "/" + n)) }
            let re = try! JSONDecoder().decode(Document.self, from: JSONEncoder().encode(doc)); check(re == doc, "save and load round trip")
            // A file written before fabrics had a surface
            var old = try! JSONSerialization.jsonObject(with: JSONEncoder().encode(doc)) as! [String: Any]
            old["fabrics"] = (old["fabrics"] as! [[String: Any]]).map { f in var f = f; f["surface"] = nil; return f }
            let back = try? JSONDecoder().decode(Document.self, from: JSONSerialization.data(withJSONObject: old))
            check(back == doc, "files from before fabric surfaces still open")
            var d3 = doc; let sid = doc.pieces[0].points[2].id; let before = d3.seams.count
            d3.splitEdge(sid, t: 0.4)
            check(d3.seams.count == before + 4, "all four matching armhole seams are split together")
            check(d3.seams.allSatisfy { abs(d3.edgeLength($0.a) - d3.edgeLength($0.b)) / d3.edgeLength($0.a) < 0.1 }, "seam lengths still match after the split")
            check(d3.pieces[2].points.count == 7 && d3.pieces[3].points.count == 7, "linked sleeves are split together (\(d3.pieces[2].points.count)/\(d3.pieces[3].points.count))")
            var e = doc
            let hem = doc.pieces[0].points[0].id; e.split(hem, t: 0.3)
            check(e.pieces[0].points.count == 10 && e.isSymmetric(e.pieces[0]), "splitting the hem adds two symmetric points")
            e = doc; e.movePoint(doc.pieces[0].points[2].id, to: Vec2(30, -20))
            check(e.pieces[0].points[7].p == Vec2(-30, -20), "moving a point mirrors it")
            e = doc; e.movePoint(doc.pieces[2].points[1].id, to: Vec2(12, -30))
            check(e.pieces[3].points[1].p == Vec2(-12, -30) && e.pieces[3].points[0].p == Vec2(12, -30), "editing the left sleeve updates the right one")
            e = doc; e.setEdgeLength(hem, 50); check(abs(e.edgeLength(hem) - 50) < 0.01 && e.isSymmetric(e.pieces[0]), "setting an edge length")
            e = doc; e.toggleCurve(hem); check(e.pieces[0].edgeIsCurve(0) && e.isSymmetric(e.pieces[0]), "line to curve"); e.toggleCurve(hem); check(!e.pieces[0].edgeIsCurve(0), "curve back to line")
            e = doc; e.seams.removeAll()
            e.sew(doc.pieces[0].points[1].id, doc.pieces[1].points[8].id, reversed: true)
            check(e.seams.count == 2 && e.seams.allSatisfy { s in doc.seams.contains { $0.a == s.a && $0.b == s.b && $0.reversed == s.reversed } }, "sewing one side seam also sews the other")
            e.sew(doc.pieces[2].points[2].id, doc.pieces[1].points[7].id, reversed: true)
            check(e.seams.count == 4 && e.seams.contains { $0.a == doc.pieces[3].points[2].id && $0.b == doc.pieces[1].points[2].id && !$0.reversed }, "sewing the left sleeve sews the right one in the correct direction")
        }
    }
}
print(failed == 0 ? "All checks passed" : "\(failed) check(s) failed"); exit(failed == 0 ? 0 : 1)
