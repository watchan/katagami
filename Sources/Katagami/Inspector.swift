// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 watchan

import SwiftUI
import KatagamiCore
import simd

/// 数値欄つきスライダー
struct NumberRow: View {
    let title: String, unit: String, range: ClosedRange<Double>
    var step = 0.1
    @Binding var value: Double
    @State private var text = ""
    @FocusState private var focus: Bool
    var body: some View {
        HStack(spacing: 6) {
            Text(title).frame(width: 76, alignment: .leading)
            Slider(value: Binding(get: { min(max(value, range.lowerBound), range.upperBound) }, set: { value = ($0 / step).rounded() * step }), in: range).controlSize(.small)
            TextField("", text: $text).textFieldStyle(.roundedBorder).multilineTextAlignment(.trailing).frame(width: 54).focused($focus)
                .onSubmit { apply() }
                .onChange(of: focus) { _, f in if !f { apply() } }
                .onChange(of: value, initial: true) { _, _ in if !focus { show() } }
            Text(unit).foregroundStyle(.secondary).frame(width: 22, alignment: .leading)
        }.font(.system(size: 11))
    }
    private func show() { text = String(format: step < 1 ? "%.1f" : "%.0f", value) }
    private func apply() { if let v = Double(text), abs(v - value) > 1e-6, v.isFinite { value = min(max(v, range.lowerBound), range.upperBound) }; show() }
}

struct Inspector: View {
    @ObservedObject var model: AppModel
    @State private var tab = 0
    var body: some View {
        VStack(spacing: 0) {
            Picker("", selection: $tab) { Text("型紙").tag(0); Text("体").tag(1); Text("布").tag(2) }.pickerStyle(.segmented).labelsHidden().padding(10)
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    switch tab { case 0: pattern; case 1: bodyTab; default: FabricTab(model: model) }
                }.padding(.horizontal, 12).padding(.bottom, 16).frame(maxWidth: .infinity, alignment: .leading)
            }
        }.frame(width: 290).background(Color(nsColor: .windowBackgroundColor))
    }
    private func head(_ s: String) -> some View { Text(s).font(.system(size: 12, weight: .semibold)) }

    @ViewBuilder private var pattern: some View {
        if let k = model.selectedPiece, model.doc.pieces.indices.contains(k) {
            switch model.selection {
            case .point(let i): pointSection(i); Divider()
            case .edge(let i): edgeSection(i); Divider()
            default: EmptyView()
            }
            pieceSection(model.doc.pieces[k])
        } else {
            Text("型紙・辺・点を選ぶと、ここで寸法を数値で変えられます。").font(.system(size: 11)).foregroundStyle(.secondary)
            Divider()
            head("型紙一覧")
            ForEach(model.doc.pieces) { p in
                Button { model.selection = .piece(p.id) } label: { HStack { Text(p.name); Spacer(); Text(String(format: "%.1f × %.1f", p.bounds.max.x - p.bounds.min.x, p.bounds.max.y - p.bounds.min.y)).foregroundStyle(.secondary) }.font(.system(size: 11)).contentShape(Rectangle()) }.buttonStyle(.plain)
            }
        }
    }
    @ViewBuilder private func pointSection(_ i: Int) -> some View {
        if let l = model.doc.locate(edge: i) {
            let v = model.doc.pieces[l.piece].points[l.index]
            head("点の位置")
            NumberRow(title: "横", unit: "cm", range: -150...150, value: Binding(get: { v.p.x }, set: { x in model.editLive { $0.movePoint(i, to: Vec2(x, v.p.y)) } }))
            NumberRow(title: "縦", unit: "cm", range: -150...150, value: Binding(get: { v.p.y }, set: { y in model.editLive { $0.movePoint(i, to: Vec2(v.p.x, y)) } }))
            Button("点を削除 (X)") { model.deleteSelection() }.controlSize(.small)
        }
    }
    @ViewBuilder private func edgeSection(_ i: Int) -> some View {
        if let l = model.doc.locate(edge: i) {
            let len = model.doc.edgeLength(i)
            head("辺")
            NumberRow(title: "長さ", unit: "cm", range: 0.5...200, value: Binding(get: { len }, set: { v in model.editLive { $0.setEdgeLength(i, v) } }))
            NumberRow(title: "縫い代", unit: "cm", range: 0...8, value: Binding(get: { model.doc.pieces[l.piece].points[l.index].allowance }, set: { v in model.editLive { $0.setAllowance(i, v) } }))
            Button(model.doc.pieces[l.piece].edgeIsCurve(l.index) ? "直線にする" : "曲線にする") { model.edit { $0.toggleCurve(i) } }.controlSize(.small)
            ForEach(model.doc.seams.filter { $0.a == i || $0.b == i }) { s in
                let o = s.a == i ? s.b : s.a, ol = model.doc.edgeLength(o), d = len - ol
                VStack(alignment: .leading, spacing: 6) {
                    if let q = model.doc.locate(edge: o) { Text("縫う相手: \(model.doc.pieces[q.piece].name)") }
                    Text(String(format: "相手の長さ %.1f cm　差 %+.1f cm", ol, d)).foregroundStyle(abs(d) > max(len, ol) * 0.08 ? .orange : .secondary)
                    HStack {
                        Button("向きを反転") { model.edit { $0.flipSeam(i) } }
                        Button("相手の長さに合わせる") { model.edit { $0.setEdgeLength(i, ol) } }
                    }
                    Button("縫い目を外す (X)") { model.edit { $0.unsew(i) } }
                }.font(.system(size: 11)).controlSize(.small).padding(8).background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 6))
            }
        }
    }
    private func piece(_ id: Int, live: Bool = false, _ f: @escaping (inout Piece) -> Void) {
        let g: (inout Document) -> Void = { d in if let k = d.pieceIndex(id) { f(&d.pieces[k]) } }
        live ? model.editLive(g) : model.edit(g)
    }
    @ViewBuilder private func pieceSection(_ p: Piece) -> some View {
        head("型紙")
        TextField("名前", text: Binding(get: { p.name }, set: { v in piece(p.id, live: true) { $0.name = v } })).textFieldStyle(.roundedBorder).font(.system(size: 12))
        Picker("布", selection: Binding(get: { p.fabric }, set: { v in model.edit { d in if let k = d.pieceIndex(p.id) { d.pieces[k].fabric = v; d.syncLink(from: p.id) } } })) {
            ForEach(model.doc.fabrics.indices, id: \.self) { Text(model.doc.fabrics[$0].name).tag($0) }
        }.font(.system(size: 11))
        Toggle("左右対称に編集", isOn: Binding(get: { p.symmetric }, set: { v in model.edit { d in
            guard let k = d.pieceIndex(p.id) else { return }
            d.pieces[k].symmetric = v
            if v && !d.isSymmetric(d.pieces[k]) { d.pieces[k].symmetric = false; DispatchQueue.main.async { model.say("形が左右対称ではないため、オンにできません") } }
        } })).font(.system(size: 11))
        HStack {
            if p.link == nil {
                Button("左右反転した型紙を追加") {
                    var n: Int?
                    model.edit { d in
                        let pair: [Slot: Slot] = [.leftArm: .rightArm, .rightArm: .leftArm, .leftLeg: .rightLeg, .rightLeg: .leftLeg]
                        n = d.addMirror(of: p.id, name: p.name + "（反転）", board: p.board + Vec2(p.bounds.max.x - p.bounds.min.x + 6, 0), slot: pair[p.arrangement.slot] ?? p.arrangement.slot)
                    }
                    if let n { model.selection = .piece(n) }
                }
            } else {
                Button("左右連動を解除") { model.edit { d in if let k = d.pieceIndex(p.id), let l = d.pieces[k].link, let m = d.pieceIndex(l) { d.pieces[k].link = nil; d.pieces[m].link = nil } } }
            }
            Button("削除") { model.selection = .piece(p.id); model.deleteSelection() }
        }.controlSize(.small)
        Divider()
        head("着せ付け前の位置")
        Text("縫い始めるときに、体のどこへ置くか。「体から」が大きい服ほど外側に着ます。").font(.system(size: 10)).foregroundStyle(.secondary)
        Picker("場所", selection: Binding(get: { p.arrangement.slot }, set: { v in piece(p.id) { $0.arrangement.slot = v } })) { ForEach(Slot.allCases) { Text($0.label).tag($0) } }.font(.system(size: 11))
        NumberRow(title: "上下", unit: "cm", range: -80...80, value: Binding(get: { p.arrangement.dy }, set: { v in piece(p.id, live: true) { $0.arrangement.dy = v } }))
        NumberRow(title: "横", unit: "cm", range: -60...60, value: Binding(get: { p.arrangement.dx }, set: { v in piece(p.id, live: true) { $0.arrangement.dx = v } }))
        NumberRow(title: "体から", unit: "cm", range: 0...30, value: Binding(get: { p.arrangement.dist }, set: { v in piece(p.id, live: true) { $0.arrangement.dist = v } }))
        NumberRow(title: "回転", unit: "度", range: -180...180, step: 1, value: Binding(get: { p.arrangement.turn }, set: { v in piece(p.id, live: true) { $0.arrangement.turn = v } }))
        Button("この位置から着せ直す (A)") { model.redress() }.controlSize(.small)
    }

    @ViewBuilder private var bodyTab: some View {
        head("体のサイズ")
        Menu("標準サイズから選ぶ") { ForEach(BodySpec.presets, id: \.name) { b in Button(b.name) { model.edit { $0.body = b }; model.redress() } } }.font(.system(size: 11))
        row("身長", \.height, 80...200); row("バスト", \.bust, 45...130); row("ウエスト", \.waist, 40...125); row("ヒップ", \.hip, 45...135)
        row("肩幅", \.shoulder, 22...54); row("腕の長さ", \.arm, 24...70); row("頭の長さ", \.head, 16...27)
        Text("寸法を変えても型紙は変わりません。体に合わせた型紙にするには、下のボタンで作り直します。").font(.system(size: 10)).foregroundStyle(.secondary)
        Button("この体に合わせて T シャツを作る") { model.new(shirt: true, skirt: false) }
        Button("この体に合わせてスカートを作る") { model.new(shirt: false, skirt: true) }
        Button("この体に合わせて両方作る") { model.new(shirt: true, skirt: true) }
    }
    private func row(_ t: String, _ k: WritableKeyPath<BodySpec, Double>, _ r: ClosedRange<Double>) -> some View {
        NumberRow(title: t, unit: "cm", range: r, step: 0.5, value: Binding(get: { model.doc.body[keyPath: k] }, set: { v in model.editLive { $0.body[keyPath: k] = v } }))
    }
}

struct FabricTab: View {
    @ObservedObject var model: AppModel
    @State private var sel = 0
    var body: some View {
        let i = min(sel, model.doc.fabrics.count - 1), f = model.doc.fabrics[i]
        Picker("布", selection: $sel) { ForEach(model.doc.fabrics.indices, id: \.self) { Text(model.doc.fabrics[$0].name).tag($0) } }.font(.system(size: 11))
        TextField("名前", text: bind(i, \.name)).textFieldStyle(.roundedBorder).font(.system(size: 12))
        ColorPicker("色", selection: Binding(get: { Color(red: f.color.x, green: f.color.y, blue: f.color.z) }, set: { c in
            if let n = NSColor(c).usingColorSpace(.sRGB) { model.editLive { $0.fabrics[i].color = [n.redComponent, n.greenComponent, n.blueComponent] } }
        })).font(.system(size: 11))
        NumberRow(title: "重さ", unit: "g", range: 40...600, step: 5, value: bind(i, \.density))
        log("伸びにくさ", i, \.stretch, 4.3...6.7); log("斜めの張り", i, \.shear, 4...6.4); log("硬さ", i, \.bend, 0.5...3.3)
        Text("重さは 1㎡ あたり。伸びにくさ・斜めの張り・硬さは 0〜100 の目安値で、実物の布を測った値ではありません。").font(.system(size: 10)).foregroundStyle(.secondary)
        Button("この布を複製して新しい布を作る") { model.edit { var n = f; n.name += " 2"; $0.fabrics.append(n) }; sel = model.doc.fabrics.count - 1 }.controlSize(.small)
    }
    private func bind<T>(_ i: Int, _ k: WritableKeyPath<Fabric, T>) -> Binding<T> { Binding(get: { model.doc.fabrics[i][keyPath: k] }, set: { v in model.editLive { $0.fabrics[i][keyPath: k] = v } }) }
    private func log(_ t: String, _ i: Int, _ k: WritableKeyPath<Fabric, Double>, _ r: ClosedRange<Double>) -> some View {
        let w = r.upperBound - r.lowerBound
        return NumberRow(title: t, unit: "", range: 0...100, step: 1, value: Binding(get: { (log10(model.doc.fabrics[i][keyPath: k]) - r.lowerBound) / w * 100 }, set: { v in model.editLive { $0.fabrics[i][keyPath: k] = pow(10, r.lowerBound + v / 100 * w) } }))
    }
}
