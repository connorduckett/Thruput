import AppKit
import SwiftUI
import TPEngine
import UniformTypeIdentifiers

enum Page: Int { case mix, edit, settings }

/// Mode switch, transport, clock, page tabs and status.
final class TopBar: NSView {
    override var isFlipped: Bool { true }; weak var root: RootView?; private var st = TPStatus(); private var s: Session { .shared }; private var secs = false
    static let H: CGFloat = 62
    private var logo: CGRect { CGRect(x: 14, y: 15, width: 32, height: 32) }; private func mode(_ i: Int) -> CGRect { CGRect(x: 62 + CGFloat(i) * 118, y: 15, width: 116, height: 32) }
    private func trans(_ i: Int) -> CGRect { CGRect(x: 318 + CGFloat(i) * 42, y: 13, width: 38, height: 36) }; private var clock: CGRect { CGRect(x: 540, y: 11, width: 184, height: 40) }; private func tab(_ p: Int) -> CGRect { CGRect(x: 742 + CGFloat(p) * 68, y: 15, width: 66, height: 32) }; private var plus: CGRect { CGRect(x: 954, y: 15, width: 56, height: 32) }; private var options: CGRect { CGRect(x: 1014, y: 15, width: 72, height: 32) }; private var narrow: CGRect { CGRect(x: 1090, y: 15, width: 68, height: 32) }; private var clipsR: CGRect { CGRect(x: bounds.width - 58, y: 15, width: 46, height: 32) }; private static let statusX: CGFloat = 1162
    func tick() { tp_status(&st); needsDisplay = true }
    override func draw(_ d: CGRect) {
        let v = s.virtualMode; Draw.fill(bounds, v ? Theme.indigo : Theme.charcoal); Draw.fill(CGRect(x: 0, y: bounds.height - 2, width: bounds.width, height: 2), s.recording ? Theme.rec : Theme.line); NSApp.applicationIconImage.draw(in: logo.insetBy(dx: -3, dy: -3), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        Draw.fill(mode(0).union(mode(1)).insetBy(dx: -2, dy: -2), Theme.back.withAlphaComponent(0.6), 7); for (i, t) in ["Recording", "Virtual Playback"].enumerated() { let on = (i == 1) == v; if on { Draw.fill(mode(i), i == 0 ? Theme.slate : Theme.accent, 5) }; Draw.text(t, mode(i), Theme.font(11, .semibold), on ? (i == 0 ? Theme.text : Theme.back) : Theme.dim, .center) }
        for (i, n) in ["backward.end.fill", "stop.fill", "play.fill", "record.circle", "repeat"].enumerated() { let on = [false, false, s.playing, s.recording, s.project.loopOn][i], off = i == 3 && v; Draw.fill(trans(i), on ? [Theme.slate, Theme.slate, Theme.green, Theme.rec, Theme.accent][i] : Theme.back.withAlphaComponent(0.5), 6); Draw.symbol(n, trans(i), on ? Theme.back : off ? Theme.faint.withAlphaComponent(0.4) : i == 3 ? Theme.rec : Theme.text, i == 3 ? 17 : 13) }
        Draw.fill(clock, Theme.well, 6); let t = Double(s.position) / s.project.rate; Draw.text(String(format: "%02d:%02d:%02d.%03d", Int(t) / 3600, Int(t) / 60 % 60, Int(t) % 60, Int(t * 1000) % 1000), clock, Theme.mono(22, .medium), s.recording ? Theme.rec : Theme.text, .center)
        for (i, n) in ["Mix", "Edit", "Settings"].enumerated() { let on = root?.page.rawValue == i; Draw.fill(tab(i), on ? Theme.text : Theme.back.withAlphaComponent(0.35), 6); Draw.text(n, tab(i), Theme.font(12, .semibold), on ? Theme.back : Theme.text, .center) }
        if root?.page != .settings { Draw.fill(plus, Theme.back.withAlphaComponent(0.35), 6); Draw.text("+ Add", plus, Theme.font(12, .semibold), Theme.text, .center); Draw.fill(options, Theme.back.withAlphaComponent(0.35), 6); Draw.text("Options", CGRect(x: options.minX, y: options.minY, width: options.width - 14, height: options.height), Theme.font(12, .semibold), Theme.text, .center); Draw.symbol("chevron.down", CGRect(x: options.maxX - 20, y: options.minY, width: 14, height: options.height), Theme.dim, 8) }
        if root?.page == .mix { Draw.fill(narrow, Prefs.fadersOnly ? Theme.accent : Theme.back.withAlphaComponent(0.35), 6); Draw.text("Faders only", narrow, Theme.font(11, .medium), Prefs.fadersOnly ? Theme.back : Theme.dim, .center) }
        if root?.page != .settings { Draw.fill(clipsR, Prefs.clipList ? Theme.accent : Theme.back.withAlphaComponent(0.35), 6); Draw.text("Clips", clipsR, Theme.font(12, .semibold), Prefs.clipList ? Theme.back : Theme.text, .center) }
        let x = Self.statusX, w = bounds.width - x - 66; guard w > 50 else { return }; let bad = st.overloads + st.diskUnderruns + st.recordOverflows; let r = CGRect(x: x, y: 12, width: w, height: 14)
        let update: Bool; if case .available = Updater.shared.state { update = true } else { update = false }
        Draw.text(update ? "Update available" : st.running ? String(format: "%g kHz  %d in  %d out", st.rate / 1000, st.inputs, st.outputs) : "Audio stopped", r, Theme.mono(10), update ? Theme.green : st.running ? Theme.dim : Theme.mute, .right); Draw.text(bad > 0 ? "\(bad) dropouts (click to clear)" : String(format: "Load %.0f%%", st.load * 100), r.offsetBy(dx: 0, dy: 20), Theme.mono(10), bad > 0 ? Theme.mute : Theme.dim, .right)
    }
    /// Quick settings kept within reach of the transport.
    static func optionsMenu() -> NSMenu {
        NSMenu(items: [.sectionHeader(title: "When playback stops"), ActionItem("Leave the playhead where it stopped", on: !Prefs.returnOnStop) { Prefs.returnOnStop = false }, ActionItem("Go back to where it started playing", on: Prefs.returnOnStop) { Prefs.returnOnStop = true },
            .sectionHeader(title: "While playing"), ActionItem("Scroll the Edit page with the playhead", on: Prefs.follow) { Prefs.follow.toggle() }])
    }
    override func mouseDown(with e: NSEvent) {
        let p = convert(e.locationInWindow, from: nil); for i in 0..<2 where mode(i).contains(p) { if s.recording { NSSound.beep() } else { s.setVirtual(i == 1) } }
        for i in 0..<5 where trans(i).contains(p) { switch i { case 0: s.locate(0); case 1: s.stop(); case 2: if !s.playing { s.playStop() }; case 3: s.toggleRecord(); default: s.edit("Loop") { $0.loopOn.toggle() } } }
        if plus.contains(p), root?.page != .settings { let a = AppDelegate.shared; a.addTracks(); return }
        if options.contains(p), root?.page != .settings { Self.optionsMenu().pop(self, options); return }
        if clipsR.contains(p) { if root?.page != .settings { root?.toggleClips() }; return }
        for i in 0..<3 where tab(i).contains(p) { root?.show(Page(rawValue: i)!) }; if narrow.contains(p), root?.page == .mix { Prefs.fadersOnly.toggle(); root?.mix.refresh() }; if p.x > Self.statusX { if case .available = Updater.shared.state { root?.show(.settings) } else { tp_clear_errors() } }; needsDisplay = true
    }
}

final class RootView: NSView {
    override var isFlipped: Bool { true }; let top = TopBar(), mix = MixView(), edit = EditView(), clips = ClipList(), settings = NSHostingView(rootView: SettingsPage()); private(set) var page = Page.mix
    override init(frame: CGRect) { super.init(frame: frame); wantsLayer = true; top.root = self; clips.root = self; [mix, edit, clips, top].forEach(addSubview); show(.mix); registerForDraggedTypes([.fileURL]) }; required init?(coder: NSCoder) { fatalError() }
    override func layout() { super.layout(); top.frame = CGRect(x: 0, y: 0, width: bounds.width, height: TopBar.H); let h = bounds.height - TopBar.H, side = clips.isHidden ? 0 : ClipList.W; for v in [mix, edit] as [NSView] { v.frame = CGRect(x: 0, y: TopBar.H, width: bounds.width - side, height: h) }; settings.frame = CGRect(x: 0, y: TopBar.H, width: bounds.width, height: h); clips.frame = CGRect(x: bounds.width - ClipList.W, y: TopBar.H, width: ClipList.W, height: h) }
    func toggleClips() { Prefs.clipList.toggle(); show(page) }
    func show(_ p: Page) { page = p; mix.isHidden = p != .mix; edit.isHidden = p != .edit; clips.isHidden = p == .settings || !Prefs.clipList; needsLayout = true; clips.refresh(); /* A hidden SwiftUI view still takes the mouse: it passes clicks on but keeps drags, so faders didn't move. It is only in the window while it is showing. */ if p != .settings { settings.removeFromSuperview() } else if settings.superview == nil { addSubview(settings, positioned: .below, relativeTo: top); needsLayout = true }; window?.makeFirstResponder(p == .mix ? mix : p == .edit ? edit : settings); mix.refresh(); edit.refresh(); top.needsDisplay = true; if p == .settings { NotificationCenter.default.post(name: .settingsShown, object: nil) } }
    private func audio(_ i: NSDraggingInfo) -> [URL] { (i.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingContentsConformToTypes: [UTType.audio.identifier]]) as? [URL]) ?? [] }
    override func draggingEntered(_ i: NSDraggingInfo) -> NSDragOperation { audio(i).isEmpty ? [] : .copy }; override func performDragOperation(_ i: NSDraggingInfo) -> Bool { let u = audio(i).sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }; Session.shared.importAudio(u, toList: !clips.isHidden && clips.frame.contains(convert(i.draggingLocation, from: nil))); return !u.isEmpty }
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation, NSWindowDelegate {
    static let shared = AppDelegate(); private var win: NSWindow!, root: RootView!, timer: Timer?, n = 0; private var s: Session { .shared }

    func applicationDidFinishLaunching(_ n: Notification) {
        let check = SelfCheck.begin(); if check, let i = NSImage(contentsOfFile: "build/icon.png") { NSApp.applicationIconImage = i }; tp_init(); NSApp.appearance = NSAppearance(named: .darkAqua); if UserDefaults.standard.object(forKey: "out") == nil { firstRunDevices() }; buildMenus()
        root = RootView(frame: CGRect(x: 0, y: 0, width: 1360, height: 860)); win = NSWindow(contentRect: root.frame, styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false); win.contentView = root; win.minSize = CGSize(width: 1280, height: 640); win.title = "Thruput"; win.titlebarAppearsTransparent = true; win.backgroundColor = Theme.charcoal; win.delegate = self; win.isReleasedWhenClosed = false; win.center(); if check { NSApp.setActivationPolicy(.prohibited); root.layoutSubtreeIfNeeded(); return SelfCheck.start(root, win) }; win.setFrameAutosaveName("main"); win.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true)
        let t = Timer(timeInterval: 1 / 30, repeats: true) { [unowned self] _ in tick() }; RunLoop.main.add(t, forMode: .common); timer = t; NotificationCenter.default.addObserver(forName: .session, object: nil, queue: nil) { [unowned self] _ in win.title = s.project.name }
        if CommandLine.arguments.contains("--update-now") { Task { let u = Updater.shared; await u.check(); if case .available(let r) = u.state { await u.install(r) }; print(u.state); NSApp.terminate(nil) }; return }   // scripted updates
        if !opened { let l = Prefs.last; if l.isEmpty || !FileManager.default.fileExists(atPath: l) || !open(URL(fileURLWithPath: l)) { newSession() } }; root.show(.mix); Control.shared.update(); if Prefs.autoUpdate { Task { await Updater.shared.check(quiet: true) } }
    }
    private var opened = false
    /// Start on the system's current output; inputs wait until the user picks a device, so nothing listens uninvited.
    private func firstRunDevices() { Prefs.outputUID = AVDefault.outputUID() ?? "" }
    private func tick() { n += 1; s.tick(); Meters.shared.poll(); if root.page == .mix { root.mix.tick() } else if root.page == .edit { root.edit.tick() }; if n % 3 == 0 { root.top.tick(); s.checkHealth() }; PluginWindow.tickAll() }
    /// Swaps the open session from outside the usual dialogs.
    func replaceSession(_ f: () throws -> Void) throws { PluginWindow.closeAll(); try f(); opened = true; if let w = win, let x = w.attachedSheet { w.endSheet(x) }; root.show(root.page) }
    func openFor(_ u: URL) throws { var d: ObjCBool = false; FileManager.default.fileExists(atPath: u.path, isDirectory: &d); let all = d.boolValue ? try FileManager.default.contentsOfDirectory(at: u, includingPropertiesForKeys: nil).filter { $0.pathExtension == "thruput" } : [u], f = all.first { $0.deletingPathExtension().lastPathComponent == u.lastPathComponent } ?? all.first; guard let f, f.pathExtension == "thruput" else { throw DrumFix.Problem("There is no Thruput session there.") }; try replaceSession { try s.open(f) } }
    @discardableResult private func open(_ u: URL) -> Bool { PluginWindow.closeAll(); do { try s.open(u); opened = true; return true } catch { warn("“\(u.lastPathComponent)” couldn't be opened", error.localizedDescription); return false } }
    func application(_ a: NSApplication, open urls: [URL]) { if let u = urls.first(where: { $0.pathExtension == "thruput" }), !s.recording { tp_init(); open(u) } }
    func applicationShouldTerminateAfterLastWindowClosed(_ a: NSApplication) -> Bool { !SelfCheck.active }
    func windowShouldClose(_ w: NSWindow) -> Bool { NSApp.terminate(nil); return false }
    func applicationShouldTerminate(_ a: NSApplication) -> NSApplication.TerminateReply {
        if s.recording { let q = NSAlert(); q.messageText = "Stop recording and quit?"; q.informativeText = "The take so far will be saved."; q.addButton(withTitle: "Keep Recording"); q.addButton(withTitle: "Stop and Quit"); if q.runModal() == .alertFirstButtonReturn { return .terminateCancel } }; if s.busy { return .terminateCancel }; s.stop(); s.save(); tp_audio_stop(); Control.shared.stop(); return .terminateNow
    }

    // MARK: Commands
    @objc func newSession() { guard !s.recording, win.attachedSheet == nil else { return }; let w = NSWindow(contentViewController: NSHostingController(rootView: NewSession { [unowned self] ok in if let x = win.attachedSheet { win.endSheet(x) }; if ok { PluginWindow.closeAll() }; root.show(root.page) })); win.beginSheet(w) }
    @objc func openSession() { openPanel() }
    @discardableResult func openPanel() -> Bool { guard !s.recording else { return false }; let o = NSOpenPanel(); o.allowedContentTypes = [UTType(filenameExtension: "thruput")!]; o.directoryURL = Prefs.folder; return o.runModal() == .OK && o.url.map { open($0) } ?? false }
    @objc func save() { s.save() }; @objc func undo() { s.undo() }; @objc func redo() { s.redo() }
    @objc func importToList() { guard !s.recording, s.folder != nil else { return NSSound.beep() }; let o = NSOpenPanel(); o.allowedContentTypes = [.audio]; o.allowsMultipleSelection = true; o.prompt = "Add to Clip List"; if o.runModal() == .OK { if !Prefs.clipList { root.toggleClips() }; s.importAudio(o.urls.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }, toList: true) } }
    @objc func clipList() { if root.page == .settings { root.show(.edit) }; root.toggleClips() }
    @objc func stems() { let v = s.project.strips.flatMap(\.clips).filter { s.selectedClips.contains($0.id) }; if v.isEmpty { warn("Select a clip first", "Click the song on the Edit page or in the clip list, then choose this again.") } else { StemsWindow.open(v) } }
    @objc func importAudio() { let o = NSOpenPanel(); o.allowedContentTypes = [.audio]; o.allowsMultipleSelection = true; if o.runModal() == .OK { s.importAudio(o.urls.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }) } }
    @objc func export() { if let m = s.project.masters.first { exportMix(m) } }
    func exportMix(_ t: Strip) { guard !s.recording else { return }; let p = NSSavePanel(); p.allowedContentTypes = [.wav]; p.nameFieldStringValue = "\(s.project.name) \(t.name).wav"; p.message = s.project.loopOn ? "Exports the loop range." : "Exports the whole session."; if p.runModal() == .OK, let u = p.url { s.bounce(t, to: u, bits: 24) } }
    @objc func addTracks() { guard !s.recording, win.attachedSheet == nil else { return }; let w = NSWindow(contentViewController: NSHostingController(rootView: AddChannels { [unowned self] in if let x = win.attachedSheet { win.endSheet(x) }; if root.page == .mix, let id = s.project.strips.first(where: { self.s.selectedStrips.contains($0.id) })?.id { root.mix.reveal(id) }; root.show(root.page) })); win.beginSheet(w) }
    @objc func drums() { guard !s.recording else { return }; root.show(.edit); DrumFix.shared.open() }
    private func add(_ k: Kind, _ around: Bool = false) { let id = s.add(k, around: around ? s.selectedStrips : []); if root.page == .mix { root.mix.reveal(id) } }
    @objc func addAux() { add(.aux) }; @objc func addGroup() { add(.group, true) }; @objc func addDCA() { add(.dca, true) }; @objc func addLR() { add(.master) }
    @objc func deleteStrips() { s.remove(s.selectedStrips) }; @objc func selectAllStrips() { if root.page == .edit, !s.project.strips.allSatisfy(\.clips.isEmpty) { s.selectedClips = Set(s.project.strips.flatMap(\.clips).map(\.id)) } else { s.selectedStrips = Set(s.project.strips.filter { $0.kind == .track }.map(\.id)) } }
    @objc func delete() { if !s.recording, root.clips.rows.removePicked() { return }; if !s.recording, root.page == .edit, !s.selectedEdges.isEmpty { s.removeFades() } else if !s.recording, root.page == .edit, !s.selectedClips.isEmpty { s.deleteClips() } else { NSSound.beep() } }
    @objc func fade() { if root.page == .edit { s.addFades() } else { NSSound.beep() } }; @objc func clipPanel() { if root.page == .edit, !s.recording { root.edit.openClipPanel() } else { NSSound.beep() } }
    @objc func split() { s.split() }; @objc func duplicate() { s.duplicateClips() }; @objc func marker() { let at = s.position; s.edit("Add Marker") { $0.markers.append(Marker(name: "Marker \($0.markers.count + 1)", at: at)); $0.markers.sort { $0.at < $1.at } } }
    @objc func play() { s.playStop() }; @objc func record() { s.toggleRecord() }; @objc func rtz() { s.locate(0) }; @objc func loop() { s.edit("Loop") { $0.loopOn.toggle() } }; @objc func prevMarker() { s.locate(s.project.markers.last { $0.at < s.position - Int64(s.project.rate / 2) }?.at ?? 0) }; @objc func nextMarker() { if let m = s.project.markers.first(where: { $0.at > s.position }) { s.locate(m.at) } }
    @objc func modeRec() { s.setVirtual(false) }; @objc func modeVP() { s.setVirtual(true) }; @objc func mixPage() { root.show(.mix) }; @objc func editPage() { root.show(.edit) }; @objc func swapPage() { root.show(root.page == .mix ? .edit : .mix) }; @objc func settings() { root.show(.settings) }; @objc func fadersOnly() { Prefs.fadersOnly.toggle(); root.show(.mix) }
    @objc func zoomIn() { root.edit.zoom(0.6) }; @objc func zoomOut() { root.edit.zoom(1.6) }; @objc func zoomFit() { root.edit.zoomFit() }; @objc func taller() { root.edit.laneZoom(16) }; @objc func shorter() { root.edit.laneZoom(-16) }
    @objc func showVolumes() { s.update { p in for i in p.strips.indices where p.strips[i].kind == .track || p.strips[i].autos != nil { p.strips[i].autoView = .fader } }; root.show(.edit) }; @objc func showWaves() { s.update { p in for i in p.strips.indices { p.strips[i].autoView = nil } }; root.show(.edit) }; @objc func clearAutos() { s.edit("Clear All Automation") { p in for i in p.strips.indices { p.strips[i].autos = nil } } }
    @objc func clearSolo() { s.edit("Clear Solos") { p in for i in p.strips.indices { p.strips[i].solo = false } } }; @objc func updates() { root.show(.settings); Task { await Updater.shared.check() } }; @objc func site() { NSWorkspace.shared.open(URL(string: "https://github.com/\(Updater.repo)")!) }

    func validateMenuItem(_ i: NSMenuItem) -> Bool {
        if win?.attachedSheet != nil, i.action != #selector(NSApplication.terminate(_:)) { return false }
        switch i.action { case #selector(undo): i.title = s.undoName.map { "Undo \($0)" } ?? "Undo"; return s.undoName != nil && !s.recording; case #selector(redo): i.title = s.redoName.map { "Redo \($0)" } ?? "Redo"; return s.redoName != nil && !s.recording; case #selector(modeRec): i.state = s.virtualMode ? .off : .on; case #selector(modeVP): i.state = s.virtualMode ? .on : .off; case #selector(fadersOnly): i.state = Prefs.fadersOnly ? .on : .off; case #selector(clipList): i.state = Prefs.clipList ? .on : .off; case #selector(loop): i.state = s.project.loopOn ? .on : .off; case #selector(newSession), #selector(openSession), #selector(importAudio), #selector(importToList), #selector(stems), #selector(split), #selector(duplicate), #selector(export), #selector(drums), #selector(addTracks): return !s.recording; default: break }; return true
    }
    private func buildMenus() {
        let bar = NSMenu(); func menu(_ t: String, _ items: [NSMenuItem]) { let i = NSMenuItem(), m = NSMenu(title: t); items.forEach(m.addItem); i.submenu = m; bar.addItem(i) }
        func it(_ t: String, _ a: Selector, _ k: String = "", _ m: NSEvent.ModifierFlags = .command) -> NSMenuItem { let i = NSMenuItem(title: t, action: a, keyEquivalent: k); i.keyEquivalentModifierMask = m; i.target = responds(to: a) ? self : nil; return i }; let sep = { NSMenuItem.separator() }
        menu("Thruput", [it("About Thruput", #selector(NSApplication.orderFrontStandardAboutPanel(_:))), it("Check for Updates…", #selector(updates)), sep(), it("Settings…", #selector(settings), ","), sep(), it("Hide Thruput", #selector(NSApplication.hide(_:)), "h"), it("Quit Thruput", #selector(NSApplication.terminate(_:)), "q")])
        menu("File", [it("New Session…", #selector(newSession), "n"), it("Open…", #selector(openSession), "o"), it("Save", #selector(save), "s"), sep(), it("Import Audio…", #selector(importAudio), "i", [.command, .shift]), it("Import to Clip List…", #selector(importToList)), it("Export Main LR…", #selector(export), "e", [.command, .option])])
        menu("Edit", [it("Undo", #selector(undo), "z"), it("Redo", #selector(redo), "z", [.command, .shift]), sep(), it("Cut", #selector(NSText.cut(_:)), "x"), it("Copy", #selector(NSText.copy(_:)), "c"), it("Paste", #selector(NSText.paste(_:)), "v"), it("Select All", #selector(selectAllStrips), "a"), sep(), it("Split at Playhead", #selector(split), "e"), it("Duplicate Clips", #selector(duplicate), "d"), it("Delete Clips or Fade", #selector(delete), "\u{8}", []), sep(), it("Add 1 Second Fade", #selector(fade), "f", []), it("Fades and Clip Gain…", #selector(clipPanel), "f"), sep(), it("Fix Drum Timing…", #selector(drums), "8"), it("Separate into Stems…", #selector(stems)), it("Add Marker", #selector(marker), "m", [])])
        menu("Track", [it("Add Channels…", #selector(addTracks), "t"), it("Add Aux", #selector(addAux), "a", [.command, .shift]), it("Add Group Folder", #selector(addGroup), "g", [.command, .shift]), it("Add DCA Folder", #selector(addDCA), "d", [.command, .shift]), it("Add LR Fader", #selector(addLR), "l", [.command, .shift]), sep(), it("Clear All Solos", #selector(clearSolo), "s", [.command, .option]), it("Delete Selected Strips", #selector(deleteStrips), "\u{8}")])
        let picked = { [unowned self] in s.selectedStrips.isEmpty ? s.project.strips.map(\.id) : Array(s.selectedStrips) }, every = { [unowned self] in s.project.strips.map(\.id) }
        menu("Automation", [.sectionHeader(title: "Selected strips (or all)")] + AutoMenu.modes(picked, current: nil) + [sep(), .sub("Every Strip", AutoMenu.modes(every, current: nil)), sep(), it("Show Volume on Every Track", #selector(showVolumes)), it("Show Waveforms", #selector(showWaves)), sep(), it("Clear All Automation", #selector(clearAutos))])
        menu("Transport", [it("Play or Stop", #selector(play), " ", []), it("Record", #selector(record), "r"), it("Return to Start", #selector(rtz), "\r", []), it("Loop", #selector(loop), "l", []), sep(), it("Previous Marker", #selector(prevMarker), ",", []), it("Next Marker", #selector(nextMarker), ".", []), sep(), it("Recording Mode", #selector(modeRec), "1", [.command, .option]), it("Virtual Playback Mode", #selector(modeVP), "2", [.command, .option])])
        menu("View", [it("Mix", #selector(mixPage), "1"), it("Edit", #selector(editPage), "2"), it("Switch Mix and Edit", #selector(swapPage), "="), it("Faders Only", #selector(fadersOnly), "f", [.command, .shift]), it("Clip List", #selector(clipList), "3"), sep(), it("Zoom In", #selector(zoomIn), "]"), it("Zoom Out", #selector(zoomOut), "["), it("Zoom to Fit", #selector(zoomFit), "0"), it("Taller Tracks", #selector(taller), "]", [.command, .option]), it("Shorter Tracks", #selector(shorter), "[", [.command, .option])])
        menu("Window", [it("Minimize", #selector(NSWindow.performMiniaturize(_:)), "w", [.command, .option]), it("Close Plugin Window", #selector(NSWindow.performClose(_:)), "w")]); menu("Help", [it("Thruput on GitHub", #selector(site))]); NSApp.mainMenu = bar
    }
}
enum AVDefault { static func outputUID() -> String? { var b = [CChar](repeating: 0, count: 256); return tp_default_output(&b, 256) ? String(cString: b) : nil } }

/// Typing in a text field must win over single-key shortcuts such as Space and M.
final class App: NSApplication { override func sendEvent(_ e: NSEvent) { if e.type == .keyDown, e.modifierFlags.intersection([.command, .control]).isEmpty, let w = e.window ?? keyWindow, w.firstResponder is NSText { w.sendEvent(e) } else { super.sendEvent(e) } } }
if CommandLine.arguments.count > 1, CommandLine.arguments[1] == "ctl" { Control.client(Array(CommandLine.arguments.dropFirst(2))) }
let app = App.shared; app.delegate = AppDelegate.shared; app.setActivationPolicy(.regular); app.run()
