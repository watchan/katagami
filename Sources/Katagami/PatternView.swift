// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 watchan

import SwiftUI
import KatagamiCore
import simd

struct PatternView: NSViewRepresentable {
    @ObservedObject var model: AppModel
    func makeNSView(context: Context) -> PatternCanvas { PatternCanvas(model) }
    func updateNSView(_ v: PatternCanvas, context: Context) {
        if v.fitSeen != model.fitRequest { v.fitSeen = model.fitRequest; v.fit() }
        v.needsDisplay = true
    }
}

final class PatternCanvas: NSView {
    let model: AppModel
    var fitSeen = -1
    private var scale = 6.0, offset = Vec2(100, 400)
    private var hover: Vec2?, fitPending = false, autoFit = true
    private enum Drag { case none, pan(Vec2, Vec2), point(Int, Vec2, Vec2), handle(Int, Bool), piece(Int, Vec2, Vec2), rect(Vec2, Vec2) }
    private var drag = Drag.none
    /// Where the button went down, until the pointer has clearly moved. Keeps a click from nudging things.
    private var pressed: NSPoint?

    init(_ m: AppModel) { model = m; super.init(frame: .zero); wantsLayer = true; layer?.masksToBounds = true }
    required init?(coder: NSCoder) { fatalError() }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func updateTrackingAreas() {
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow], owner: self))
    }
    override func setFrameSize(_ s: NSSize) { super.setFrameSize(s); if fitPending || autoFit { fit() } }

    private func S(_ p: Vec2) -> CGPoint { CGPoint(x: p.x * scale + offset.x, y: p.y * scale + offset.y) }
    private func W(_ e: NSEvent) -> Vec2 { let p = convert(e.locationInWindow, from: nil); return (Vec2(p.x, p.y) - offset) / scale }
    func fit() {
        guard bounds.width > 50, !model.doc.pieces.isEmpty else { fitPending = true; return }
        fitPending = false; autoFit = true
        var lo = Vec2(repeating: .infinity), hi = -lo
        for p in model.doc.pieces { let b = p.bounds; lo = simd_min(lo, b.min + p.board); hi = simd_max(hi, b.max + p.board) }
        let s = hi - lo + Vec2(12, 12)
        scale = min(bounds.width / s.x, (bounds.height - 40) / s.y)
        offset = Vec2(bounds.width / 2, bounds.height / 2 - 10) - (lo + hi) / 2 * scale
        needsDisplay = true
    }

    // MARK: Hit testing
    private func hitPoint(_ q: Vec2) -> Int? {
        var best = 8 / scale, id: Int?
        for p in model.doc.pieces { for v in p.points { let d = simd_distance(v.p + p.board, q); if d < best { best = d; id = v.id } } }
        return id
    }
    private func hitEdge(_ q: Vec2) -> (id: Int, t: Double)? {
        var best = 8 / scale, r: (Int, Double)?
        for p in model.doc.pieces { for i in p.points.indices { let n = p.edge(i).nearest(q - p.board); if n.dist < best { best = n.dist; r = (p.points[i].id, n.t) } } }
        return r.map { (id: $0.0, t: $0.1) }
    }
    private func hitPiece(_ q: Vec2) -> Int? {
        model.doc.pieces.last { p in pointInPolygon(q - p.board, p.points.indices.flatMap { p.edge($0).flatten(16).dropLast() }) }?.id
    }
    /// Points whose handles are currently visible
    private var handlePoints: [Int] {
        switch model.selection {
        case .point(let i): return [i]
        case .edge(let i):
            guard let l = model.doc.locate(edge: i) else { return [] }
            let p = model.doc.pieces[l.piece]
            return [i, p.points[(l.index + 1) % p.points.count].id]
        default: return []
        }
    }
    private func hitHandle(_ q: Vec2) -> (Int, Bool)? {
        for id in handlePoints {
            guard let l = model.doc.locate(edge: id) else { continue }
            let p = model.doc.pieces[l.piece], v = p.points[l.index]
            for (h, out) in [(v.hOut, true), (v.hIn, false)] where h != .zero && simd_distance(v.p + h + p.board, q) < 8 / scale { return (id, out) }
        }
        return nil
    }

    // MARK: Interaction
    override func mouseDown(with e: NSEvent) {
        window?.makeFirstResponder(self)
        pressed = e.locationInWindow
        let q = W(e)
        switch model.tool {
        case .select:
            if let h = hitHandle(q) { drag = .handle(h.0, h.1) }
            else if let i = hitPoint(q), let l = model.doc.locate(edge: i) { model.selection = .point(i); drag = .point(i, q, model.doc.pieces[l.piece].points[l.index].p) }
            else if let g = hitEdge(q) { model.selection = .edge(g.id); drag = .none }
            else if let k = hitPiece(q), let i = model.doc.pieceIndex(k) { model.selection = .piece(k); drag = .piece(k, q, model.doc.pieces[i].board) }
            else { model.selection = .none; startPan(e) }
        case .addPoint:
            if let g = hitEdge(q) { model.edit { $0.split(g.id, t: g.t) } } else { startPan(e) }
        case .curve:
            if let g = hitEdge(q) { model.edit { $0.toggleCurve(g.id) }; model.selection = .edge(g.id) } else { startPan(e) }
        case .sew:
            guard let g = hitEdge(q) else { model.sewFirst = nil; startPan(e); break }
            if let f = model.sewFirst {
                model.sewFirst = nil
                if f.edge == g.id { break }
                let rev = (f.t < 0.5) != (g.t < 0.5)
                var n = 0
                model.edit { n = $0.sew(f.edge, g.id, reversed: rev) }
                model.selection = .edge(g.id)
                let a = model.doc.edgeLength(f.edge), b = model.doc.edgeLength(g.id)
                model.say(String(format: "Sewn: %.1f cm to %.1f cm", a, b) + (n > 1 ? " (and the mirrored side)" : ""))
            } else { model.sewFirst = (edge: g.id, t: g.t); model.say("Now click the edge to sew it to.") }
        case .pen:
            if let f = model.penPoints.first, model.penPoints.count > 2, simd_distance(f, q) < 10 / scale { closePen() }
            else { model.penPoints.append(snap(q, e, model.penPoints.last)) }
        case .rect: drag = .rect(round1(q), round1(q))
        }
        needsDisplay = true
    }
    private func closePen() {
        let pts = model.penPoints; model.penPoints = []
        add(pts)
    }
    private func add(_ pts: [Vec2]) {
        guard abs(signedArea(pts)) > 1 else { return }
        var id = 0
        model.edit { id = $0.addPolygon(pts, name: "Piece \($0.pieces.count + 1)") }
        model.tool = .select; model.selection = .piece(id)
    }
    private func round1(_ p: Vec2) -> Vec2 { Vec2((p.x * 10).rounded() / 10, (p.y * 10).rounded() / 10) }
    private func snap(_ q: Vec2, _ e: NSEvent, _ from: Vec2?) -> Vec2 {
        var r = round1(q)
        if e.modifierFlags.contains(.shift), let f = from { if abs(q.x - f.x) > abs(q.y - f.y) { r.y = f.y } else { r.x = f.x } }
        return r
    }
    private func startPan(_ e: NSEvent) { let p = e.locationInWindow; drag = .pan(Vec2(p.x, p.y), offset); autoFit = false }
    override func mouseDragged(with e: NSEvent) {
        let q = W(e)
        if let p = pressed {
            if hypot(e.locationInWindow.x - p.x, e.locationInWindow.y - p.y) < 3 { return }
            pressed = nil
        }
        switch drag {
        case .pan(let s, let o): offset = o + Vec2(e.locationInWindow.x, e.locationInWindow.y) - s
        case .point(let i, let s, let o): model.editLive { $0.movePoint(i, to: self.snap(o + q - s, e, o)) }
        case .handle(let i, let out):
            guard let l = model.doc.locate(edge: i) else { break }
            let p = model.doc.pieces[l.piece]
            model.editLive { $0.moveHandle(i, out: out, to: q - p.board - p.points[l.index].p) }
        case .piece(let k, let s, let o): model.editLive { d in if let i = d.pieceIndex(k) { d.pieces[i].board = o + q - s } }
        case .rect(let a, _): drag = .rect(a, round1(q))
        case .none: break
        }
        hover = q; needsDisplay = true
    }
    override func mouseUp(with e: NSEvent) {
        if case .rect(let a, let b) = drag { add([a, Vec2(b.x, a.y), b, Vec2(a.x, b.y)]) }
        drag = .none; pressed = nil; model.endGroup(); needsDisplay = true
    }
    override func rightMouseDown(with e: NSEvent) { startPan(e) }
    override func rightMouseDragged(with e: NSEvent) { mouseDragged(with: e) }
    override func rightMouseUp(with e: NSEvent) { drag = .none }
    override func otherMouseDown(with e: NSEvent) { startPan(e) }
    override func otherMouseDragged(with e: NSEvent) { mouseDragged(with: e) }
    override func otherMouseUp(with e: NSEvent) { drag = .none }
    override func mouseMoved(with e: NSEvent) { hover = W(e); needsDisplay = true }
    override func mouseExited(with e: NSEvent) { hover = nil; needsDisplay = true }
    override func scrollWheel(with e: NSEvent) {
        // Trackpad gestures have a phase and pan; a mouse wheel zooms, even one with smooth scrolling
        if (e.phase != [] || e.momentumPhase != []) && !e.modifierFlags.contains(.command) { autoFit = false; offset += Vec2(e.scrollingDeltaX, -e.scrollingDeltaY); needsDisplay = true }
        else { zoom(exp(e.scrollingDeltaY * (e.hasPreciseScrollingDeltas ? 0.01 : 0.08)), e) }
    }
    override func magnify(with e: NSEvent) { zoom(1 + e.magnification, e) }
    private func zoom(_ f: Double, _ e: NSEvent) {
        autoFit = false
        let q = W(e), s = min(80, max(1, scale * f))
        offset += q * (scale - s); scale = s; needsDisplay = true
    }

    // MARK: Drawing
    static func seamColor(_ i: Int) -> NSColor { NSColor(hue: CGFloat((Double(i) * 0.381966).truncatingRemainder(dividingBy: 1)), saturation: 0.75, brightness: 0.95, alpha: 1) }
    private func trace(_ c: CGContext, _ pts: [Vec2], _ o: Vec2, close: Bool) {
        c.beginPath(); for (i, p) in pts.enumerated() { i == 0 ? c.move(to: S(p + o)) : c.addLine(to: S(p + o)) }; if close { c.closePath() }
    }
    private func label(_ s: String, _ p: CGPoint, _ size: CGFloat, _ color: NSColor, bold: Bool = false, box: NSColor? = nil) {
        let a = NSAttributedString(string: s, attributes: [.font: bold ? NSFont.boldSystemFont(ofSize: size) : NSFont.systemFont(ofSize: size), .foregroundColor: color])
        let z = a.size(), r = CGRect(x: p.x - z.width / 2, y: p.y - z.height / 2, width: z.width, height: z.height)
        if let box { box.setFill(); NSBezierPath(roundedRect: r.insetBy(dx: -4, dy: -1), xRadius: 4, yRadius: 4).fill() }
        a.draw(in: r)
    }
    override func draw(_ dirty: NSRect) {
        guard let c = NSGraphicsContext.current?.cgContext else { return }
        let doc = model.doc
        NSColor(white: 0.13, alpha: 1).setFill(); c.fill(bounds)
        // Grid (1 cm / 10 cm)
        for (step, a) in [(1.0, 0.05), (10.0, 0.11)] where step * scale > 5 {
            c.setStrokeColor(gray: 1, alpha: a); c.setLineWidth(1); c.beginPath()
            var x = (-offset.x / scale / step).rounded(.up) * step
            while x * scale + offset.x < bounds.width { let u = (x * scale + offset.x).rounded() + 0.5; c.move(to: CGPoint(x: u, y: 0)); c.addLine(to: CGPoint(x: u, y: bounds.height)); x += step }
            var y = (-offset.y / scale / step).rounded(.up) * step
            while y * scale + offset.y < bounds.height { let u = (y * scale + offset.y).rounded() + 0.5; c.move(to: CGPoint(x: 0, y: u)); c.addLine(to: CGPoint(x: bounds.width, y: u)); y += step }
            c.strokePath()
        }
        c.setLineJoin(.round); c.setLineCap(.round)
        let labels = doc.seamLabels()
        let selPiece = model.selectedPiece
        for (k, p) in doc.pieces.enumerated() {
            let outline = p.points.indices.flatMap { p.edge($0).flatten(32).dropLast() }
            if model.showAllowance {
                trace(c, doc.cutLine(of: p), p.board, close: true)
                c.setFillColor(gray: 1, alpha: 0.05); c.setStrokeColor(gray: 1, alpha: 0.35); c.setLineWidth(1); c.setLineDash(phase: 0, lengths: [5, 4])
                c.drawPath(using: .fillStroke); c.setLineDash(phase: 0, lengths: [])
            }
            let f = doc.fabrics[min(max(0, p.fabric), doc.fabrics.count - 1)].color
            trace(c, outline, p.board, close: true)
            c.setFillColor(red: f.x, green: f.y, blue: f.z, alpha: k == selPiece ? 0.55 : 0.38); c.fillPath()
            trace(c, outline, p.board, close: true)
            c.setStrokeColor(gray: 1, alpha: k == selPiece ? 1 : 0.75); c.setLineWidth(1.5); c.strokePath()
            let b = p.bounds, mid = S((b.min + b.max) / 2 + p.board), w = (b.max.x - b.min.x) * scale
            if w > 60 {
                label(p.name, mid, min(13, w / CGFloat(max(p.name.count, 1)) * 1.6), .white, bold: true)
                var tags: [String] = []; if p.symmetric { tags.append("Symmetric") }; if p.link != nil { tags.append("Linked") }
                if !tags.isEmpty && (b.max.y - b.min.y) * scale > 60 { label(tags.joined(separator: " · "), CGPoint(x: mid.x, y: mid.y - 16), 10, NSColor(white: 1, alpha: 0.6)) }
            }
            if p.symmetric { c.setStrokeColor(gray: 1, alpha: 0.16); c.setLineWidth(1); c.setLineDash(phase: 0, lengths: [8, 4, 2, 4]); trace(c, [Vec2(0, b.min.y), Vec2(0, b.max.y)], p.board, close: false); c.strokePath(); c.setLineDash(phase: 0, lengths: []) }
        }
        // Seams: matching colors and letters are sewn together, with the arrows pointing the same way
        for (i, s) in doc.seams.enumerated() {
            let col = Self.seamColor(labels[i])
            for (e, fwd) in [(s.a, true), (s.b, !s.reversed)] {
                guard let l = doc.locate(edge: e) else { continue }
                let p = doc.pieces[l.piece], cu = p.edge(l.index)
                trace(c, cu.flatten(32), p.board, close: false)
                c.setStrokeColor(col.cgColor); c.setLineWidth(3); c.strokePath()
                let L = cu.length * scale; if L < 26 { continue }
                let t = cu.parameter(atLengthRatio: 0.5), m = cu.at(t), d = simd_normalize(cu.at(min(1, t + 0.02)) - cu.at(max(0, t - 0.02))) * (fwd ? 1 : -1)
                let side = signedArea(p.points.map(\.p)) >= 0 ? 1.0 : -1.0, inw = Vec2(-d.y, d.x) * (fwd ? side : -side)
                let q = S(m + p.board), n = Vec2(-d.y, d.x)
                c.setFillColor(col.cgColor); c.beginPath()
                c.move(to: CGPoint(x: q.x + d.x * 7, y: q.y + d.y * 7)); c.addLine(to: CGPoint(x: q.x - d.x * 4 + n.x * 5, y: q.y - d.y * 4 + n.y * 5)); c.addLine(to: CGPoint(x: q.x - d.x * 4 - n.x * 5, y: q.y - d.y * 4 - n.y * 5)); c.closePath(); c.fillPath()
                label(Exporter.seamLabel(labels[i]), CGPoint(x: q.x + inw.x * 15, y: q.y + inw.y * 15), 11, col, bold: true)
            }
        }
        func highlight(_ e: Int, _ col: NSColor, _ w: CGFloat) {
            guard let l = doc.locate(edge: e) else { return }
            let p = doc.pieces[l.piece]; trace(c, p.edge(l.index).flatten(32), p.board, close: false)
            c.setStrokeColor(col.cgColor); c.setLineWidth(w); c.strokePath()
        }
        if let h = hover, model.tool != .pen && model.tool != .rect, case .none = drag, hitPoint(h) == nil || model.tool != .select, let g = hitEdge(h) {
            highlight(g.id, NSColor(white: 1, alpha: 0.5), 6)
            if model.tool == .addPoint, let l = doc.locate(edge: g.id) { let q = S(doc.pieces[l.piece].edge(l.index).at(g.t) + doc.pieces[l.piece].board); c.setFillColor(.white); c.fillEllipse(in: CGRect(x: q.x - 4, y: q.y - 4, width: 8, height: 8)) }
        }
        if let f = model.sewFirst { highlight(f.edge, .systemYellow, 5) }
        if case .edge(let e) = model.selection {
            highlight(e, .controlAccentColor, 4)
            if let s = doc.seams.first(where: { $0.a == e || $0.b == e }) { highlight(s.a == e ? s.b : s.a, NSColor.controlAccentColor.withAlphaComponent(0.6), 4) }
            if let l = doc.locate(edge: e) {
                let p = doc.pieces[l.piece], cu = p.edge(l.index), q = S(cu.at(0.5) + p.board)
                label(String(format: "%.1f cm", cu.length), CGPoint(x: q.x, y: q.y + 20), 12, .white, bold: true, box: .controlAccentColor)
            }
        }
        // Points and handles
        var selPoint = -1; if case .point(let i) = model.selection { selPoint = i }
        for (k, p) in doc.pieces.enumerated() { for v in p.points {
            let q = S(v.p + p.board), r: CGFloat = v.id == selPoint ? 5 : (k == selPiece ? 4 : 2.5)
            c.setFillColor(v.id == selPoint ? NSColor.controlAccentColor.cgColor : .white); c.setStrokeColor(gray: 0.1, alpha: 1); c.setLineWidth(1)
            c.addRect(CGRect(x: q.x - r, y: q.y - r, width: 2 * r, height: 2 * r)); c.drawPath(using: .fillStroke)
        } }
        for id in handlePoints {
            guard let l = doc.locate(edge: id) else { continue }
            let p = doc.pieces[l.piece], v = p.points[l.index]
            for h in [v.hIn, v.hOut] where h != .zero {
                trace(c, [v.p, v.p + h], p.board, close: false); c.setStrokeColor(NSColor.systemOrange.cgColor); c.setLineWidth(1); c.strokePath()
                let q = S(v.p + h + p.board); c.setFillColor(NSColor.systemOrange.cgColor); c.fillEllipse(in: CGRect(x: q.x - 5, y: q.y - 5, width: 10, height: 10))
            }
        }
        if !model.penPoints.isEmpty {
            trace(c, model.penPoints + (hover.map { [$0] } ?? []), .zero, close: false); c.setStrokeColor(NSColor.systemYellow.cgColor); c.setLineWidth(2); c.strokePath()
            for p in model.penPoints { let q = S(p); c.setFillColor(NSColor.systemYellow.cgColor); c.fillEllipse(in: CGRect(x: q.x - 4, y: q.y - 4, width: 8, height: 8)) }
            if let a = model.penPoints.last, let h = hover { let q = S((a + h) / 2); label(String(format: "%.1f cm", simd_distance(a, h)), CGPoint(x: q.x, y: q.y + 14), 11, .black, box: .systemYellow) }
        }
        if case .rect(let a, let b) = drag {
            trace(c, [a, Vec2(b.x, a.y), b, Vec2(a.x, b.y)], .zero, close: true); c.setStrokeColor(NSColor.systemYellow.cgColor); c.setLineWidth(2); c.strokePath()
            label(String(format: "%.1f × %.1f cm", abs(a.x - b.x), abs(a.y - b.y)), S((a + b) / 2), 12, .black, box: .systemYellow)
        }
    }
}
