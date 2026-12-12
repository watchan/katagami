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
                .navigationTitle((model.url?.deletingPathExtension().lastPathComponent ?? "名称未設定") + (model.dirty ? " — 未保存" : ""))
        }
        .defaultSize(width: 1440, height: 860)
        .commands {
            CommandGroup(replacing: .newItem) {
                Menu("新規") {
                    Button("T シャツ") { model.new(shirt: true, skirt: false) }.keyboardShortcut("n")
                    Button("スカート") { model.new(shirt: false, skirt: true) }
                    Button("T シャツとスカート") { model.new(shirt: true, skirt: true) }
                    Button("白紙") { model.new(shirt: false, skirt: false) }
                }
                Button("開く…") { model.open() }.keyboardShortcut("o")
            }
            CommandGroup(replacing: .saveItem) {
                Button("保存") { model.save() }.keyboardShortcut("s")
                Button("別名で保存…") { model.save(as: true) }.keyboardShortcut("s", modifiers: [.command, .shift])
                Divider()
                Button("型紙を書き出す（A4 分割 PDF）…") { model.exportPDF(.a4Tiles) }.keyboardShortcut("e")
                Button("型紙を書き出す（1 枚の実寸 PDF）…") { model.exportPDF(.onePage) }
            }
            CommandGroup(replacing: .undoRedo) {
                Button("取り消す") { if let t = NSApp.keyWindow?.firstResponder as? NSTextView { t.undoManager?.undo() } else { model.undo() } }.keyboardShortcut("z")
                Button("やり直す") { if let t = NSApp.keyWindow?.firstResponder as? NSTextView { t.undoManager?.redo() } else { model.redo() } }.keyboardShortcut("z", modifiers: [.command, .shift])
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

    /// 片手で届く左手側のキーだけを使う。右手はマウス。
    @MainActor static func key(_ e: NSEvent) -> Bool {
        guard e.modifierFlags.intersection([.command, .control, .option]).isEmpty, NSApp.modalWindow == nil,
              !(NSApp.keyWindow?.firstResponder is NSTextView), !(NSApp.keyWindow is NSPanel) else { return false }
        let m = AppModel.shared
        // かな入力中でも効くように、文字ではなくキーの位置で見る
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
                                HStack(spacing: 4) { Image(systemName: t.icon); Text(t.label).fixedSize(); Text(t.key).font(.system(size: 9, design: .monospaced)).opacity(0.6) }
                                    .font(.system(size: 11)).padding(.horizontal, 7).padding(.vertical, 5)
                                    .background(model.tool == t ? Color.accentColor : Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 6))
                                    .foregroundStyle(model.tool == t ? Color.white : Color.primary)
                            }.buttonStyle(.plain).help(t.hint)
                        }
                        Spacer(minLength: 0)
                        Toggle("縫い代", isOn: $model.showAllowance).toggleStyle(.checkbox).font(.system(size: 11)).fixedSize()
                    }.padding(8)
                    PatternView(model: model)
                    Text(model.message ?? model.tool.hint).font(.system(size: 11)).foregroundStyle(model.message == nil ? .secondary : .primary).lineLimit(2)
                        .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading).padding(.horizontal, 10)
                }.frame(minWidth: 560, idealWidth: 640)
                VStack(spacing: 0) {
                    HStack(spacing: 8) {
                        Button { model.running.toggle() } label: { Label(model.running ? "止める" : "着せる", systemImage: model.running ? "pause.fill" : "play.fill") }.buttonStyle(.borderedProminent).help("Space")
                        Button("着せ直す") { model.redress() }.help("A: 縫う前の位置に戻す")
                        Toggle("伸び", isOn: $model.showStrain).toggleStyle(.button).help("S: 布が引っ張られている所を色で表示")
                        Toggle("体", isOn: $model.showBody).toggleStyle(.button).help("D")
                        Spacer(minLength: 0)
                        Picker("細かさ", selection: $model.spacing) { Text("粗い").tag(2.0); Text("標準").tag(1.4); Text("細かい").tag(1.0) }.fixedSize()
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
                ForEach([(0.20, "20% 以上伸びている"), (0.10, "10%"), (0.04, "4%"), (0.0, "伸びなし"), (-0.05, "縮んでいる")], id: \.0) { v, t in
                    let c = SceneRenderer.strainColor(Float(v))
                    HStack(spacing: 6) { RoundedRectangle(cornerRadius: 2).fill(Color(.sRGBLinear, red: Double(c.x), green: Double(c.y), blue: Double(c.z))).frame(width: 14, height: 10); Text(t) }
                }
            }.font(.system(size: 10)).foregroundStyle(.white).padding(8).background(.black.opacity(0.45), in: RoundedRectangle(cornerRadius: 6)).padding(10)
        }
    }
    private var statusText: String {
        let s = model.status
        if s.building { return "体を作っています…" }
        if model.running { return s.seam < 1 ? "縫い合わせ中 \(Int(s.seam * 100))%" : "布をドラッグで引っ張る　背景のドラッグで回す（Option で布の上でも回せる）　Shift で移動" }
        return s.dressed ? "停止中。型紙を変えると着姿にも反映されます" : "「着せる」(Space) で型紙を縫い合わせて体に着せます"
    }
}
