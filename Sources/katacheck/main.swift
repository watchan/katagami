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
// Garments laid flat on a table: katacheck <folder> --flat
if CommandLine.arguments.contains("--flat") {
    let doc = Templates.childSet(BodySpec.children[2]), t0 = Date(), (mesh, p, S) = FlatLay.sew(doc)
    let st = S.strain().sorted()
    print(String(format: "%d vertices, %.0f s, closed %.2f, gap %.3f, speed %.2f, strain 99%% %.3f", mesh.uv.count, Date().timeIntervalSince(t0), S.seamClosure, S.maxSeamGap(), S.meanSpeed(), st[st.count * 99 / 100]), "height", p.map(\.y).max()!)
    R.showBody = false; R.setCloth(doc, mesh); R.updateCloth(p, strain: nil, closed: true); R.camera = Camera(); R.camera.target = V3(0, 0, 18); R.camera.pitch = 1.5; R.camera.yaw = 0; R.camera.distance = 150
    savePNG(R, 1500, 1000, "flat.png")
    let t1 = Date(), n = ProcessInfo.processInfo.environment["EXPOSURES"].flatMap(Int.init) ?? 40
    if let im = ProductShot.render(doc, mesh: mesh, positions: p, exposures: n) { try! NSBitmapImageRep(cgImage: im).representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out + "/product.png")); print("picture in", Date().timeIntervalSince(t1), "s") }
    exit(0)
}
// Child's T-shirt and shorts: katacheck <folder> --set [height]
if let i = CommandLine.arguments.firstIndex(of: "--set") {
    let want = CommandLine.arguments.count > i + 1 ? Double(CommandLine.arguments[i + 1]) : nil
    for s in BodySpec.children where want == nil || s.height == want {
        let doc = Templates.childSet(s), body = Body(s), h = 1.2, mesh = ClothMesh(doc, spacing: h), S = ClothSolver(doc: doc, mesh: mesh, body: body, spacing: h)
        R.setBody(body); R.setCloth(doc, mesh); R.camera = Camera(); R.camera.target = V3(0, Float(s.height) * 0.5, 0); R.camera.distance = Float(s.height) * 1.9
        R.updateCloth(S.positions(), strain: nil, closed: false); savePNG(R, 600, 900, "set_\(Int(s.height))_0.png")
        var f = 0; while S.seamClosure < 1 && f < 900 { S.step(); f += 1; if f % 60 == 0 && want != nil { R.updateCloth(S.positions(), strain: nil, closed: false); savePNG(R, 600, 900, "set_f\(f).png") } }
        for _ in 0..<240 { S.step() }
        R.updateCloth(S.positions(), strain: nil, closed: true); savePNG(R, 600, 900, "set_fit.png"); R.camera.yaw += .pi; savePNG(R, 600, 900, "set_fitb.png"); R.camera.yaw = 0.45; print("after sewing: penetration", S.maxPenetration(), "lowest", S.positions().map(\.y).min()!)
        for _ in 0..<120 { S.step() }
        let st = S.strain().sorted(), p = S.positions()
        print(s.name, String(format: "%d vertices, sewn in %d, gap %.3f, penetration %.2f, speed %.1f, strain median %.3f 99%% %.3f, y %.1f...%.1f", mesh.uv.count, f, S.maxSeamGap(), S.maxPenetration(), S.meanSpeed(), st[st.count / 2], st[st.count * 99 / 100], p.map(\.y).min()!, p.map(\.y).max()!))
        let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try! enc.encode(doc).write(to: URL(fileURLWithPath: out + "/set_\(Int(s.height)).katagami"))
        try! Exporter.pdf(doc, mode: .a4Tiles).write(to: URL(fileURLWithPath: out + "/set_\(Int(s.height))_a4.pdf"))
        try! Exporter.pdf(doc, mode: .onePage).write(to: URL(fileURLWithPath: out + "/set_\(Int(s.height))_full.pdf"))
        for q in doc.seams { let a = doc.edgeLength(q.a), b = doc.edgeLength(q.b); if abs(a - b) / max(a, b) > 0.03 { print("   seam", String(format: "%.1f / %.1f", a, b)) } }
        R.setBody(S.body); R.updateCloth(p, strain: nil, closed: true); savePNG(R, 600, 900, "set_\(Int(s.height))_1.png"); R.camera.yaw += .pi; savePNG(R, 600, 900, "set_\(Int(s.height))_2.png"); R.camera.yaw = 0.45
        R.updateCloth(p, strain: S.strain(), closed: true); savePNG(R, 600, 900, "set_\(Int(s.height))_3.png")
    }
    exit(0)
}
/// Fits the covers on the sofa and returns the solver once everything has settled
func fitSofa(_ s: SofaSpec, spacing h: Double) -> (SofaDraft, ClothMesh, ClothSolver, Body, Int) {
    let d = Templates.sofa(s), body = Body(for: d.document), mesh = ClothMesh(d.document, spacing: h)
    let S = ClothSolver(doc: d.document, mesh: mesh, body: body, spacing: h); var f = 0
    while S.seamClosure < 1 && f < 600 { S.step(); f += 1 }
    for _ in 0..<240 { S.step() }
    return (d, mesh, S, body, f)
}
func sofaCamera(_ s: SofaSpec, assembled: Bool) { R.camera = Camera(); R.sceneRadius = 230; R.camera.target = V3(0, assembled ? 38 : 58, 0); R.camera.distance = assembled ? 480 : 640; R.camera.pitch = 0.42; R.camera.yaw = 0.5 }
// Sofa covers: katacheck <folder> --sofa [measurements.json]
if let i = CommandLine.arguments.firstIndex(of: "--sofa") {
    struct Input: Decodable { var names: [String: String]? }
    var s = SofaSpec(), names: [String: String] = [:]
    if CommandLine.arguments.count > i + 1 {
        // Anything missing from the file keeps its default
        let data = try! Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[i + 1]))
        var base = try! JSONSerialization.jsonObject(with: JSONEncoder().encode(s)) as! [String: Any]
        for (k, v) in try! JSONSerialization.jsonObject(with: data) as! [String: Any] where k != "names" { precondition(base[k] != nil, "unknown measurement: \(k)"); base[k] = v }
        s = try! JSONDecoder().decode(SofaSpec.self, from: JSONSerialization.data(withJSONObject: base))
        names = try! JSONDecoder().decode(Input.self, from: data).names ?? [:]
    }
    if let p = s.problem { print(p); exit(1) }
    let (d, mesh, S, body, f) = fitSofa(s, spacing: 3)
    let x = S.positions(), st = S.strain().sorted()
    print(String(format: "%d vertices, sewn in %d frames, gap %.3f, penetration %.2f, speed %.2f, strain 1%% %.3f median %.3f 99%% %.3f", mesh.uv.count, f, S.maxSeamGap(), S.maxPenetration(), S.meanSpeed(), st[st.count / 100], st[st.count / 2], st[st.count * 99 / 100]))
    R.setBody(body); R.setCloth(d.document, mesh)
    R.updateCloth(ClothSolver.arranged(doc: d.document, mesh: mesh, body: body), strain: nil, closed: false); sofaCamera(s, assembled: false); savePNG(R, 1500, 1000, "sofa_start.png")
    R.updateCloth(x, strain: nil, closed: true); savePNG(R, 1500, 1000, "sofa_parts.png")
    R.camera.yaw = 0.5 + .pi; savePNG(R, 1500, 1000, "sofa_parts_back.png"); R.camera.yaw = 0.5
    R.updateCloth(x, strain: S.strain(), closed: true); savePNG(R, 1500, 1000, "sofa_strain.png")
    let hidden = Set(d.document.pieces.indices.filter { d.document.pieces[$0].name.hasPrefix("Pull-Out") })
    let together = x.indices.map { hidden.contains(mesh.pieceOf[$0]) ? V3(0, -500, 0) : x[$0] + d.assemble[mesh.pieceOf[$0]] }
    R.showBody = false; R.updateCloth(together, strain: nil, closed: true); sofaCamera(s, assembled: true); savePNG(R, 1500, 1000, "sofa_assembled.png")
    var doc = d.document
    for k in doc.pieces.indices { for (a, b) in names.sorted(by: { $0.key.count > $1.key.count }) { doc.pieces[k].name = doc.pieces[k].name.replacingOccurrences(of: a, with: b) } }
    let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]
    try! enc.encode(doc).write(to: URL(fileURLWithPath: out + "/sofa.katagami"))
    // Only the curved end panels need a printed pattern; the rest can be drawn on the fabric with a ruler
    // All six have the same shape, so one is enough
    var ends = doc; ends.pieces = Array(doc.pieces.filter { $0.link != nil }.prefix(2)); for i in ends.pieces.indices { ends.pieces[i].copies = 3 }
    if let n = names[" End"] { ends.pieces[0].name = n.trimmingCharacters(in: .whitespaces) }
    try! Exporter.pdf(ends, mode: .a4Tiles).write(to: URL(fileURLWithPath: out + "/sofa_ends_a4.pdf"))
    try! Exporter.pdf(doc, mode: .onePage).write(to: URL(fileURLWithPath: out + "/sofa_full.pdf"))
    let labels = doc.seamLabels()
    let list: [[String: Any]] = doc.pieces.map { p in
        func xy(_ q: [Vec2]) -> [[Double]] { q.map { [$0.x, $0.y] } }
        return ["name": p.name, "copies": p.copies ?? 1, "linked": p.link ?? 0, "id": p.id, "cut": xy(doc.cutLine(of: p)), "stitch": xy(p.points.indices.flatMap { p.edge($0).flatten(24).dropLast() }),
                "edges": p.points.indices.map { i in ["length": p.edge(i).length, "allowance": p.points[i].allowance, "a": [p.edge(i).a.x, p.edge(i).a.y], "b": [p.edge(i).d.x, p.edge(i).d.y],
                    "seams": doc.seams.indices.filter { doc.seams[$0].a == p.points[i].id || doc.seams[$0].b == p.points[i].id }.map { Exporter.seamLabel(labels[$0]) }] as [String: Any] }]
    }
    try! JSONSerialization.data(withJSONObject: list, options: [.prettyPrinted, .sortedKeys]).write(to: URL(fileURLWithPath: out + "/sofa_pieces.json"))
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

do {        // the layer, not the starting distance, decides which garment is worn on the outside
    let body = Body(BodySpec.presets[0])
    for outer in ["shirt", "skirt"] {
        var d = Templates.document(BodySpec.presets[0], shirt: true, skirt: true)
        func skirt(_ k: Int) -> Bool { [.skirtFront, .skirtBack, .waist].contains(d.pieces[k].arrangement.slot) }
        let one = d.pieces.indices.first { skirt($0) == (outer == "skirt") }!; d.pieces[one].arrangement.layer = 2       // one piece is enough
        let m = ClothMesh(d, spacing: 2.4), S = ClothSolver(doc: d, mesh: m, body: body, spacing: 2.4)
        var f = 0; while S.seamClosure < 1 && f < 1200 { S.step(); f += 1 }; for _ in 0..<200 { S.step() }
        let x = S.positions(), a = x.indices.filter { !skirt(m.pieceOf[$0]) }, b = x.indices.filter { skirt(m.pieceOf[$0]) }; var out = 0, all = 0
        for i in a { let o = b.min { simd_distance_squared(x[$0], x[i]) < simd_distance_squared(x[$1], x[i]) }!; if simd_distance(x[o], x[i]) < 2.4 { all += 1; if (body.sample(x[i]).0 > body.sample(x[o]).0) == (outer == "shirt") { out += 1 } } }
        check(all > 30 && Double(out) > 0.9 * Double(all), "layer 2 \(outer) is worn on the outside (\(out) of \(all))")
        // Moved while stopped: the whole garment goes along stiffly, and nothing else does
        let before = S.positions(), by = V3(3, 1, 2); S.translate(garmentOf: a[0], by: by)
        let after = S.positions(), own = Set(a)
        let stiff = before.indices.allSatisfy { simd_distance(after[$0] - before[$0], own.contains($0) ? by : .zero) < 1e-3 }
        S.translate(garmentOf: a[0], by: -by); check(stiff, "a garment moves in one piece while stopped")
        // Pulling on the garment on top must not pick up the one below
        let top = outer == "shirt" ? a : b, low = outer == "shirt" ? b : a
        if let i = top.first(where: { i in low.contains { simd_distance_squared(x[$0], x[i]) < 5 } }) {
            S.grab(i, at: x[i]); let held = Set(S.gripVertices); S.release()
            check(held.contains(i) && held.count > 1 && held.isDisjoint(with: low), "grabbing the \(outer) leaves the garment below alone (\(held.count) points)")
        } else { check(false, "the garments overlap") }
    }
}

do {
    var right = SofaSpec(); right.chaiseOnLeft = false
    var other = SofaSpec(); other.width = 260; other.frameBase = 18; other.frameTop = 14; other.frameHeight = 72; other.chaiseDepth = 165; other.seatThickness = 20; other.ease = 2
    for (name, s) in [("sofa", SofaSpec()), ("sofa, chaise on the right", right), ("larger sofa", other)] {
        let (d, mesh, S, body, _) = fitSofa(s, spacing: 4), doc = d.document, p = S.positions(), st = S.strain().sorted()
        check(s.problem == nil && doc.seams.allSatisfy { abs(doc.edgeLength($0.a) - doc.edgeLength($0.b)) < 0.01 }, "\(name): sewn edges have equal lengths")
        check(S.seamClosure >= 1 && S.maxSeamGap() < 0.01 && S.maxPenetration() < 0.5, "\(name): seams closed outside the form")
        check(st[st.count * 99 / 100] < 0.03, String(format: "%@: nothing is tight (99th percentile %.1f%%)", name, st[st.count * 99 / 100] * 100))
        // Every cover stays on its part and faces outwards
        for (k, q) in doc.pieces.enumerated() {
            let m = mesh.range[k].map { abs(body.sample(p[$0]).0) }.sorted()
            let lim: Float = q.name.contains("Cushion") ? 4 : 3       // loose hems hang up to this far away
            if m[m.count * 95 / 100] > lim { check(false, "\(name): \(q.name) sits \(m[m.count * 95 / 100]) cm off the form") }
            var out: Float = 0
            for t in mesh.tri[mesh.triRange[k]] { let a = p[Int(t.x)], b = p[Int(t.y)], c = p[Int(t.z)]; out += simd_dot(simd_cross(b - a, c - a), body.sample((a + b + c) / 3).1) }
            if out <= 0 { check(false, "\(name): \(q.name) is inside out") }
        }
        // Cutting "on fold" only works when both halves have the same cutting line
        for q in doc.pieces where q.symmetric && q.link == nil {
            let c = doc.cutLine(of: q); let same = c.allSatisfy { v in c.contains { simd_distance($0, v * Vec2(-1, 1)) < 0.01 } }
            if !same { check(false, "\(name): \(q.name) cannot be cut on the fold") }
        }
        let box = doc.cutLine(of: doc.pieces[0]), w = box.map(\.x).max()!, deep = box.map(\.y).min()!
        check(box.contains { simd_distance($0, Vec2(w, deep)) < 0.01 }, "\(name): hems have square corners")
        // Pieces do not overlap on the pattern board
        func area(_ q: Piece) -> (Vec2, Vec2) { let c = doc.cutLine(of: q).map { $0 + q.board }; return (c.reduce(c[0]) { simd_min($0, $1) }, c.reduce(c[0]) { simd_max($0, $1) }) }
        for i in doc.pieces.indices { for j in 0..<i {
            let a = area(doc.pieces[i]), b = area(doc.pieces[j])
            if a.0.x < b.1.x && b.0.x < a.1.x && a.0.y < b.1.y && b.0.y < a.1.y { check(false, "\(name): \(doc.pieces[i].name) overlaps \(doc.pieces[j].name) on the board") }
        } }
        // Loose edges are turned under, sewn edges get a plain seam allowance
        let sewn = Set(doc.seams.flatMap { [$0.a, $0.b] })
        check(doc.pieces.allSatisfy { $0.points.allSatisfy { sewn.contains($0.id) == ($0.allowance < 5) } || $0.name.contains("Front") || $0.name.contains("Side") }, "\(name): loose edges have a hem, sewn edges do not")
        let re = try! JSONDecoder().decode(Document.self, from: JSONEncoder().encode(doc)); check(re == doc, "\(name): save and load round trip")
    }
    var bad = SofaSpec(); bad.seatWidth = 200; check(bad.problem != nil, "impossible sofa measurements are reported")
}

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
        for s in doc.seams { let a = doc.edgeLength(s.a), c = doc.edgeLength(s.b); let rib = [s.a, s.b].contains { e in doc.locate(edge: e).map { [.neck, .waist].contains(doc.pieces[$0.piece].arrangement.slot) } ?? false }; if abs(a - c) / max(a, c) > (rib ? 0.2 : 0.1) { check(false, "seam lengths differ: \(a) / \(c)") } }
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
