// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 watchan

import SwiftUI
import KatagamiCore
import UniformTypeIdentifiers
import simd

enum Tool: String, CaseIterable, Identifiable {
    case select, addPoint, curve, sew, pen, rect
    var id: String { rawValue }
    var label: String { ["select": "Select", "addPoint": "Point", "curve": "Curve", "sew": "Sew", "pen": "Pen", "rect": "Rectangle"][rawValue]! }
    var key: String { ["select": "Q", "addPoint": "W", "curve": "E", "sew": "R", "pen": "T", "rect": "G"][rawValue]! }
    var icon: String { ["select": "cursorarrow", "addPoint": "plus.circle", "curve": "point.topleft.down.to.point.bottomright.curvepath", "sew": "link", "pen": "pencil.line", "rect": "rectangle"][rawValue]! }
    var hint: String {
        switch self {
        case .select: "Click to select a point, edge or piece; drag to move. Shift locks the direction. Drag empty space to pan, wheel to zoom."
        case .addPoint: "Click an edge to add a point. Edges sewn to it are split at the same ratio."
        case .curve: "Click an edge to switch between curve and line. Adjust the curve by dragging its round handles with the Select tool."
        case .sew: "Click two edges to sew them together. The ends nearest to your clicks are matched."
        case .pen: "Click to place corners, then click the first one to close the shape. Esc cancels."
        case .rect: "Drag to draw a rectangular piece."
        }
    }
}
enum Selection: Equatable { case none, piece(Int), edge(Int), point(Int) }

@MainActor final class AppModel: ObservableObject {
    static let shared = AppModel()
    static let type = UTType(exportedAs: "com.watchanlab.katagami.pattern", conformingTo: .json)

    @Published private(set) var doc = Document()
    @Published var selection = Selection.none
    @Published var tool = Tool.select { didSet { sewFirst = nil; penPoints = [] } }
    @Published var status = SimController.Status()
    @Published var message: String?
    @Published var running = false { didSet { sim.setRunning(running) } }
    @Published var showStrain = false { didSet { sim.setStrain(showStrain) } }
    @Published var showBody = true
    @Published var showAllowance = true
    @Published var spacing = 1.4 { didSet { sim.setSpacing(spacing) } }
    @Published var fitRequest = 0
    @Published var url: URL?
    @Published var dirty = false
    var sewFirst: (edge: Int, t: Double)?
    var penPoints: [Vec2] = []
    let sim = SimController()

    private var undoStack: [Document] = [], redoStack: [Document] = []
    private var groupStart: Document?
    private var groupTimer: Timer?

    init() {
        sim.onStatus = { [weak self] s in MainActor.assumeIsolated { self?.status = s } }
        load(Templates.document(BodySpec.presets[0], shirt: true, skirt: false))
    }

    func load(_ d: Document, url: URL? = nil) {
        endGroup()
        doc = d; self.url = url; dirty = false; undoStack = []; redoStack = []; selection = .none; sewFirst = nil; penPoints = []
        running = false; sim.setDocument(d); sim.reset(); fitRequest += 1
    }
    /// A single edit, undone as one step.
    func edit(_ f: (inout Document) -> Void) {
        endGroup()
        var d = doc; f(&d)
        guard d != doc else { return }
        push(doc); commit(d)
    }
    /// A continuous edit such as a drag or slider, grouped into one undo step.
    func editLive(_ f: (inout Document) -> Void) {
        if groupStart == nil { groupStart = doc }
        var d = doc; f(&d)
        if d != doc { commit(d) }
        groupTimer?.invalidate()
        groupTimer = Timer.scheduledTimer(withTimeInterval: 0.8, repeats: false) { [weak self] _ in MainActor.assumeIsolated { self?.endGroup() } }
    }
    func endGroup() {
        groupTimer?.invalidate(); groupTimer = nil
        if let g = groupStart, g != doc { push(g) }
        groupStart = nil
    }
    private func push(_ d: Document) { undoStack.append(d); if undoStack.count > 200 { undoStack.removeFirst() }; redoStack = [] }
    private func commit(_ d: Document) { doc = d; dirty = true; sim.setDocument(d) }
    func undo() { endGroup(); if let d = undoStack.popLast() { redoStack.append(doc); commit(d); validate() } }
    func redo() { endGroup(); if let d = redoStack.popLast() { undoStack.append(doc); commit(d); validate() } }
    private func validate() {
        switch selection {
        case .piece(let i): if doc.pieceIndex(i) == nil { selection = .none }
        case .edge(let i), .point(let i): if doc.locate(edge: i) == nil { selection = .none }
        case .none: break
        }
    }
    func deleteSelection() {
        let s = selection; selection = .none
        switch s {
        case .piece(let i): edit { $0.deletePiece(i) }
        case .point(let i):
            edit { d in
                guard let l = d.locate(edge: i) else { return }
                let mate = d.partner(d.pieces[l.piece], l.index).map { d.pieces[l.piece].points[$0].id }
                d.deletePoint(i)
                if let mate, mate != i { d.deletePoint(mate) }
            }
        case .edge(let i): edit { $0.unsew(i) }
        case .none: break
        }
    }
    var selectedPiece: Int? {
        switch selection {
        case .piece(let i): doc.pieceIndex(i)
        case .edge(let i), .point(let i): doc.locate(edge: i)?.piece
        case .none: nil
        }
    }
    func say(_ s: String) {
        message = s
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in if self?.message == s { self?.message = nil } }
    }

    // MARK: Files
    /// Asks before unsaved changes are discarded
    func confirmDiscard() -> Bool {
        guard dirty else { return true }
        let a = NSAlert(); a.messageText = "Do you want to save your changes?"; a.informativeText = "Changes made since the last save will be lost if you don't save them."
        a.addButton(withTitle: "Save"); a.addButton(withTitle: "Cancel"); a.addButton(withTitle: "Don't Save")
        switch a.runModal() {
        case .alertFirstButtonReturn: return save()
        case .alertThirdButtonReturn: return true
        default: return false
        }
    }
    func new(shirt: Bool, skirt: Bool) { if confirmDiscard() { load(Templates.document(doc.body, shirt: shirt, skirt: skirt)) } }
    func newChild(_ b: BodySpec) { if confirmDiscard() { load(Templates.childSet(b)) } }
    func newSofa(_ s: SofaSpec) {
        if let p = s.problem { say(p); return }
        if confirmDiscard() { load(Templates.sofa(s).document) }
    }
    /// Drafts the covers again from new measurements. Can be undone.
    func redraftSofa(_ s: SofaSpec) {
        if let p = s.problem { say(p); return }
        selection = .none
        edit { d in var n = Templates.sofa(s).document; n.fabrics = d.fabrics; let f = d.pieces.first?.fabric ?? 0; for i in n.pieces.indices { n.pieces[i].fabric = f }; n.body = d.body
            if n.pieces.count == d.pieces.count { for i in n.pieces.indices { n.pieces[i].name = d.pieces[i].name } }     // keep renamed pieces
            d = n }
        redress(); fitRequest += 1
    }
    func open() {
        guard confirmDiscard() else { return }
        let p = NSOpenPanel(); p.allowedContentTypes = [Self.type, .json]
        if p.runModal() == .OK, let u = p.url { open(u) }
    }
    func open(_ u: URL) {
        do { load(try JSONDecoder().decode(Document.self, from: Data(contentsOf: u)), url: u) } catch { alert("The file could not be opened", error) }
    }
    @discardableResult func save(as new: Bool = false) -> Bool {
        endGroup()
        var u = url
        if u == nil || new {
            let p = NSSavePanel(); p.allowedContentTypes = [Self.type]; p.nameFieldStringValue = url?.lastPathComponent ?? "Untitled.katagami"
            guard p.runModal() == .OK else { return false }
            u = p.url
        }
        do {
            let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys]
            try e.encode(doc).write(to: u!, options: .atomic); url = u; dirty = false; return true
        } catch { alert("The file could not be saved", error); return false }
    }
    func exportPDF(_ m: Exporter.Mode) {
        let p = NSSavePanel(); p.allowedContentTypes = [.pdf]
        p.nameFieldStringValue = (url?.deletingPathExtension().lastPathComponent ?? "Pattern") + (m == .a4Tiles ? "_A4.pdf" : "_full.pdf")
        guard p.runModal() == .OK, let u = p.url else { return }
        do { try Exporter.pdf(doc, mode: m).write(to: u); say("Exported \(u.lastPathComponent)") } catch { alert("The PDF could not be exported", error) }
    }
    private func alert(_ t: String, _ e: Error) { let a = NSAlert(); a.messageText = t; a.informativeText = e.localizedDescription; a.runModal() }
}
