// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 watchan

import SwiftUI
import KatagamiCore

extension AppModel { func redress() { running = false; sim.reset() } }

@main struct KatagamiApp: App {
    @NSApplicationDelegateAdaptor(Delegate.self) var delegate
    @StateObject private var model = AppModel.shared
    var body: some Scene {
        Window("Katagami", id: "main") {
            ContentView(model: model).frame(minWidth: 1080, minHeight: 640)
                .navigationTitle((model.url?.deletingPathExtension().lastPathComponent ?? "Untitled") + (model.dirty ? " — Edited" : ""))
        }
        .defaultSize(width: 1440, height: 860)
        .commands {
            CommandGroup(replacing: .newItem) {
                Menu("New") {
                    Button("T-Shirt") { model.new(shirt: true, skirt: false) }.keyboardShortcut("n")
                    Button("Skirt") { model.new(shirt: false, skirt: true) }
                    Button("T-Shirt and Skirt") { model.new(shirt: true, skirt: true) }
                    Menu("Child\u{2019}s T-Shirt and Shorts") { ForEach(BodySpec.children, id: \.name) { b in Button("Size \(Int(b.height))") { model.newChild(b) } } }
                    Button("Corner Sofa-Bed Covers") { model.newSofa(SofaSpec()) }
                    Button("Blank") { model.new(shirt: false, skirt: false) }
                }
                Button("Open…") { model.open() }.keyboardShortcut("o")
            }
            CommandGroup(replacing: .saveItem) {
                Button("Save") { model.save() }.keyboardShortcut("s")
                Button("Save As…") { model.save(as: true) }.keyboardShortcut("s", modifiers: [.command, .shift])
                Divider()
                Button("Export Pattern as A4 Pages…") { model.exportPDF(.a4Tiles) }.keyboardShortcut("e")
                Button("Export Pattern as One Full-Size Page…") { model.exportPDF(.onePage) }
            }
            CommandGroup(replacing: .undoRedo) {
                Button("Undo") { if let t = NSApp.keyWindow?.firstResponder as? NSTextView { t.undoManager?.undo() } else { model.undo() } }.keyboardShortcut("z")
                Button("Redo") { if let t = NSApp.keyWindow?.firstResponder as? NSTextView { t.undoManager?.redo() } else { model.redo() } }.keyboardShortcut("z", modifiers: [.command, .shift])
            }
        }
    }
}

final class Delegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ n: Notification) {
        NSApp.setActivationPolicy(.regular); NSApp.activate(ignoringOtherApps: true)
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { e in MainActor.assumeIsolated { Self.key(e) ? nil : e } }
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ s: NSApplication) -> Bool { true }
    func applicationShouldTerminate(_ s: NSApplication) -> NSApplication.TerminateReply { MainActor.assumeIsolated { AppModel.shared.confirmDiscard() } ? .terminateNow : .terminateCancel }
    func application(_ app: NSApplication, open urls: [URL]) { MainActor.assumeIsolated { if let u = urls.first, AppModel.shared.confirmDiscard() { AppModel.shared.open(u) } } }

    /// Every shortcut is within reach of the left hand; the right hand stays on the mouse.
    @MainActor static func key(_ e: NSEvent) -> Bool {
        guard e.modifierFlags.intersection([.command, .control, .option]).isEmpty, NSApp.modalWindow == nil,
              !(NSApp.keyWindow?.firstResponder is NSTextView), !(NSApp.keyWindow is NSPanel) else { return false }
        let m = AppModel.shared
        if e.isARepeat { return true }
        // Match key positions, not characters, so shortcuts work with any input method
        switch e.keyCode {
        case 12: m.tool = .select
        case 13: m.tool = .addPoint
        case 14: m.tool = .curve
        case 15: m.tool = .sew
        case 17: m.tool = .pen
        case 5: m.tool = .rect
        case 49: m.running.toggle()
        case 0: m.redress()
        case 1: m.showStrain.toggle()
        case 2: m.showBody.toggle()
        case 3: m.fitRequest += 1
        case 7, 51, 117: m.deleteSelection()
        case 53: m.tool = .select; m.selection = .none
        default: return false
        }
        return true
    }
}

struct ContentView: View {
    @ObservedObject var model: AppModel
    var body: some View {
        HStack(spacing: 0) {
            HSplitView {
                VStack(spacing: 0) {
                    HStack(spacing: 4) {
                        ForEach(Tool.allCases) { t in
                            Button { model.tool = t } label: {
                                HStack(spacing: 4) { Image(systemName: t.icon); Text(t.label).fixedSize(); Text(t.key).font(.system(size: 9, design: .monospaced)).opacity(0.6).fixedSize() }
                                    .font(.system(size: 11)).padding(.horizontal, 7).padding(.vertical, 5)
                                    .background(model.tool == t ? Color.accentColor : Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 6))
                                    .foregroundStyle(model.tool == t ? Color.white : Color.primary)
                            }.buttonStyle(.plain).help(t.hint)
                        }
                        Spacer(minLength: 0)
                        Button("Fit") { model.fitRequest += 1 }.controlSize(.small).fixedSize().help("F: show everything in both views")
                        Toggle("Allowance", isOn: $model.showAllowance).toggleStyle(.checkbox).font(.system(size: 11)).fixedSize()
                    }.padding(8)
                    PatternView(model: model)
                    Text(model.message ?? model.tool.hint).font(.system(size: 11)).foregroundStyle(model.message == nil ? .secondary : .primary).lineLimit(2)
                        .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading).padding(.horizontal, 10)
                }.frame(minWidth: 590, idealWidth: 640)
                VStack(spacing: 0) {
                    HStack(spacing: 8) {
                        Button { model.running.toggle() } label: { Label(model.running ? "Pause" : "Drape", systemImage: model.running ? "pause.fill" : "play.fill") }.buttonStyle(.borderedProminent).help("Space")
                        Button("Reset") { model.redress() }.help("A: return to the position before sewing")
                        Toggle("Strain", isOn: $model.showStrain).toggleStyle(.button).help("S: color the fabric by how much it is stretched")
                        Toggle(model.doc.sofa == nil ? "Body" : "Sofa", isOn: $model.showBody).toggleStyle(.button).help("D")
                        Spacer(minLength: 0)
                        Picker("Detail", selection: $model.spacing) { Text("Low").tag(2.0); Text("Medium").tag(1.4); Text("High").tag(1.0) }.fixedSize()
                    }.controlSize(.small).padding(8)
                    SceneView(model: model).overlay(alignment: .bottomLeading) { legend }
                    Text(statusText).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(2).frame(maxWidth: .infinity, minHeight: 28, alignment: .leading).padding(.horizontal, 10)
                }.frame(minWidth: 400)
            }
            Divider()
            Inspector(model: model)
        }
    }
    @ViewBuilder private var legend: some View {
        if model.showStrain {
            VStack(alignment: .leading, spacing: 3) {
                ForEach([(0.20, "20% or more stretched"), (0.10, "10%"), (0.04, "4%"), (0.0, "Relaxed"), (-0.05, "Compressed")], id: \.0) { v, t in
                    let c = SceneRenderer.strainColor(Float(v))
                    HStack(spacing: 6) { RoundedRectangle(cornerRadius: 2).fill(Color(.sRGBLinear, red: Double(c.x), green: Double(c.y), blue: Double(c.z))).frame(width: 14, height: 10); Text(t) }
                }
            }.font(.system(size: 10)).foregroundStyle(.white).padding(8).background(.black.opacity(0.45), in: RoundedRectangle(cornerRadius: 6)).padding(10)
        }
    }
    private var statusText: String {
        let s = model.status
        if s.building { return "Building the form…" }
        if model.running { return s.seam < 1 ? "Sewing \(Int(s.seam * 100))%" : "Left-drag: pull the fabric, or orbit from the background. Right-drag: orbit. Middle-drag or Shift-drag: pan. Wheel: zoom." }
        return s.dressed ? "Paused. Left-drag: move a garment as it is, or orbit from the background. Right-drag: orbit. Pattern edits still update the garment." : "Press Drape (Space) to sew the pieces together. Left-drag: move a piece, or orbit from the background. Right-drag: orbit. Middle-drag: pan."
    }
}
