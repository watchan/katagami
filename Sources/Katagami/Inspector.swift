// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 watchan

import SwiftUI
import KatagamiCore
import simd

/// Slider with a numeric field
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
                .onSubmit { apply(); NSApp.keyWindow?.makeFirstResponder(nil) }     // hand the keyboard back to the shortcuts
                .onChange(of: focus) { _, f in if !f { apply() } }
                .onChange(of: value, initial: true) { _, _ in if !focus { show() } }
            Text(unit).foregroundStyle(.secondary).frame(width: 30, alignment: .leading)
        }.font(.system(size: 11))
    }
    private func show() { text = String(format: step < 1 ? "%.1f" : "%.0f", value) }
    private func apply() { if let v = Double(text), abs(v - value) > 1e-6, v.isFinite { value = min(max(v, range.lowerBound), range.upperBound) }; show() }
}

struct Inspector: View {
    @ObservedObject var model: AppModel
    @State private var tab = 0
    @State private var sofa = SofaSpec()
    var body: some View {
        VStack(spacing: 0) {
            Picker("", selection: $tab) { Text("Pattern").tag(0); Text(model.doc.sofa == nil ? "Body" : "Sofa").tag(1); Text("Fabric").tag(2) }.pickerStyle(.segmented).labelsHidden().padding(10)
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    switch tab { case 0: pattern; case 1: if model.doc.sofa == nil { bodyTab } else { sofaTab }; default: FabricTab(model: model) }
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
            Text("Select a piece, edge or point to edit its dimensions here.").font(.system(size: 11)).foregroundStyle(.secondary)
            Divider()
            head("Pieces")
            ForEach(model.doc.pieces) { p in
                Button { model.selection = .piece(p.id) } label: { HStack { Text(p.name); Spacer(); if model.doc.sofa == nil && model.doc.pieces.contains(where: { ($0.arrangement.layer ?? 1) > 1 }) { Text("L\(p.arrangement.layer ?? 1)").foregroundStyle(.secondary) }; Text(String(format: "%.1f × %.1f", p.bounds.max.x - p.bounds.min.x, p.bounds.max.y - p.bounds.min.y)).foregroundStyle(.secondary) }.font(.system(size: 11)).contentShape(Rectangle()) }.buttonStyle(.plain)
            }
        }
    }
    @ViewBuilder private func pointSection(_ i: Int) -> some View {
        if let l = model.doc.locate(edge: i) {
            let v = model.doc.pieces[l.piece].points[l.index]
            head("Point")
            NumberRow(title: "X", unit: "cm", range: -150...150, value: Binding(get: { v.p.x }, set: { x in model.editLive { $0.movePoint(i, to: Vec2(x, v.p.y)) } }))
            NumberRow(title: "Y", unit: "cm", range: -150...150, value: Binding(get: { v.p.y }, set: { y in model.editLive { $0.movePoint(i, to: Vec2(v.p.x, y)) } }))
            Button("Delete Point (X)") { model.deleteSelection() }.controlSize(.small)
        }
    }
    @ViewBuilder private func edgeSection(_ i: Int) -> some View {
        if let l = model.doc.locate(edge: i) {
            let len = model.doc.edgeLength(i)
            head("Edge")
            NumberRow(title: "Length", unit: "cm", range: 0.5...200, value: Binding(get: { len }, set: { v in model.editLive { $0.setEdgeLength(i, v) } }))
            NumberRow(title: "Allowance", unit: "cm", range: 0...8, value: Binding(get: { model.doc.pieces[l.piece].points[l.index].allowance }, set: { v in model.editLive { $0.setAllowance(i, v) } }))
            Button(model.doc.pieces[l.piece].edgeIsCurve(l.index) ? "Make Straight" : "Make Curved") { model.edit { $0.toggleCurve(i) } }.controlSize(.small)
            ForEach(model.doc.seams.filter { $0.a == i || $0.b == i }) { s in
                let o = s.a == i ? s.b : s.a, ol = model.doc.edgeLength(o), d = len - ol
                VStack(alignment: .leading, spacing: 6) {
                    if let q = model.doc.locate(edge: o) { Text("Sewn to: \(model.doc.pieces[q.piece].name)") }
                    Text(String(format: "Its length: %.1f cm   Difference: %+.1f cm", ol, d)).foregroundStyle(abs(d) > max(len, ol) * 0.08 ? .orange : .secondary)
                    HStack {
                        Button("Flip Direction") { model.edit { $0.flipSeam(i) } }
                        Button("Match Length") { model.edit { $0.setEdgeLength(i, ol) } }
                    }
                    Button("Remove Seam (X)") { model.edit { $0.unsew(i) } }
                }.font(.system(size: 11)).controlSize(.small).padding(8).background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 6))
            }
        }
    }
    private func piece(_ id: Int, live: Bool = false, _ f: @escaping (inout Piece) -> Void) {
        let g: (inout Document) -> Void = { d in if let k = d.pieceIndex(id) { f(&d.pieces[k]) } }
        live ? model.editLive(g) : model.edit(g)
    }
    @ViewBuilder private func pieceSection(_ p: Piece) -> some View {
        head("Piece")
        TextField("Name", text: Binding(get: { p.name }, set: { v in piece(p.id, live: true) { $0.name = v } })).textFieldStyle(.roundedBorder).font(.system(size: 12))
        Picker("Fabric", selection: Binding(get: { p.fabric }, set: { v in model.edit { d in if let k = d.pieceIndex(p.id) { d.pieces[k].fabric = v; d.syncLink(from: p.id) } } })) {
            ForEach(model.doc.fabrics.indices, id: \.self) { Text(model.doc.fabrics[$0].name).tag($0) }
        }.font(.system(size: 11))
        Toggle("Edit symmetrically", isOn: Binding(get: { p.symmetric }, set: { v in model.edit { d in
            guard let k = d.pieceIndex(p.id) else { return }
            if !v { d.pieces[k].symmetric = false }
            else if !d.makeSymmetric(p.id) { DispatchQueue.main.async { model.say("This piece is not symmetric, so symmetric editing cannot be turned on.") } }
        } })).font(.system(size: 11))
        HStack {
            if p.link == nil {
                Button("Add Mirrored Piece") {
                    var n: Int?
                    model.edit { d in
                        let pair: [Slot: Slot] = [.leftArm: .rightArm, .rightArm: .leftArm, .leftLeg: .rightLeg, .rightLeg: .leftLeg]
                        n = d.addMirror(of: p.id, name: p.name + " (mirrored)", board: p.board + Vec2(p.bounds.max.x - p.bounds.min.x + 6, 0), slot: pair[p.arrangement.slot] ?? p.arrangement.slot)
                    }
                    if let n { model.selection = .piece(n) }
                }
            } else {
                Button("Unlink Mirrored Piece") { model.edit { d in if let k = d.pieceIndex(p.id), let l = d.pieces[k].link, let m = d.pieceIndex(l) { d.pieces[k].link = nil; d.pieces[m].link = nil } } }
            }
            Button("Delete") { model.selection = .piece(p.id); model.deleteSelection() }
        }.controlSize(.small)
        Button("Duplicate") { var n: Int?; model.edit { n = $0.duplicate(p.id) }; if let n { model.selection = .piece(n) } }.controlSize(.small)
        NumberRow(title: p.link == nil ? "Copies" : "Pairs", unit: "", range: 1...20, step: 1, value: Binding(get: { Double(p.copies ?? 1) }, set: { v in model.editLive { d in
            for q in [p.id, p.link] { if let q, let k = d.pieceIndex(q) { d.pieces[k].copies = v < 1.5 ? nil : Int(v.rounded()) } }
        } }))
        if p.arrangement.place == nil { placement(p) }
    }
    @ViewBuilder private func placement(_ p: Piece) -> some View {
        Divider()
        head("Layer")
        Stepper(value: Binding(get: { p.arrangement.layer ?? 1 }, set: { v in
            model.edit { d in for q in [p.id, p.link] { if let q, let k = d.pieceIndex(q) { d.pieces[k].arrangement.layer = v < 2 ? nil : v } } }
            model.sim.reset()       // layers cannot change places once worn, so dress again
        }), in: 1...9) { Text("\(p.arrangement.layer ?? 1)").font(.system(size: 12, weight: .semibold)).monospacedDigit() + Text((p.arrangement.layer ?? 1) == 1 ? "  next to the body" : "  over layer \((p.arrangement.layer ?? 1) - 1)").font(.system(size: 11)) }
        Text("Higher numbers are worn over lower ones. One piece is enough to move the whole garment it is sewn to.").font(.system(size: 10)).foregroundStyle(.secondary)
        Divider()
        head("Placement Before Draping")
        Text("Where the piece starts around the body. You can also drag it in the 3D view while nothing is running. Within a layer, garments with a larger Distance are worn on the outside.").font(.system(size: 10)).foregroundStyle(.secondary)
        Picker("Position", selection: Binding(get: { p.arrangement.slot }, set: { v in piece(p.id) { $0.arrangement.slot = v } })) { ForEach(Slot.allCases) { Text($0.label).tag($0) } }.font(.system(size: 11))
        NumberRow(title: "Up / Down", unit: "cm", range: -80...80, value: Binding(get: { p.arrangement.dy }, set: { v in piece(p.id, live: true) { $0.arrangement.dy = v } }))
        NumberRow(title: "Sideways", unit: "cm", range: -60...60, value: Binding(get: { p.arrangement.dx }, set: { v in piece(p.id, live: true) { $0.arrangement.dx = v } }))
        NumberRow(title: "Distance", unit: "cm", range: 0...30, value: Binding(get: { p.arrangement.dist }, set: { v in piece(p.id, live: true) { $0.arrangement.dist = v } }))
        NumberRow(title: "Rotation", unit: "°", range: -180...180, step: 1, value: Binding(get: { p.arrangement.turn }, set: { v in piece(p.id, live: true) { $0.arrangement.turn = v } }))
        if let s = p.arrangement.shift {
            HStack {
                Text(String(format: "Moved in 3D by %.1f cm", simd_length(s))).foregroundStyle(.secondary)
                Button("Put Back") { piece(p.id) { $0.arrangement.shift = nil } }.controlSize(.small)
            }.font(.system(size: 11))
        }
        Button("Restart From Here (A)") { model.redress() }.controlSize(.small)
    }

    @ViewBuilder private var sofaTab: some View {
        head("Sofa Measurements")
        Group {
            size("Total Width", \.width, 150...350); size("Depth", \.depth, 60...130); size("Chaise Depth", \.chaiseDepth, 90...220)
            size("Arm Height", \.frameHeight, 35...110); size("Arm at Floor", \.frameBase, 5...40); size("Arm at Top", \.frameTop, 4...40); size("Inside Drop", \.innerDrop, 12...80)
        }
        Group {
            size("Seat Height", \.seatHeight, 25...60); size("Seat Thickness", \.seatThickness, 5...35); size("Seat Width", \.seatWidth, 60...250); size("Floor Gap", \.floorGap, 0...20)
            size("Pull-Out Width", \.pullWidth, 60...250); size("Pull-Out Depth", \.pullDepth, 30...120); size("Pull-Out Thick.", \.pullThickness, 4...35)
        }
        Group {
            size("Small Cushion", \.smallCushion, 30...80); size("Large Cushion", \.largeCushion, 30...90); size("Flange", \.flange, 0...6); size("Ease", \.ease, 0...6)
            Toggle("Chaise on the left", isOn: $sofa.chaiseOnLeft).font(.system(size: 11))
        }
        if let p = sofa.problem { Text(p).font(.system(size: 11)).foregroundStyle(.orange) }
        Button("Draft Covers From These") { model.redraftSofa(sofa) }.disabled(sofa.problem != nil || sofa == model.doc.sofa)
        Text("Drafting again replaces every piece, including changes made by hand. The parts are shown pulled apart; the pull-out mattress lies in front.").font(.system(size: 10)).foregroundStyle(.secondary)
            .onAppear { sofa = model.doc.sofa ?? SofaSpec() }
            .onChange(of: model.doc.sofa) { _, s in if let s { sofa = s } }
    }
    private func size(_ t: String, _ k: WritableKeyPath<SofaSpec, Double>, _ r: ClosedRange<Double>) -> some View {
        NumberRow(title: t, unit: "cm", range: r, step: 0.5, value: Binding(get: { sofa[keyPath: k] }, set: { sofa[keyPath: k] = $0 }))
    }

    @ViewBuilder private var bodyTab: some View {
        head("Body Measurements")
        Menu("Choose a Standard Size") { ForEach(BodySpec.presets, id: \.name) { b in Button(b.name) { model.edit { $0.body = b }; model.redress() } } }.font(.system(size: 11))
        row("Height", \.height, 80...200); row("Bust", \.bust, 45...130); row("Waist", \.waist, 40...125); row("Hips", \.hip, 45...135)
        row("Shoulders", \.shoulder, 22...54); row("Arm Length", \.arm, 24...70); row("Head", \.head, 16...27)
        Text("Changing these does not alter the pattern. Use the buttons below to start a new pattern drafted for this body.").font(.system(size: 10)).foregroundStyle(.secondary)
        Button("New T-Shirt for This Body") { model.new(shirt: true, skirt: false) }
        Button("New Skirt for This Body") { model.new(shirt: false, skirt: true) }
        Button("New T-Shirt and Skirt") { model.new(shirt: true, skirt: true) }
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
        Picker("Fabric", selection: $sel) { ForEach(model.doc.fabrics.indices, id: \.self) { Text(model.doc.fabrics[$0].name).tag($0) } }.font(.system(size: 11))
        Button("Use for All Pieces") { model.edit { d in for k in d.pieces.indices { d.pieces[k].fabric = i } } }
            .controlSize(.small).disabled(model.doc.pieces.allSatisfy { $0.fabric == i })
        TextField("Name", text: bind(i, \.name)).textFieldStyle(.roundedBorder).font(.system(size: 12))
        ColorPicker("Color", selection: Binding(get: { Color(red: f.color.x, green: f.color.y, blue: f.color.z) }, set: { c in
            if let n = NSColor(c).usingColorSpace(.sRGB) { model.editLive { $0.fabrics[i].color = [n.redComponent, n.greenComponent, n.blueComponent] } }
        })).font(.system(size: 11))
        NumberRow(title: "Weight", unit: "g/m²", range: 40...600, step: 5, value: bind(i, \.density))
        log("Stiffness", i, \.stretch, 4.3...6.7); log("Bias", i, \.shear, 4...6.4); log("Bending", i, \.bend, 0.5...3.3)
        Text("Stiffness (along the grain), Bias and Bending run from 0 to 100. They are rough guides, not measurements of real fabric.").font(.system(size: 10)).foregroundStyle(.secondary)
        Divider()
        Text("Surface").font(.system(size: 12, weight: .semibold))
        Picker("Texture", selection: bind(i, \.surface.weave)) { ForEach(Weave.allCases) { Text($0.label).tag($0) } }.font(.system(size: 11))
        NumberRow(title: "Yarn Size", unit: "mm", range: 0.2...6, value: bind(i, \.surface.yarn))
        percent("Relief", i, \.surface.relief); percent("Shine", i, \.surface.shine); percent("Fuzz", i, \.surface.fuzz); percent("Unevenness", i, \.surface.slub)
        Text("Surface settings change only how the fabric looks, not how it drapes. Zoom in on the 3D view to see the texture.").font(.system(size: 10)).foregroundStyle(.secondary)
        Divider()
        Button("Duplicate This Fabric") { model.edit { var n = f; n.name += " 2"; $0.fabrics.append(n) }; sel = model.doc.fabrics.count - 1 }.controlSize(.small)
    }
    private func bind<T>(_ i: Int, _ k: WritableKeyPath<Fabric, T>) -> Binding<T> { Binding(get: { model.doc.fabrics[i][keyPath: k] }, set: { v in model.editLive { $0.fabrics[i][keyPath: k] = v } }) }
    private func percent(_ t: String, _ i: Int, _ k: WritableKeyPath<Fabric, Double>) -> some View {
        NumberRow(title: t, unit: "", range: 0...100, step: 1, value: Binding(get: { model.doc.fabrics[i][keyPath: k] * 100 }, set: { v in model.editLive { $0.fabrics[i][keyPath: k] = v / 100 } }))
    }
    private func log(_ t: String, _ i: Int, _ k: WritableKeyPath<Fabric, Double>, _ r: ClosedRange<Double>) -> some View {
        let w = r.upperBound - r.lowerBound
        return NumberRow(title: t, unit: "", range: 0...100, step: 1, value: Binding(get: { (log10(model.doc.fabrics[i][keyPath: k]) - r.lowerBound) / w * 100 }, set: { v in model.editLive { $0.fabrics[i][keyPath: k] = pow(10, r.lowerBound + v / 100 * w) } }))
    }
}
