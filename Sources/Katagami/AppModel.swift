// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 watchan

import SwiftUI
import KatagamiCore
import UniformTypeIdentifiers
import simd

enum Tool: String, CaseIterable, Identifiable {
    case select, addPoint, curve, sew, pen, rect
    var id: String { rawValue }
    var label: String { ["select": "選択", "addPoint": "点を追加", "curve": "曲線⇄直線", "sew": "縫う", "pen": "ペン", "rect": "長方形"][rawValue]! }
    var key: String { ["select": "Q", "addPoint": "W", "curve": "E", "sew": "R", "pen": "T", "rect": "G"][rawValue]! }
    var icon: String { ["select": "cursorarrow", "addPoint": "plus.circle", "curve": "point.topleft.down.to.point.bottomright.curvepath", "sew": "link", "pen": "pencil.line", "rect": "rectangle"][rawValue]! }
    var hint: String {
        switch self {
        case .select: "点・辺・型紙をクリックして選択、ドラッグで移動。Shift で水平・垂直に固定。空いた所のドラッグで画面移動"
        case .addPoint: "辺をクリックすると点が入ります。縫い合わせた相手の辺も同じ比率で分かれます"
        case .curve: "辺をクリックすると曲線と直線が切り替わります。曲がり具合は選択ツールで丸いハンドルを動かします"
        case .sew: "縫い合わせる 2 本の辺を順にクリック。クリックした側の端どうしが合わさります"
        case .pen: "クリックで角を打ち、最初の点をクリックすると閉じます。Esc で中止"
        case .rect: "ドラッグで長方形の型紙を作ります"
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
    /// 1 回の操作。取り消しの単位になる。
    func edit(_ f: (inout Document) -> Void) {
        endGroup()
        var d = doc; f(&d)
        guard d != doc else { return }
        push(doc); commit(d)
    }
    /// ドラッグやスライダーのように続けて変わる操作。まとめて 1 回ぶんの取り消しにする。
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

    // MARK: ファイル
    /// 未保存の変更を捨ててよいか確かめる
    func confirmDiscard() -> Bool {
        guard dirty else { return true }
        let a = NSAlert(); a.messageText = "変更を保存しますか？"; a.informativeText = "保存しないと、最後に保存したあとの変更は失われます。"
        a.addButton(withTitle: "保存"); a.addButton(withTitle: "キャンセル"); a.addButton(withTitle: "保存しない")
        switch a.runModal() {
        case .alertFirstButtonReturn: return save()
        case .alertThirdButtonReturn: return true
        default: return false
        }
    }
    func new(shirt: Bool, skirt: Bool) { if confirmDiscard() { load(Templates.document(doc.body, shirt: shirt, skirt: skirt)) } }
    func open() {
        guard confirmDiscard() else { return }
        let p = NSOpenPanel(); p.allowedContentTypes = [Self.type, .json]
        if p.runModal() == .OK, let u = p.url { open(u) }
    }
    func open(_ u: URL) {
        do { load(try JSONDecoder().decode(Document.self, from: Data(contentsOf: u)), url: u) } catch { alert("開けませんでした", error) }
    }
    @discardableResult func save(as new: Bool = false) -> Bool {
        endGroup()
        var u = url
        if u == nil || new {
            let p = NSSavePanel(); p.allowedContentTypes = [Self.type]; p.nameFieldStringValue = url?.lastPathComponent ?? "新しい型紙.katagami"
            guard p.runModal() == .OK else { return false }
            u = p.url
        }
        do {
            let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys]
            try e.encode(doc).write(to: u!, options: .atomic); url = u; dirty = false; return true
        } catch { alert("保存できませんでした", error); return false }
    }
    func exportPDF(_ m: Exporter.Mode) {
        let p = NSSavePanel(); p.allowedContentTypes = [.pdf]
        p.nameFieldStringValue = (url?.deletingPathExtension().lastPathComponent ?? "型紙") + (m == .a4Tiles ? "_A4分割.pdf" : "_1枚.pdf")
        guard p.runModal() == .OK, let u = p.url else { return }
        do { try Exporter.pdf(doc, mode: m).write(to: u); say("書き出しました: \(u.lastPathComponent)") } catch { alert("書き出せませんでした", error) }
    }
    private func alert(_ t: String, _ e: Error) { let a = NSAlert(); a.messageText = t; a.informativeText = e.localizedDescription; a.runModal() }
}
