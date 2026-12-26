import AppKit
import TPEngine

extension Clip { func sameAudio(_ o: Clip) -> Bool { files == o.files && offset == o.offset && length == o.length } }

extension Project {
    /// Holds on to clips taken off the tracks, unless the same piece is still in the session.
    mutating func shelve(_ v: [Clip]) {
        guard !v.isEmpty else { return }; var list = bin ?? []; let on = strips.flatMap(\.clips)
        for c in v where !list.contains(where: c.sameAudio) && !on.contains(where: c.sameAudio) { list.append(c) }; bin = list.isEmpty ? nil : list
    }
    /// A new track holding these clips, on the next free outputs.
    @discardableResult mutating func addTrack(_ name: String, _ clips: [Clip], stereo: Bool, parent: UUID? = nil) -> UUID {
        let ch = (strips.filter { $0.kind == .track }.flatMap(\.playback).max() ?? -1) + 1; var s = Strip(kind: .track, name: name); s.stereo = stereo; s.parent = parent; s.playback = [ch, stereo ? ch + 1 : -1]; s.input = s.playback; s.clips = clips
        strips.insert(s, at: strips.firstIndex { $0.kind != .track && $0.parent == nil && !$0.kind.isFolder } ?? strips.count); return s.id
    }
}

extension Session {
    /// Any clip in the session, on a track or only in the list.
    func anyClip(_ id: UUID) -> Clip? { clip(id) ?? project.bin?.first { $0.id == id } }
    /// Puts a clip from the list on a track, or on a new one. One that is already on a track is copied.
    @discardableResult func place(_ c: Clip, on track: UUID?, at: Int64) -> UUID? {
        guard !recording, !busy else { NSSound.beep(); return nil }; let used = clip(c.id) != nil; var n = c; n.start = max(0, at); if used { n.id = UUID() }; let id = track.flatMap { project[$0]?.kind == .track ? $0 : nil }
        guard id != nil || project.trackCount < Int(TP_MAX_TRACKS) else { warn("Thruput has room for \(TP_MAX_TRACKS) tracks", "Drop the clip on one that is already there."); return nil }
        edit(used ? "Copy Clip" : "Place Clip") { p in
            p.bin?.removeAll { $0.id == c.id }; if p.bin?.isEmpty == true { p.bin = nil }
            if let id { if n.files.count > 1 { p[id]?.stereo = true }; p[id]?.clips.append(n) } else { p.addTrack(n.name, [n], stereo: n.files.count > 1); p.normaliseOrder() }
        }
        selectedClips = [n.id]; return n.id
    }
    func renameClip(_ id: UUID, _ name: String) {
        guard !name.isEmpty else { return }; edit("Rename Clip") { p in for i in p.strips.indices { for k in p.strips[i].clips.indices where p.strips[i].clips[k].id == id { p.strips[i].clips[k].name = name } }; if let k = p.bin?.firstIndex(where: { $0.id == id }) { p.bin![k].name = name } }
    }
    func unlist(_ ids: Set<UUID>) { guard project.bin?.contains(where: { ids.contains($0.id) }) == true else { return }; edit("Remove From Clip List") { p in p.bin?.removeAll { ids.contains($0.id) }; if p.bin?.isEmpty == true { p.bin = nil } } }
}

/// Every clip in the session down the right side of the page, including ones that aren't on a track.
final class ClipList: NSView {
    static let W: CGFloat = 288, HH: CGFloat = 40
    override var isFlipped: Bool { true }; weak var root: RootView? { didSet { rows.root = root } }
    let rows = ClipRows(); private let scroll = NSScrollView(); private var add: CGRect { CGRect(x: bounds.width - 84, y: 9, width: 74, height: 22) }
    override init(frame: CGRect) {
        super.init(frame: frame); wantsLayer = true; scroll.documentView = rows; scroll.hasVerticalScroller = true; scroll.scrollerStyle = .overlay; scroll.drawsBackground = false; scroll.automaticallyAdjustsContentInsets = false; addSubview(scroll)
        for n in [Notification.Name.session, .selection] { NotificationCenter.default.addObserver(self, selector: #selector(refresh), name: n, object: nil) }
    }
    required init?(coder: NSCoder) { fatalError() }
    override func layout() { super.layout(); scroll.frame = CGRect(x: 1, y: Self.HH, width: bounds.width - 1, height: max(0, bounds.height - Self.HH)); refresh() }
    @objc func refresh() { guard superview != nil, !isHidden else { return }; if rows.rebuild(width: scroll.contentSize.width, minHeight: scroll.contentSize.height) { needsDisplay = true } }
    override func draw(_ d: CGRect) {
        Draw.fill(bounds, Theme.back); Draw.fill(CGRect(x: 0, y: 0, width: bounds.width, height: Self.HH), Theme.charcoal); Draw.fill(CGRect(x: 0, y: 0, width: 1, height: bounds.height), Theme.line)
        Draw.text("Clips", CGRect(x: 12, y: 0, width: 60, height: Self.HH), Theme.font(12, .semibold), Theme.text); Draw.text("\(rows.count)", CGRect(x: 52, y: 0, width: 60, height: Self.HH), Theme.font(11), Theme.dim); Draw.button("+ Audio", add, on: false, Theme.accent, font: 11)
    }
    override func mouseDown(with e: NSEvent) { if add.contains(convert(e.locationInWindow, from: nil)) { AppDelegate.shared.importToList() } }
    override func rightMouseDown(with e: NSEvent) {}
}

final class ClipRows: NSView {
    enum Item: Equatable { case title(String), note(String), clip(Clip, String?) }   // the name is the clip's track
    override var isFlipped: Bool { true }; override var acceptsFirstResponder: Bool { true }; override func acceptsFirstMouse(for e: NSEvent?) -> Bool { SelfCheck.active }; weak var root: RootView?
    private(set) var items: [Item] = [], count = 0; private var tops: [CGFloat] = [], lit: Set<UUID> = [], picked: UUID?, drag: (id: UUID, from: CGPoint, on: Bool)?; private var s: Session { .shared }
    private func height(_ i: Item) -> CGFloat { switch i { case .title: return 26; case .note: return 54; case .clip: return 42 } }
    /// True when the list itself changed. Faders moving also post session changes, and those cost nothing here.
    func rebuild(width: CGFloat, minHeight: CGFloat) -> Bool {
        let p = s.project, off = p.bin ?? []; var v: [Item] = [.title("Not on a track")]; v += off.isEmpty ? [.note("Drop audio files here to keep them out of the tracks. Clips you delete come here too.")] : off.map { .clip($0, nil) }
        let on = p.strips.flatMap { t in t.clips.sorted { $0.start < $1.start }.map { Item.clip($0, t.name) } }; if !on.isEmpty { v.append(.title("On tracks")); v += on }
        let sel = s.selectedClips, changed = v != items; if let q = picked, !off.contains(where: { $0.id == q }) { picked = nil }
        if changed { items = v; count = off.count + on.count; tops = []; var y: CGFloat = 0; for i in v { tops.append(y); y += height(i) }; tops.append(y) }; let f = CGSize(width: width, height: max(minHeight, (tops.last ?? 0) + 8)); if frame.size != f { setFrameSize(f) }
        if changed || sel != lit { lit = sel; needsDisplay = true }; return changed
    }
    private func box(_ i: Int) -> CGRect { CGRect(x: 0, y: tops[i], width: bounds.width, height: tops[i + 1] - tops[i]) }
    func box(of id: UUID) -> CGRect? { items.indices.first { if case .clip(let c, _) = items[$0] { return c.id == id }; return false }.map(box) }
    private func hit(_ p: CGPoint) -> (Clip, String?)? { for i in items.indices { if case .clip(let c, let t) = items[i], box(i).contains(p) { return (c, t) } }; return nil }
    private func clock(_ f: Int64) -> String { let t = Double(f) / s.project.rate; return String(format: "%d:%04.1f", Int(t) / 60, t.truncatingRemainder(dividingBy: 60)) }
    override func draw(_ d: CGRect) {
        for i in items.indices { let r = box(i); guard r.intersects(d) else { continue }
            switch items[i] {
            case .title(let t): Draw.text(t, CGRect(x: 12, y: r.minY + 4, width: r.width - 24, height: 20), Theme.font(10, .semibold), Theme.dim)
            case .note(let t): (t as NSString).draw(in: CGRect(x: 12, y: r.minY + 4, width: r.width - 24, height: r.height - 6), withAttributes: [.font: Theme.font(11), .foregroundColor: Theme.faint])
            case .clip(let c, let track):
                let on = track == nil ? picked == c.id : lit.contains(c.id), b = r.insetBy(dx: 6, dy: 1.5); Draw.fill(b, on ? Theme.slate : Theme.panel, 4)
                let w = CGRect(x: b.minX + 5, y: b.minY + 5, width: 64, height: b.height - 10); Draw.fill(w, Theme.well, 3); wave(c, w, track == nil ? Theme.dim : Theme.accent)
                Draw.text(c.name, CGRect(x: w.maxX + 8, y: b.minY + 4, width: b.maxX - w.maxX - 16, height: 15), Theme.font(11, .medium), Theme.text)
                Draw.text(track.map { "\($0)  \(clock(c.start)) to \(clock(c.end))" } ?? (c.files.count > 1 ? "Stereo" : "Mono"), CGRect(x: w.maxX + 8, y: b.minY + 20, width: b.maxX - w.maxX - 60, height: 14), Theme.font(10), Theme.dim); Draw.text(clock(c.length), CGRect(x: b.maxX - 56, y: b.minY + 20, width: 50, height: 14), Theme.mono(10), Theme.dim, .right)
            }
        }
    }
    private func wave(_ c: Clip, _ r: CGRect, _ col: NSColor) {
        guard let f = c.files.first.map(s.open(file:)), f >= 0 else { return }; let n = Int(r.width); var lo = [Float](repeating: 0, count: n), hi = lo; tp_file_peaks(f, Double(c.offset), Double(c.length) / Double(n), &lo, &hi, Int32(n)); let g = pow(10, c.gain / 20); col.setFill()
        for i in 0..<n { let a = CGFloat(min(1, max(hi[i], -lo[i]) * g)) * (r.height / 2 - 1); CGRect(x: r.minX + CGFloat(i), y: r.midY - a, width: 1, height: max(0.6, a * 2)).fill() }
    }

    override func mouseDown(with e: NSEvent) {
        window?.makeFirstResponder(self); let p = convert(e.locationInWindow, from: nil); drag = nil; guard let (c, track) = hit(p) else { picked = nil; s.selectedClips = []; needsDisplay = true; return }
        if track == nil { picked = c.id; s.selectedClips = [] } else { picked = nil; s.selectedClips = s.linked(c) }; needsDisplay = true; if e.clickCount == 2 { if track != nil { root?.show(.edit); root?.edit.reveal(c.id) } else { rename(c) }; return }; drag = (c.id, e.locationInWindow, false)
    }
    override func mouseDragged(with e: NSEvent) {
        guard var g = drag, let root, let c = s.anyClip(g.id) else { return }; let q = e.locationInWindow; if hypot(q.x - g.from.x, q.y - g.from.y) > 5 { g.on = true }; drag = g; guard g.on else { return }
        NSCursor.dragCopy.set(); root.edit.carry = root.page == .edit ? (c, root.edit.convert(q, from: nil)) : nil
    }
    override func mouseUp(with e: NSEvent) {
        guard let g = drag, let root, let c = s.anyClip(g.id) else { return }; drag = nil; root.edit.carry = nil; NSCursor.arrow.set(); guard g.on else { if s.clip(c.id) != nil, root.page == .edit { root.edit.reveal(c.id) }; return }
        if root.page == .edit { let p = root.edit.convert(e.locationInWindow, from: nil); if let d = root.edit.dropSpot(p) { s.place(c, on: d.track, at: d.at) } } else if root.mix.bounds.contains(root.mix.convert(e.locationInWindow, from: nil)) { s.place(c, on: nil, at: c.start) }
    }
    private func rename(_ c: Clip) { guard let r = box(of: c.id) else { return }; InlineEditor.open(in: self, CGRect(x: 82, y: r.minY + 5, width: r.width - 100, height: 18), c.name) { self.s.renameClip(c.id, $0) } }
    func menu(_ c: Clip, _ track: String?) -> NSMenu {
        var v: [NSMenuItem] = track != nil ? [ActionItem("Show on the Edit Page") { self.root?.show(.edit); self.root?.edit.reveal(c.id) }] : []; v += [ActionItem(track == nil ? "Put on a New Track" : "Copy to a New Track") { self.s.place(c, on: nil, at: c.start) }, ActionItem("Separate into Stems…") { StemsWindow.open([c]) }, .separator(), ActionItem("Rename…") { self.rename(c) }]
        v.append(ActionItem("Show the Recording in Finder", enabled: s.audioFolder != nil) { if let d = self.s.audioFolder { NSWorkspace.shared.activateFileViewerSelecting(c.files.map(d.appendingPathComponent)) } }); v.append(.separator())
        if track == nil { v += [ActionItem("Remove From List") { self.s.unlist([c.id]) }, ActionItem("Remove All That Aren't on a Track") { self.s.unlist(Set((self.s.project.bin ?? []).map(\.id))) }] } else { v.append(ActionItem("Take off the Track") { self.s.selectedClips = [c.id]; self.s.deleteClips() }) }
        return NSMenu(items: v)
    }
    override func rightMouseDown(with e: NSEvent) { let p = convert(e.locationInWindow, from: nil); guard !s.recording, let (c, t) = hit(p) else { return }; if t == nil { picked = c.id } else { s.selectedClips = [c.id] }; needsDisplay = true; menu(c, t).pop(self, CGRect(origin: p, size: .zero)) }
    /// Delete, while a clip that isn't on a track is picked: takes it out of the list.
    func removePicked() -> Bool { guard let q = picked, window?.firstResponder === self else { return false }; s.unlist([q]); return true }
}
