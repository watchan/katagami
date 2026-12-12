// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 watchan

import Foundation
import AppKit
import simd

/// Full-scale pattern PDF
public enum Exporter {
    public enum Mode { case a4Tiles, onePage }
    static let pt = 72.0 / 2.54      // 1cm
    static let tile = Vec2(19, 27), margin = Vec2(1, 1.35)

    struct Placed { var piece: Piece; var offset: Vec2; var cut: [Vec2] }

    /// Lays out the pieces without overlap. The origin is the top left and the layout grows downwards.
    static func layout(_ doc: Document, width: Double) -> (items: [Placed], size: Vec2) {
        var items: [(Placed, Vec2, Vec2)] = []
        for p in doc.pieces {
            // Print only one of each linked pair
            if let l = p.link, let a = doc.pieceIndex(l), let b = doc.pieceIndex(p.id), a < b { continue }
            var c = doc.cutLine(of: p)
            if onFold(p) { c = rightHalf(c) }
            var lo = Vec2(repeating: .infinity), hi = Vec2(repeating: -.infinity)
            for q in c { lo = simd_min(lo, q); hi = simd_max(hi, q) }
            items.append((Placed(piece: p, offset: .zero, cut: c), lo, hi))
        }
        items.sort { $0.2.y - $0.1.y > $1.2.y - $1.1.y }
        let limit = max(width, items.map { $0.2.x - $0.1.x }.max() ?? 0)
        // Shelf packing. Space above the first shelf is reserved for the scale check.
        struct Shelf { var y: Double, h: Double, x: Double }
        var shelves: [Shelf] = [], out: [Placed] = [], W = 0.0, bottom = 4.5
        for (p, lo, hi) in items {
            let s = hi - lo
            var k = shelves.firstIndex { $0.x + s.x <= limit + 1e-6 && s.y <= $0.h + 1e-6 }
            if k == nil { shelves.append(Shelf(y: bottom, h: s.y, x: 0)); bottom += s.y + 1; k = shelves.count - 1 }
            var q = p; q.offset = Vec2(shelves[k!].x - lo.x, -shelves[k!].y - hi.y)
            shelves[k!].x += s.x + 1; W = max(W, shelves[k!].x - 1)
            out.append(q)
        }
        return (out, Vec2(max(W, 12), max(bottom - 1, 5)))
    }

    static func onFold(_ p: Piece) -> Bool { p.symmetric && p.link == nil }
    static func rightHalf(_ p: [Vec2]) -> [Vec2] {
        var out: [Vec2] = []
        for i in p.indices {
            let a = p[i], b = p[(i + 1) % p.count]
            if a.x >= 0 { out.append(a) }
            if (a.x >= 0) != (b.x >= 0) { out.append(a + (b - a) * (a.x / (a.x - b.x))) }
        }
        return out
    }

    public static func pageCount(_ doc: Document) -> Int {
        let s = layout(doc, width: tile.x * 4).size
        return Int(ceil(s.x / tile.x)) * Int(ceil(s.y / tile.y))
    }

    public static func pdf(_ doc: Document, mode: Mode) -> Data {
        let data = NSMutableData()
        let (items, size) = layout(doc, width: mode == .a4Tiles ? tile.x * 4 : 140)
        let a4 = mode == .a4Tiles
        let pageCm = a4 ? Vec2(21, 29.7) : size + margin * 2
        var box = CGRect(x: 0, y: 0, width: pageCm.x * pt, height: pageCm.y * pt)
        guard let ctx = CGContext(consumer: CGDataConsumer(data: data as CFMutableData)!, mediaBox: &box, nil) else { return Data() }
        let cols = a4 ? Int(ceil(size.x / tile.x)) : 1, rows = a4 ? Int(ceil(size.y / tile.y)) : 1
        for r in 0..<rows { for c in 0..<cols {
            ctx.beginPDFPage(nil)
            ctx.scaleBy(x: pt, y: pt)
            let area = a4 ? tile : size
            ctx.saveGState()
            ctx.clip(to: CGRect(x: margin.x, y: margin.y, width: area.x, height: area.y))
            ctx.translateBy(x: margin.x - Double(c) * tile.x, y: margin.y + area.y + Double(r) * tile.y)
            draw(ctx, doc, items)
            ctx.restoreGState()
            if a4 {
                ctx.setStrokeColor(gray: 0.6, alpha: 1); ctx.setLineWidth(0.015)
                ctx.stroke(CGRect(x: margin.x, y: margin.y, width: tile.x, height: tile.y))
                let m = CGPoint(x: margin.x + tile.x / 2, y: margin.y + tile.y / 2), x1 = margin.x + tile.x, y1 = margin.y + tile.y
                ctx.setFillColor(gray: 0.35, alpha: 1)
                for (q, inside) in [(CGPoint(x: margin.x, y: m.y), c > 0), (CGPoint(x: x1, y: m.y), c < cols - 1), (CGPoint(x: m.x, y: margin.y), r < rows - 1), (CGPoint(x: m.x, y: y1), r > 0)] where inside {
                    ctx.move(to: CGPoint(x: q.x - 0.3, y: q.y)); ctx.addLine(to: CGPoint(x: q.x, y: q.y + 0.3))
                    ctx.addLine(to: CGPoint(x: q.x + 0.3, y: q.y)); ctx.addLine(to: CGPoint(x: q.x, y: q.y - 0.3)); ctx.closePath(); ctx.fillPath()
                }
                text(ctx, "Row \(r + 1), column \(c + 1)  (of \(rows) × \(cols))   Trim along the frame and tape with the ◆ marks matched", Vec2(margin.x, 0.6), 0.32, center: false)
            }
            ctx.endPDFPage()
        } }
        ctx.closePDF()
        return data as Data
    }

    static func text(_ ctx: CGContext, _ s: String, _ p: Vec2, _ size: Double, center: Bool = true, gray: CGFloat = 0.1) {
        let a = NSAttributedString(string: s, attributes: [.font: NSFont.systemFont(ofSize: 10), .foregroundColor: NSColor(white: gray, alpha: 1)])
        let line = CTLineCreateWithAttributedString(a), w = CTLineGetTypographicBounds(line, nil, nil, nil), k = size / 10 * 1.3
        ctx.saveGState()
        ctx.translateBy(x: p.x - (center ? w * k / 2 : 0), y: p.y); ctx.scaleBy(x: k, y: k)
        ctx.textMatrix = .identity; ctx.textPosition = .zero
        CTLineDraw(line, ctx)
        ctx.restoreGState()
    }

    public static func seamLabel(_ i: Int) -> String { i < 26 ? String(UnicodeScalar(65 + i)!) : String(UnicodeScalar(65 + i % 26)!) + "\(i / 26)" }

    static func draw(_ ctx: CGContext, _ doc: Document, _ items: [Placed]) {
        // Print scale check
        ctx.setStrokeColor(gray: 0, alpha: 1); ctx.setLineWidth(0.03); ctx.setLineDash(phase: 0, lengths: [])
        ctx.stroke(CGRect(x: 0.3, y: -3.3, width: 3, height: 3))
        text(ctx, "3cm × 3cm", Vec2(1.8, -1.9), 0.3)
        text(ctx, "Print at 100% and check that the square measures 3 cm.", Vec2(3.7, -1.6), 0.28, center: false)
        text(ctx, "Solid: cutting line.  Dashed: stitching line.  Sew matching letters together.", Vec2(3.7, -2.2), 0.28, center: false)
        let labels = doc.seamLabels()
        for it in items {
            let p = it.piece, n = p.points.count, half = onFold(p)
            ctx.saveGState(); ctx.translateBy(x: it.offset.x, y: it.offset.y)
            ctx.setLineJoin(.round)
            path(ctx, it.cut); ctx.setStrokeColor(gray: 0, alpha: 1); ctx.setLineWidth(0.06); ctx.strokePath()
            ctx.saveGState()
            if half { ctx.clip(to: CGRect(x: 0, y: -1000, width: 1000, height: 2000)) }
            path(ctx, (0..<n).flatMap { p.edge($0).flatten(48).dropLast() })
            ctx.setLineWidth(0.03); ctx.setLineDash(phase: 0, lengths: [0.35, 0.2]); ctx.strokePath(); ctx.setLineDash(phase: 0, lengths: [])
            ctx.restoreGState(); ctx.setLineWidth(0.03)
            var b = p.bounds; if half { b.min.x = 0 }
            let mid = (b.min + b.max) / 2
            let area = signedArea((0..<n).map { p.points[$0].p }) >= 0 ? 1.0 : -1.0
            for i in 0..<n {
                for (si, s) in doc.seams.enumerated() where s.a == p.points[i].id || s.b == p.points[i].id {
                    let e = p.edge(i)
                    var t = e.parameter(atLengthRatio: 0.5)
                    // Move the label onto the printed half when an edge crosses the fold
                    if half && abs(e.at(t).x) < 0.01 { t = e.parameter(atLengthRatio: e.a.x > 0 ? 0.25 : 0.75) }
                    let m = e.at(t)
                    if half && m.x < -0.01 { continue }
                    let d = simd_normalize(e.at(min(1, t + 0.01)) - e.at(max(0, t - 0.01))), nrm = Vec2(d.y, -d.x) * area
                    let q = m - nrm * 0.65
                    text(ctx, seamLabel(labels[si]), Vec2(q.x, q.y - 0.15), 0.36)
                    if e.length > 6 {     // notch
                        let w = p.points[i].allowance
                        ctx.move(to: CGPoint(x: m.x, y: m.y)); ctx.addLine(to: CGPoint(x: m.x + nrm.x * w, y: m.y + nrm.y * w)); ctx.strokePath()
                    }
                }
            }
            let hgt = b.max.y - b.min.y
            let fs = min(0.7, hgt * 0.18)
            let q = max(1, p.copies ?? 1), wide = (b.max.x - b.min.x) * 0.9, note = p.link != nil ? "  —  Cut \(2 * q) (\(q) mirrored)" : "  —  Cut \(q)" + (half ? " on fold" : "")
            let label = p.name + note, size = min(fs, wide / Double(label.count) / 0.85)
            text(ctx, label, Vec2(mid.x, mid.y - size * 0.3), size)
            if half {
                // Fold line: place on the folded edge of the fabric
                let ys = it.cut.filter { abs($0.x) < 1e-6 }.map(\.y)
                if let y0 = ys.min(), let y1 = ys.max() {
                    ctx.setStrokeColor(gray: 1, alpha: 1); ctx.setLineWidth(0.08); ctx.move(to: CGPoint(x: 0, y: y0)); ctx.addLine(to: CGPoint(x: 0, y: y1)); ctx.strokePath()
                    ctx.setStrokeColor(gray: 0, alpha: 1); ctx.setLineWidth(0.05); ctx.setLineDash(phase: 0, lengths: [1.0, 0.2, 0.2, 0.2])
                    ctx.move(to: CGPoint(x: 0, y: y0)); ctx.addLine(to: CGPoint(x: 0, y: y1)); ctx.strokePath()
                    ctx.setLineDash(phase: 0, lengths: []); ctx.setLineWidth(0.03)
                    text(ctx, "FOLD", Vec2(0.9, y0 + (y1 - y0) * 0.5 - 0.15), min(0.45, (y1 - y0) * 0.3))
                }
            }
            if hgt > 6 {        // grainline
                let x = mid.x + min(6, (b.max.x - b.min.x) * 0.18), h = min(8, hgt * 0.22), y = mid.y - h * 1.3
                ctx.move(to: CGPoint(x: x, y: y - h / 2)); ctx.addLine(to: CGPoint(x: x, y: y + h / 2))
                for m in [1.0, -1] { for s in [-0.3, 0.3] { ctx.move(to: CGPoint(x: x, y: y + m * h / 2)); ctx.addLine(to: CGPoint(x: x + s, y: y + m * (h / 2 - 0.5))) } }
                ctx.strokePath()
                text(ctx, "GRAIN", Vec2(x + 0.9, y), 0.28)
            }
            ctx.restoreGState()
        }
    }
    static func path(_ ctx: CGContext, _ p: [Vec2]) {
        guard let f = p.first else { return }
        ctx.beginPath(); ctx.move(to: CGPoint(x: f.x, y: f.y)); for q in p.dropFirst() { ctx.addLine(to: CGPoint(x: q.x, y: q.y)) }; ctx.closePath()
    }
}
