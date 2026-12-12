// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 watchan

import Foundation
import KatagamiCore
import AppKit
import Metal
import simd

// 画面なしの動作確認: 着せ付けの数値と画像を出す
let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "."
var failed = 0
func check(_ ok: Bool, _ s: String) { print((ok ? "OK   " : "NG   ") + s); if !ok { failed += 1 } }
func savePNG(_ r: SceneRenderer, _ w: Int, _ h: Int, _ name: String) {
    var px = r.image(width: w, height: h)
    let ctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
    try! NSBitmapImageRep(cgImage: ctx.makeImage()!).representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out + "/" + name))
}
let R = SceneRenderer(device: MTLCreateSystemDefaultDevice()!)!
let quick = CommandLine.arguments.contains("--quick")

for (bi, b) in BodySpec.presets.enumerated() where !quick || bi == 0 {
    let t0 = Date(); let body = Body(b)
    let g = body.measuredGirths()
    print("== \(b.name)  人体生成 \(String(format: "%.2f", Date().timeIntervalSince(t0)))秒  頂点 \(body.verts.count)")
    check(abs(g.bust - b.bust) < 0.6 && abs(g.waist - b.waist) < 0.6 && abs(g.hip - b.hip) < 0.6, String(format: "採寸 胸%.1f 腰%.1f 尻%.1f (指定 %.0f/%.0f/%.0f)", g.bust, g.waist, g.hip, b.bust, b.waist, b.hip))
    R.setBody(body); R.camera.target.y = Float(b.height) * 0.52; R.camera.distance = Float(b.height) * 2.05
    for (name, sh, sk) in [("tshirt", true, false), ("skirt", false, true), ("both", true, true)] where bi == 0 || name == "both" {
        let doc = Templates.document(b, shirt: sh, skirt: sk)
        let t1 = Date(); let h = ProcessInfo.processInfo.environment["H"].flatMap(Double.init) ?? 1.4
        let mesh = ClothMesh(doc, spacing: h)
        let tm = Date().timeIntervalSince(t1)
        // 三角形分割の面積が輪郭の面積と一致するか
        for (k, p) in doc.pieces.enumerated() {
            let A = abs(signedArea(mesh.contour[k].map { mesh.uv[$0] }))
            let T = mesh.tri[mesh.triRange[k]].reduce(0.0) { $0 + cross2(mesh.uv[Int($1.y)] - mesh.uv[Int($1.x)], mesh.uv[Int($1.z)] - mesh.uv[Int($1.x)]) / 2 }
            if abs(A - T) > 0.01 * A { check(false, "\(p.name) 面積 \(A) と \(T) が不一致") }
        }
        for s in doc.seams { let a = doc.edgeLength(s.a), c = doc.edgeLength(s.b); if abs(a - c) / max(a, c) > 0.1 { check(false, "縫い目の長さ差 \(a) / \(c)") } }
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
        print(String(format: "%@: 頂点%d 三角%d 分割%.2f秒 縫合%dコマ  1コマ%.1fms  速度%.1fcm/s  めり込み%.2fcm  伸び中央%.3f 上位1%%%.3f", name, mesh.uv.count, mesh.tri.count, tm, sew, ms, S.meanSpeed(), S.maxPenetration(), st[st.count / 2], st[st.count * 99 / 100]))
        check(S.seamClosure >= 1 && S.maxSeamGap() < 0.01, "縫い目が閉じた")
        check(p.allSatisfy { $0.x.isFinite && $0.y.isFinite && $0.z.isFinite }, "発散していない")
        check(p.map(\.y).min()! > 5, String(format: "床に落ちていない (最下端 %.1f 最上端 %.1f)", p.map(\.y).min()!, p.map(\.y).max()!))
        check(S.maxPenetration() < 0.5, "体にめり込んでいない"); check(ms < 16, "60fps に間に合う")
        R.updateCloth(p, strain: nil, closed: true)
        for (i, y) in [Float(0.45), 2.2, 3.6].enumerated() where bi == 0 || i == 0 { R.camera.yaw = y; savePNG(R, 700, 900, "\(bi)_\(name)_\(i + 1).png") }
        R.camera.yaw = 0.45
        if bi == 0 && name == "tshirt" {
            R.updateCloth(p, strain: S.strain(), closed: true); savePNG(R, 700, 900, "strain.png")
            // 布をつかんで前へ引き、離す
            let i = p.indices.filter { mesh.pieceOf[$0] == 0 }.min { simd_distance(p[$0], V3(0, 85, 14)) < simd_distance(p[$1], V3(0, 85, 14)) }!
            S.grab(i, at: p[i]); S.gripTarget = p[i] + V3(0, 0, 20)
            for _ in 0..<60 { S.step() }
            let pulled = S.positions()[i].z - p[i].z
            S.release(); for _ in 0..<150 { S.step() }
            check(pulled > 8 && abs(S.positions()[i].z - p[i].z) < 5, String(format: "布を引くと %.1fcm 動き、離すと戻る (残り %.1fcm)", pulled, S.positions()[i].z - p[i].z))
            // 着たまま体型を変える
            var fat = doc; fat.body.waist = 88; fat.body.bust = 98; fat.body.hip = 104
            let fb = Body(fat.body), SF = ClothSolver(doc: fat, mesh: mesh, body: fb, spacing: h, initial: S.transfer(to: mesh, oldDoc: doc, newDoc: fat))
            for _ in 0..<200 { SF.step() }
            check(SF.seamClosure >= 1 && SF.maxPenetration() < 0.5 && SF.positions().map(\.y).min()! > 50, "着たまま体型を大きくしても体の外にある")
            let s0 = S.strain().sorted(), s1 = SF.strain().sorted()
            check(s1[s1.count / 2] > s0[s0.count / 2], String(format: "きつくなると伸び表示が増える (中央値 %.1f%% → %.1f%%)", s0[s0.count / 2] * 100, s1[s1.count / 2] * 100))
            R.setBody(fb); R.updateCloth(SF.positions(), strain: SF.strain(), closed: true); savePNG(R, 700, 900, "fat.png"); R.setBody(body)
            // 着たまま丈を伸ばす
            var d2 = doc
            for i in [0, 1] { d2.pieces[0].points[i].p.y -= 15; d2.pieces[1].points[i].p.y -= 15 }
            let m2 = ClothMesh(d2, spacing: h), S2 = ClothSolver(doc: d2, mesh: m2, body: body, spacing: h, initial: S.transfer(to: m2, oldDoc: doc, newDoc: d2))
            for _ in 0..<200 { S2.step() }
            let lo = p.map(\.y).min()!, lo2 = S2.positions().map(\.y).min()!
            check(S2.seamClosure >= 1 && lo - lo2 > 10 && lo - lo2 < 20, String(format: "着たまま丈+15cm → 裾が%.1fcm下がる", lo - lo2))
        }
        if bi == 0 && name == "both" {
            for (m, n) in [(Exporter.Mode.a4Tiles, "a4.pdf"), (.onePage, "full.pdf")] { try! Exporter.pdf(doc, mode: m).write(to: URL(fileURLWithPath: out + "/" + n)) }
            let re = try! JSONDecoder().decode(Document.self, from: JSONEncoder().encode(doc)); check(re == doc, "保存→読み込みで一致")
            var d3 = doc; let sid = doc.pieces[0].points[2].id; let before = d3.seams.count
            d3.splitEdge(sid, t: 0.4)
            check(d3.seams.count == before + 4, "対称・連動する袖ぐり 4 か所の縫い目がそろって分かれる")
            check(d3.seams.allSatisfy { abs(d3.edgeLength($0.a) - d3.edgeLength($0.b)) / d3.edgeLength($0.a) < 0.1 }, "分割後も縫い目の長さが合う")
            check(d3.pieces[2].points.count == 7 && d3.pieces[3].points.count == 7, "左右連動の袖も同時に分かれる (\(d3.pieces[2].points.count)/\(d3.pieces[3].points.count))")
            var e = doc
            let hem = doc.pieces[0].points[0].id; e.split(hem, t: 0.3)
            check(e.pieces[0].points.count == 10 && e.isSymmetric(e.pieces[0]), "裾の分割で左右対称に 2 点入る")
            e = doc; e.movePoint(doc.pieces[0].points[2].id, to: Vec2(30, -20))
            check(e.pieces[0].points[7].p == Vec2(-30, -20), "左右対称の点の移動")
            e = doc; e.movePoint(doc.pieces[2].points[1].id, to: Vec2(12, -30))
            check(e.pieces[3].points[1].p == Vec2(-12, -30) && e.pieces[3].points[0].p == Vec2(12, -30), "左袖の編集が右袖へ届く")
            e = doc; e.setEdgeLength(hem, 50); check(abs(e.edgeLength(hem) - 50) < 0.01 && e.isSymmetric(e.pieces[0]), "辺の長さ指定")
            e = doc; e.toggleCurve(hem); check(e.pieces[0].edgeIsCurve(0) && e.isSymmetric(e.pieces[0]), "曲線化"); e.toggleCurve(hem); check(!e.pieces[0].edgeIsCurve(0), "直線に戻す")
            e = doc; e.seams.removeAll()
            e.sew(doc.pieces[0].points[1].id, doc.pieces[1].points[8].id, reversed: true)
            check(e.seams.count == 2 && e.seams.allSatisfy { s in doc.seams.contains { $0.a == s.a && $0.b == s.b && $0.reversed == s.reversed } }, "片脇を縫うと反対の脇も縫われる")
            e.sew(doc.pieces[2].points[2].id, doc.pieces[1].points[7].id, reversed: true)
            check(e.seams.count == 4 && e.seams.contains { $0.a == doc.pieces[3].points[2].id && $0.b == doc.pieces[1].points[2].id && !$0.reversed }, "左袖を縫うと右袖も正しい向きで縫われる")
        }
    }
}
print(failed == 0 ? "すべて合格" : "\(failed) 件 不合格"); exit(failed == 0 ? 0 : 1)
