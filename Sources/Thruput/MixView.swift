import AppKit
import SwiftUI
import TPEngine

/// Peak levels with decay and hold, polled once per frame for whichever strips are on screen.
final class Meters {
    static let shared = Meters()
    private(set) var level: [UUID: (Float, Float)] = [:], hold: [UUID: (Float, Float)] = [:], clipped: Set<UUID> = []; private var held: [UUID: Int] = [:]
    func poll() {
        let s = Session.shared
        for x in s.project.strips where x.kind.hasAudio {
            var l: Float = 0, r: Float = 0; tp_strip_meter(s.engine(x.id), &l, &r); let a = 20 * log10(max(l, 1e-6)), b = 20 * log10(max(r, 1e-6)), o = level[x.id] ?? (-99, -99), h = hold[x.id] ?? (-99, -99)
            level[x.id] = (max(a, o.0 - 1.1), max(b, o.1 - 1.1)); if max(a, b) >= -0.01 { clipped.insert(x.id) }
            if a >= h.0 || b >= h.1 { hold[x.id] = (max(a, h.0), max(b, h.1)); held[x.id] = 0 } else { held[x.id, default: 0] += 1; if held[x.id]! > 45 { hold[x.id] = (h.0 - 1, h.1 - 1) } }
        }
    }
    func clear(_ all: Bool, _ id: UUID) { if all { clipped = [] } else { clipped.remove(id) } }
}

/// Shared menus for inputs, outputs, inserts and sends.
enum StripMenus {
    static func inputs(_ s: Strip, playback: Bool) -> NSMenu {
        var st = TPStatus(); tp_status(&st); let n = max(Int(playback ? st.outputs : st.inputs), 32), k = playback ? \Strip.playback : \Strip.input, cur = s[keyPath: k]
        let label = { (i: Int) in s.stereo ? "\(i + 1)-\(i + 2)" : "\(i + 1)" }, step = s.stereo ? 2 : 1
        let set = { (v: [Int]) in Session.shared.edit(playback ? "Playback Output" : "Input") { $0[s.id]?[keyPath: k] = v } }
        var items: [NSMenuItem] = [ActionItem("None", on: cur[0] < 0) { set([-1, -1]) }]
        for b in stride(from: 0, to: min(n, Int(TP_MAX_IO)), by: 16) { items.append(.sub("\(b + 1)-\(min(b + 16, n))", stride(from: b, to: min(b + 16, n), by: step).map { i in ActionItem(label(i), on: cur[0] == i) { set([i, s.stereo ? i + 1 : -1]) } })) }
        let ids = Session.shared.selectedStrips; if ids.count > 1, ids.contains(s.id) { items += [.separator(), ActionItem("Number Selected Tracks From Here") { Session.shared.edit("Number Channels") { p in var c = max(0, cur[0]); for i in p.strips.indices where ids.contains(p.strips[i].id) && p.strips[i].kind == .track { p.strips[i][keyPath: k] = [c, p.strips[i].stereo ? c + 1 : -1]; c += p.strips[i].stereo ? 2 : 1 } } }] }
        return NSMenu(items: items)
    }
    static func outputs(_ s: Strip) -> NSMenu {
        let ss = Session.shared, p = ss.project, set = { (o: Output) in ss.edit("Output") { q in for i in ss.scope(s.id, []) where q[i]?.kind.hasAudio == true && (q[i]!.kind == .master) == (s.kind == .master) { q[i]?.output = o } } }
        var items: [NSMenuItem] = []; if s.kind != .master { items.append(ActionItem("Follow Folder (default)", on: s.output == .follow) { set(.follow) }); for t in p.strips where (t.kind == .master || t.kind == .group || t.kind == .aux) && t.id != s.id { items.append(ActionItem(t.name, on: s.output == .strip(t.id), enabled: ss.canRoute(s.id, t.id)) { set(.strip(t.id)) }) } }
        var st = TPStatus(); tp_status(&st); items.append(.sub("Hardware Outputs", stride(from: 0, to: max(2, Int(st.outputs)), by: 2).map { i in ActionItem("\(i + 1)-\(i + 2)", on: s.output == .hardware(i)) { set(.hardware(i)) } })); items.append(ActionItem("No Output", on: s.output == .none) { set(.none) }); return NSMenu(items: items)
    }
    static func outputName(_ s: Strip) -> String {
        let p = Session.shared.project; switch s.output { case .none: return "No output"; case .hardware(let i): return "Out \(i + 1)-\(i + 2)"; case .strip(let u): return p[u]?.name ?? "-"
        case .follow: var q = s.parent; while let u = q, let f = p[u] { if f.kind == .group { return f.name }; q = f.parent }; return p.masters.first?.name ?? "-" }
    }
    static func send(_ s: Strip, _ k: Int) -> NSMenu {
        let ss = Session.shared, x = s.sends[k]; var items: [NSMenuItem] = []
        if let x { items += [ActionItem("Pre-Fader", on: x.pre) { ss.edit("Send Pre/Post") { p in for i in ss.scope(s.id, []) where p[i]?.sends[k]?.dest == x.dest { p[i]?.sends[k]?.pre = !x.pre } } }, ActionItem("On", on: x.on) { ss.edit("Send On/Off") { $0[s.id]?.sends[k]?.on.toggle() } }, ActionItem("Set to 0 dB") { ss.edit("Send Level") { $0[s.id]?.sends[k]?.level = 0 } }, ActionItem("Remove Send") { ss.edit("Remove Send") { p in for i in ss.scope(s.id, []) where p[i]?.sends[k]?.dest == x.dest { p[i]?.clearSend(k) } } }, .separator()] }
        let set = { (d: UUID) in ss.edit("Send") { p in for i in ss.scope(s.id, []) where p[i]?.kind.hasAudio == true && p[i]?.kind != .master && i != d && ss.canRoute(i, d) { if p[i]?.sends[k] == nil { p[i]?.sends[k] = SendSlot(dest: d) } else if p[i]?.sends[k]?.dest != d { p[i]?.setLane(.send(k), []); p[i]?.sends[k]?.dest = d } } } }
        for (t, kind) in [("Auxes", Kind.aux), ("Groups", .group), ("LR", .master)] { let v = ss.project.strips.filter { $0.kind == kind && $0.id != s.id }; if !v.isEmpty { items.append(.sectionHeader(title: t)); items += v.map { d in ActionItem(d.name, on: x?.dest == d.id, enabled: ss.canRoute(s.id, d.id)) { set(d.id) } } } }
        items += [.separator(), ActionItem("New Aux") { let id = ss.add(.aux); set(id) }]; return NSMenu(items: items)
    }
    static func insert(_ s: Strip, _ k: Int, _ v: NSView, _ r: CGRect) {
        guard let x = s.inserts[k], let spec = PluginSpec.byID[x.uid] else { return PluginPicker.show(from: v, r) { choose(s.id, k, $0) } }; let ss = Session.shared
        NSMenu(items: [ActionItem("Open \(spec.name)") { PluginWindow.open(s.id, k) }, ActionItem("Bypass", on: x.bypass) { ss.edit("Bypass") { $0[s.id]?.inserts[k]?.bypass.toggle() } }, ActionItem("Replace…") { PluginPicker.show(from: v, r) { choose(s.id, k, $0) } }, .separator(), ActionItem("Copy") { clipboard = x }, ActionItem("Paste Over", enabled: clipboard != nil) { if let c = clipboard { ss.edit("Paste Plugin") { $0[s.id]?.setInsert(k, fit(c, s.id)) } } }, ActionItem("Copy to Selected Strips", enabled: ss.selectedStrips.count > 1) { ss.edit("Copy Plugin") { p in for i in ss.selectedStrips where i != s.id && p[i]?.kind.hasAudio == true { var c = x; c.key = nil; p[i]?.setInsert(k, c) } } }, .separator(),
            ActionItem("Move Up", enabled: k > 0) { Banks.reveal(k - 1); ss.edit("Move Plugin") { $0[s.id]?.swapInserts(k, k - 1) } }, ActionItem("Move Down", enabled: k < s.inserts.count - 1) { Banks.reveal(k + 1); ss.edit("Move Plugin") { $0[s.id]?.swapInserts(k, k + 1) } }, .separator(), ActionItem("Remove") { ss.edit("Remove Plugin") { $0[s.id]?.setInsert(k, nil) } }]).pop(v, r)
    }
    static var clipboard: Insert?
    /// A plugin as it will be on another strip: every setting, and its key when that wouldn't feed back.
    static func fit(_ x: Insert, _ id: UUID) -> Insert { var c = x; if let q = x.key, q == id || !Session.shared.canRoute(q, id) { c.key = nil }; return c }
    static func choose(_ id: UUID, _ k: Int, _ spec: PluginSpec) { let ss = Session.shared; ss.edit("Add \(spec.name)") { p in for i in ss.scope(id, []) where p[i]?.kind.hasAudio == true { p[i]?.setInsert(k, spec.fresh) } }; PluginWindow.open(id, k) }
    static func strip(_ s: Strip) -> NSMenu {
        let ss = Session.shared, ids = ss.selectedStrips.contains(s.id) ? ss.selectedStrips : [s.id]; let folders = ss.project.strips.filter { $0.kind.isFolder && !ids.contains($0.id) }
        var items: [NSMenuItem] = [ActionItem("Rename…") { NotificationCenter.default.post(name: .rename, object: s.id) }]
        if s.kind == .track { items.append(ActionItem(s.stereo ? "Make Mono" : "Make Stereo") { ss.edit("Channel Width") { p in for i in ids where p[i]?.kind == .track { let st = !s.stereo; p[i]?.stereo = st; for k in [\Strip.input, \Strip.playback] { let a = p[i]![keyPath: k][0]; p[i]?[keyPath: k] = [a, st && a >= 0 ? a + 1 : -1] } } } }); items.append(ActionItem("Invert Polarity", on: s.phase) { ss.edit("Polarity") { p in for i in ids { p[i]?.phase = !s.phase } } }); items.append(.sub("Digital Trim", [12, 6, 3, 0, -3, -6, -12, -18].map { d in ActionItem(d == 0 ? "0 dB" : String(format: "%+d dB", d), on: s.trim == Float(d)) { ss.edit("Trim") { p in for i in ids { p[i]?.trim = Float(d) } } } })) }
        let colors = ["Steel", "Indigo", "Teal", "Sage", "Sand", "Clay", "Plum", "Stone"].enumerated().map { i, n in let a = ActionItem(n, on: s.color == i) { ss.edit("Color") { p in for x in ids { p[x]?.color = i; p[x]?.ownColor = true } } }; a.image = NSImage(size: .init(width: 12, height: 12), flipped: false) { r in Theme.strips[i].setFill(); NSBezierPath(ovalIn: r).fill(); return true }; return a }; items.append(.sub("Color", [ActionItem("Automatic, by Group", on: s.ownColor != true) { ss.edit("Color") { p in for x in ids { p[x]?.ownColor = nil } } }, .separator()] + colors))
        items += [.separator(), AutoMenu.clear(ids)]
        if s.kind != .master { items += [.separator(), ActionItem("New Group Folder From Selection") { ss.add(.group, around: ids) }, ActionItem("New DCA Folder From Selection") { ss.add(.dca, around: ids) }, .sub("Move to Folder", [ActionItem("No Folder", on: s.parent == nil) { ss.edit("Move to Folder") { p in for i in ids { p[i]?.parent = nil }; p.normaliseOrder() } }] + folders.map { f in ActionItem("\(f.name) (\(f.kind.label))", on: s.parent == f.id, enabled: !ids.contains { ss.project.descendants(of: $0).contains(f.id) }) { ss.edit("Move to Folder") { p in for i in ids { p[i]?.parent = f.id }; p.normaliseOrder() } } })] }
        if s.kind == .track { items += [.separator(), ActionItem("Separate into Stems…", enabled: !s.clips.isEmpty) { StemsWindow.open(ss.project[s.id]?.clips ?? []) }] }
        items += [.separator(), ActionItem("Export \(s.name)…", enabled: s.kind.hasAudio) { AppDelegate.shared.exportMix(s) }, ActionItem(ids.count > 1 ? "Delete \(ids.count) Strips" : "Delete \(s.name)") { ss.remove(ids) }]; return NSMenu(items: items)
    }
}
extension Notification.Name { static let rename = Notification.Name("rename") }

// MARK: - Plugin banks

/// Inserts come in banks of four: A is slots 1 to 4 and B is 5 to 8. The last two slots only show, as C, when something is in them.
enum Banks {
    static let size = 4; static var shown = 0
    static var count: Int { Session.shared.project.strips.contains { $0.inserts[8] != nil || $0.inserts[9] != nil } ? 3 : 2 }
    static func slots(_ b: Int) -> Range<Int> { b * size..<min((b + 1) * size, Int(TP_MAX_INSERTS)) }
    static var visible: Range<Int> { let n = count; return Prefs.allBanks ? 0..<slots(n - 1).upperBound : slots(min(shown, n - 1)) }
    static func name(_ b: Int) -> String { ["A", "B", "C"][b] }
    /// Turns to the bank a slot is in.
    static func reveal(_ slot: Int) { shown = slot / size }
}

// MARK: - Mix page

final class MixView: NSView {
    override var isFlipped: Bool { true }; override var acceptsFirstResponder: Bool { true }
    static let W: CGFloat = 96, ROW: CGFloat = 18
    private var x0: CGFloat = 0; private let bar = NSScroller(); private let overlay = MeterOverlay(); private var drag: ((NSEvent) -> Void)?, dropMark: CGFloat?, carry: (from: UUID, slot: Int, at: CGPoint, to: (UUID, Int)?, copy: Bool, send: Bool)?, tap: (() -> Void)?
    private var s: Session { .shared }

    struct L { var r, color, input, output, auto, pan, fader, meter, value, name: CGRect; var ins, sends, keys, banks: [CGRect]; var first: Int; var fold: CGRect }
    override init(frame: CGRect) {
        super.init(frame: frame); wantsLayer = true; addSubview(overlay); overlay.mix = self; bar.scrollerStyle = .overlay; bar.target = self; bar.action = #selector(scrolled); bar.controlSize = .small; addSubview(bar)
        for n in [Notification.Name.session, .selection, .transport] { NotificationCenter.default.addObserver(self, selector: #selector(refresh), name: n, object: nil) }; NotificationCenter.default.addObserver(self, selector: #selector(chase), name: .chase, object: nil); NotificationCenter.default.addObserver(self, selector: #selector(rename(_:)), name: .rename, object: nil)
    }
    required init?(coder: NSCoder) { fatalError() }
    @objc private func chase() { if !isHidden { needsDisplay = true } }
    @objc func refresh() { clamp(); needsDisplay = true }
    override func layout() { super.layout(); overlay.frame = bounds; bar.frame = CGRect(x: 0, y: bounds.height - 12, width: mainWidth, height: 12); refresh() }

    private var free: [Strip] { s.project.visible.filter { $0.kind != .master } }
    private var pinned: [Strip] { s.project.masters }
    private var mainWidth: CGFloat { max(Self.W, bounds.width - CGFloat(pinned.count) * Self.W - 6) }
    private func clamp() { let total = CGFloat(free.count) * Self.W, m = max(0, total - mainWidth); x0 = min(max(0, x0), m); bar.isHidden = m <= 0; bar.isEnabled = true; bar.knobProportion = min(1, mainWidth / max(1, total)); bar.doubleValue = m > 0 ? x0 / m : 0 }
    @objc private func scrolled() { let m = max(0, CGFloat(free.count) * Self.W - mainWidth); switch bar.hitPart { case .decrementPage: x0 -= mainWidth; case .incrementPage: x0 += mainWidth; default: x0 = bar.doubleValue * m }; refresh() }
    override func scrollWheel(with e: NSEvent) { let k: CGFloat = e.hasPreciseScrollingDeltas ? 1 : 20; x0 -= (abs(e.scrollingDeltaX) > abs(e.scrollingDeltaY) ? e.scrollingDeltaX : e.scrollingDeltaY) * k; refresh() }
    func reveal(_ id: UUID) { if let i = free.firstIndex(where: { $0.id == id }) { let x = CGFloat(i) * Self.W; if x < x0 || x + Self.W > x0 + mainWidth { x0 = x - mainWidth / 2 }; refresh() } }

    /// Strips on screen with their left edges.
    func onScreen() -> [(Strip, CGFloat)] {
        let f = free, a = max(0, Int(x0 / Self.W)), b = min(f.count, Int((x0 + mainWidth) / Self.W) + 1); var o: [(Strip, CGFloat)] = a < b ? (a..<b).map { (f[$0], CGFloat($0) * Self.W - x0) } : []
        for (i, m) in pinned.enumerated() { o.append((m, bounds.width - CGFloat(pinned.count - i) * Self.W)) }; return o
    }
    func layout(_ s: Strip, _ x: CGFloat) -> L {
        let w = Self.W - 2, i = x + 5, iw = w - 10; var y: CGFloat = 6; let r = CGRect(x: x, y: 0, width: w, height: bounds.height - 12); let row = { (h: CGFloat, gap: CGFloat) -> CGRect in defer { y += h + gap }; return CGRect(x: i, y: y, width: iw, height: h) }
        let input = row(17, 2), output = row(17, 2), auto = row(15, 5); var ins: [CGRect] = [], snd: [CGRect] = [], banks: [CGRect] = []; let show = Banks.visible
        if !Prefs.fadersOnly {
            if !Prefs.allBanks { let q = row(Self.ROW - 1, 1), n = Banks.count, bw = (iw - CGFloat(n - 1) * 3) / CGFloat(n); banks = (0..<n).map { CGRect(x: i + CGFloat($0) * (bw + 3), y: q.minY, width: bw, height: q.height) } }
            for k in show { if k > show.lowerBound, k % Banks.size == 0 { y += 5 }; ins.append(row(Self.ROW - 1, 1)) }; y += 4; for _ in 0..<Prefs.sendRows { snd.append(row(Self.ROW - 1, 1)) }; y += 4
        }
        let pan = row(20, 4); let kw = (iw - 3) / 2; var keys: [CGRect] = []; for a in 0..<2 { for b in 0..<2 { keys.append(CGRect(x: i + CGFloat(b) * (kw + 3), y: y + CGFloat(a) * 20, width: kw, height: 17)) } }; y += 44
        let nameR = CGRect(x: x, y: r.maxY - 26, width: w, height: 26), val = CGRect(x: i, y: nameR.minY - 20, width: iw, height: 16), h = max(40, val.minY - y - 6)
        return L(r: r, color: CGRect(x: x, y: 0, width: w, height: 3), input: input, output: output, auto: auto, pan: pan, fader: CGRect(x: i + 20, y: y, width: 34, height: h), meter: CGRect(x: i + iw - 18, y: y, width: 18, height: h), value: val, name: nameR, ins: ins, sends: snd, keys: keys, banks: banks, first: show.lowerBound, fold: CGRect(x: x + 2, y: nameR.minY + 4, width: 18, height: 18))
    }

    override func draw(_ d: CGRect) {
        Draw.fill(bounds, Theme.back); let all = onScreen(), split = pinned.isEmpty ? bounds.width : bounds.width - CGFloat(pinned.count) * Self.W - 4
        NSGraphicsContext.saveGraphicsState(); CGRect(x: 0, y: 0, width: split - 2, height: bounds.height).clip(); for (t, x) in all where t.kind != .master { paint(t, x) }
        if let m = dropMark { Draw.fill(CGRect(x: m - 1.5, y: 0, width: 3, height: bounds.height), Theme.accent) }; NSGraphicsContext.restoreGraphicsState()
        for (t, x) in all where t.kind == .master { paint(t, x) }
        paintCarry()
        if free.isEmpty { Draw.text("Click + Add to choose your channels, or drop audio files here.", CGRect(x: 0, y: bounds.midY - 10, width: split, height: 20), Theme.font(13), Theme.dim, .center) }
    }
    private func paint(_ t: Strip, _ x: CGFloat) {
        let l = layout(t, x), sel = s.selectedStrips.contains(t.id), col = Theme.strips[t.color % 8]; let base = [Theme.charcoal, Theme.teal, Theme.indigo, Theme.grey.blended(withFraction: 0.35, of: Theme.back)!, Theme.slate.blended(withFraction: 0.3, of: Theme.back)!][t.kind.rawValue]
        Draw.fill(l.r, sel ? base.blended(withFraction: 0.18, of: .white)! : base); Draw.fill(l.color, col)
        var q = t.parent, depth = 0; while let u = q, let f = s.project[u], depth < 8 { Draw.fill(CGRect(x: x, y: 3 + CGFloat(depth) * 2, width: l.r.width + 2, height: 2), Theme.strips[f.color % 8].withAlphaComponent(0.7)); q = f.parent; depth += 1 }
        let slot = { (r: CGRect, str: String, c: NSColor, bg: NSColor) in Draw.fill(r, bg, 3); Draw.text(str, r.insetBy(dx: 5, dy: 0), Theme.font(10), c) }
        switch t.kind {
        case .track: slot(l.input, t.click == true ? "Click" : s.virtualMode ? "To " + ch(t.playback, t.stereo) : "In " + ch(t.input, t.stereo), Theme.text, s.virtualMode ? Theme.indigo.blended(withFraction: 0.25, of: .white)! : Theme.slate.withAlphaComponent(0.6))
        default: Draw.text([Kind.aux: "AUX", .group: "GROUP", .dca: "DCA", .master: "MASTER"][t.kind]!, l.input, Theme.font(10, .bold), Theme.dim, .center) }
        if t.kind.hasAudio { slot(l.output, StripMenus.outputName(t), Theme.text, Theme.slate.withAlphaComponent(0.6)) } else { Draw.text("\(s.project.descendants(of: t.id).count) members", l.output, Theme.font(10), Theme.dim, .center) }
        if t.kind.hasAudio {
            for (b, r) in l.banks.enumerated() {   // a dot marks a bank this strip has plugins in, so none are out of sight
                let on = l.first / Banks.size == b, x = t.inserts[Banks.slots(b)].compactMap { $0 }; Draw.fill(r, on ? Theme.slate : Theme.well.withAlphaComponent(0.55), 3); Draw.text(Banks.name(b), r, Theme.font(10, .bold), on ? Theme.text : Theme.dim, .center)
                if !x.isEmpty { let d = NSBezierPath(ovalIn: CGRect(x: r.maxX - 11, y: r.midY - 3.5, width: 7, height: 7)); (x.allSatisfy(\.bypass) ? Theme.faint : Theme.accent).setFill(); d.fill() }
            }
            for (j, r) in l.ins.enumerated() { let k = l.first + j; if let p = t.inserts[k] { let n = PluginSpec.byID[p.uid]?.name ?? "Missing"; slot(r, n, p.bypass ? Theme.faint : Theme.back, p.bypass ? Theme.panel : Theme.accent) } else { Draw.fill(r, Theme.well.withAlphaComponent(0.55), 3) } }
            if t.kind != .master { for (k, r) in l.sends.enumerated() { if let p = t.sends[k] { Draw.fill(r, Theme.well, 3); Draw.fill(CGRect(x: r.minX, y: r.minY, width: r.width * Fader.position(p.level), height: r.height), (p.on ? Theme.green : Theme.faint).withAlphaComponent(0.42), 3); Draw.text((s.project[p.dest]?.name ?? "-") + (p.pre ? " P" : ""), r.insetBy(dx: 5, dy: 0), Theme.font(10), p.on ? Theme.text : Theme.faint) } else { Draw.fill(r, Theme.well.withAlphaComponent(0.3), 3) } } }
            Draw.fill(l.pan, Theme.well, 3); let c = l.pan.midX, px = c + CGFloat(t.pan) * (l.pan.width / 2 - 3); Draw.fill(CGRect(x: min(c, px), y: l.pan.minY + 14, width: max(1, abs(px - c)), height: 4), Theme.accent); Draw.fill(CGRect(x: px - 1.5, y: l.pan.minY + 12, width: 3, height: 8), Theme.text); Draw.text(abs(t.pan) < 0.005 ? "C" : String(format: "%@%.0f", t.pan < 0 ? "L" : "R", abs(t.pan) * 100), CGRect(x: l.pan.minX, y: l.pan.minY, width: l.pan.width, height: 12), Theme.mono(9), Theme.dim, .center)
        }
        if t.click == true { Draw.button("CLICK…", l.keys[0].union(l.keys[1]), on: s.project.clicker.on, Theme.accent) } else if t.kind == .track { Draw.button("R", l.keys[0], on: t.arm, Theme.rec); Draw.button("I", l.keys[1], on: t.monitor, Theme.input) }
        if t.kind != .master { Draw.button("S", l.keys[2], on: t.solo, Theme.solo) }; Draw.button("M", l.keys[3], on: t.mute, Theme.mute)
        let md = t.mode, on = t.autos != nil || md.writes; Draw.fill(l.auto, md.writes ? md.color : Theme.well.withAlphaComponent(0.6), 3); Draw.text(on || md == .off ? "Auto: \(md.label)" : "Auto", l.auto, Theme.font(9, md.writes ? .bold : .medium), md.writes ? Theme.back : on ? md.color : Theme.faint, .center)
        // fader
        let f = l.fader, fy = { (db: Float) in f.minY + 14 + (f.height - 28) * (1 - Fader.position(db)) }
        for db in [Float(12), 6, 0, -5, -10, -20, -40, -60] { let y = fy(db); Draw.fill(CGRect(x: f.minX - 3, y: y, width: f.width + 4, height: 1), Theme.back.withAlphaComponent(db == 0 ? 0.9 : 0.45)); Draw.text("\(Int(abs(db)))", CGRect(x: f.minX - 22, y: y - 6, width: 17, height: 12), Theme.mono(8), Theme.dim, .right) }
        Draw.fill(CGRect(x: f.midX - 2, y: f.minY + 6, width: 4, height: f.height - 12), Theme.line, 2); let cap = CGRect(x: f.minX + 2, y: fy(t.fader) - 14, width: f.width - 4, height: 28)
        Draw.fill(cap.offsetBy(dx: 0, dy: 2), Theme.line.withAlphaComponent(0.6), 4); Draw.fill(cap, s.isWriting(t.id, .fader) ? Theme.rec : t.kind == .master ? Theme.text : t.kind == .dca ? col : Theme.dim, 4); Draw.fill(CGRect(x: cap.minX, y: cap.midY - 1, width: cap.width, height: 2), Theme.back)
        Draw.text(Fader.text(t.fader), l.value, Theme.mono(11, .medium), Theme.text, .center)
        Draw.fill(l.name, sel ? col : Theme.panel); Draw.text(t.name, l.name.insetBy(dx: t.kind.isFolder ? 18 : 4, dy: 0), Theme.font(11, .semibold), sel ? Theme.back : Theme.text, .center); if t.kind.isFolder { Draw.symbol(t.collapsed ? "chevron.right" : "chevron.down", l.fold, sel ? Theme.back : Theme.text, 9) }
    }
    private func ch(_ v: [Int], _ st: Bool) -> String { v[0] < 0 ? "-" : st ? "\(v[0] + 1)-\(v[1] + 1)" : "\(v[0] + 1)" }

    // MARK: Mouse

    override func acceptsFirstMouse(for e: NSEvent?) -> Bool { SelfCheck.active }   // the checks run without taking focus

    private func hit(_ p: CGPoint) -> (Strip, L)? { guard bounds.contains(p) else { return nil }; let a = onScreen(); let split = bounds.width - CGFloat(pinned.count) * Self.W; for (t, x) in a where p.x >= x && p.x < x + Self.W && (t.kind == .master) == (p.x >= split) { return (t, layout(t, x)) }; return nil }
    override func mouseDown(with e: NSEvent) {
        window?.makeFirstResponder(self); let p = convert(e.locationInWindow, from: nil), m = e.modifierFlags; drag = nil; tap = nil; carry = nil; guard let (t, l) = hit(p) else { s.selectedStrips = []; return }; let id = t.id
        if l.input.contains(p), t.kind == .track { return StripMenus.inputs(t, playback: s.virtualMode).pop(self, l.input) }
        if l.auto.contains(p) { let ids = s.scope(id, m); return NSMenu(items: AutoMenu.modes({ ids }, current: t.mode) + [.separator(), ActionItem("Show on the Edit Page") { self.s.update { let v = $0[id]?.autoView ?? .fader; $0[id]?.autoView = v }; AppDelegate.shared.editPage() }]).pop(self, l.auto) }
        if l.output.contains(p), t.kind.hasAudio { return StripMenus.outputs(t).pop(self, l.output) }
        if t.kind.hasAudio {
            for (b, r) in l.banks.enumerated() where r.contains(p) { Banks.shown = b; needsDisplay = true; return }
            for (j, r) in l.ins.enumerated() where r.contains(p) { let k = l.first + j; if t.inserts[k] == nil || m.contains(.control) { StripMenus.insert(t, k, self, r) } else if m.contains(.command) { s.edit("Bypass") { $0[id]?.inserts[k]?.bypass.toggle() } } else { carryPlugin(id, k, p) }; return }
            if t.kind != .master { for (k, r) in l.sends.enumerated() where r.contains(p) { guard let x = t.sends[k], !m.contains(.control) else { return StripMenus.send(t, k).pop(self, r) }; if e.clickCount == 2 { return s.edit("Send Level") { $0[id]?.sends[k]?.level = 0 } }; let set = { (q: inout Project, v: CGFloat) in if q[id]?.sends[k] != nil { q[id]!.sends[k]!.level = Fader.db(v) } }; start("Send Level", x: p.x, from: Fader.position(x.level), span: r.width, set); return carrySend(id, k, p, r, x) } }
            if l.pan.contains(p) { if e.clickCount == 2 || m.contains(.option) { return s.edit("Pan") { q in for i in self.s.scope(id, []) { q[i]?.pan = 0 } } }; let base = Dictionary(uniqueKeysWithValues: s.scope(id, []).map { ($0, s.project[$0]?.pan ?? 0) }); return start("Pan", x: p.x, from: 0.5, span: l.pan.width) { q, v in for (i, b) in base { let n = max(-1, min(1, b + Float(v - 0.5) * 2)); q[i]?.pan = abs(n) < 0.03 ? 0 : n } } }
        }
        if t.click == true, l.keys[0].union(l.keys[1]).contains(p) { return ClickWindow.shared.open() }
        for (k, r) in l.keys.enumerated() where r.contains(p) { switch k { case 0 where t.kind == .track: if s.recording { return }; s.toggle(\.arm, id, m, "Record Arm"); case 1 where t.kind == .track: s.toggle(\.monitor, id, m, "Input Monitor"); case 2 where t.kind != .master: if m.contains(.command) { s.edit("Clear Solos") { q in for i in q.strips.indices { q.strips[i].solo = false } } } else { s.toggle(\.solo, id, m, "Solo") }; case 3: s.toggle(\.mute, id, m, "Mute"); default: break }; return }
        if t.kind.isFolder, l.fold.contains(p) { s.edit("Fold") { $0[id]?.collapsed.toggle() }; return }
        if l.meter.insetBy(dx: -3, dy: 0).contains(p) { Meters.shared.clear(m.contains(.option), id); return }
        if l.fader.insetBy(dx: -4, dy: 0).contains(p) {
            if e.clickCount == 2 || m.contains(.option) { return s.edit("Fader") { q in for i in self.s.scope(id, []) { q[i]?.fader = 0 } } }
            let base = Dictionary(uniqueKeysWithValues: s.scope(id, []).map { ($0, Fader.position(s.project[$0]?.fader ?? 0)) }), y0 = p.y, span = l.fader.height - 28; s.begin("Fader"); var last = y0, acc: CGFloat = 0
            drag = { [unowned self] e in let y = convert(e.locationInWindow, from: nil).y; acc += (last - y) / span * (e.modifierFlags.contains(.command) ? 0.15 : 1); last = y; s.update { q in for (i, b) in base { q[i]?.fader = Fader.db(max(0, min(1, b + acc))) } } }; return
        }
        if l.value.contains(p) { return InlineEditor.open(in: self, l.value, Fader.text(t.fader)) { v in if let n = Float(v.replacingOccurrences(of: "+", with: "")) { self.s.edit("Fader") { $0[id]?.fader = max(-100, min(12, n)) } } } }
        select(id, m); if l.name.contains(p) { if e.clickCount == 2 { return editName(t, l) }; if t.kind != .master { reorder(id) } }
    }
    private func start(_ n: String, x: CGFloat, from: CGFloat, span: CGFloat, _ f: @escaping (inout Project, CGFloat) -> Void) { s.begin(n); var last = x, acc: CGFloat = 0; drag = { [unowned self] e in let q = convert(e.locationInWindow, from: nil).x; acc += (q - last) / span * (e.modifierFlags.contains(.command) ? 0.15 : 1); last = q; s.update { f(&$0, max(0, min(1, from + acc))) } } }
    private func select(_ id: UUID, _ m: NSEvent.ModifierFlags) {
        if m.contains(.command) { s.selectedStrips.formSymmetricDifference([id]) } else if m.contains(.shift), let a = s.project.visible.firstIndex(where: { s.selectedStrips.contains($0.id) }), let b = s.project.visible.firstIndex(where: { $0.id == id }) { s.selectedStrips = Set(s.project.visible[min(a, b)...max(a, b)].map(\.id)) } else if !s.selectedStrips.contains(id) || s.selectedStrips.count == 1 { s.selectedStrips = [id] } else { pendingSelect = id }
    }
    /// Click opens a plugin. Dragging moves it to another slot or strip, and holding Option copies it there with its settings.
    private func carryPlugin(_ id: UUID, _ k: Int, _ p0: CGPoint) {
        tap = { PluginWindow.open(id, k) }
        drag = { [unowned self] e in
            let p = convert(e.locationInWindow, from: nil); guard carry != nil || hypot(p.x - p0.x, p.y - p0.y) > 5 else { return }; tap = nil; if p.x < 20 { x0 -= 14; clamp() } else if p.x > mainWidth - 20, p.x < mainWidth + 6 { x0 += 14; clamp() }
            var to: (UUID, Int)?; if let (t, l) = hit(p), t.kind.hasAudio { if let b = l.banks.firstIndex(where: { $0.contains(p) }) { Banks.shown = b; to = Banks.slots(b).first { t.inserts[$0] == nil }.map { (t.id, $0) } }   // over a bank button: turn to it, and land in its first free slot if dropped there
                else if let n = l.ins.firstIndex(where: { $0.insetBy(dx: -4, dy: -1).contains(p) }) { to = (t.id, l.first + n) } else if t.id != id, let n = t.inserts.firstIndex(where: { $0 == nil }) { to = (t.id, n) } }; if let q = to, q.0 == id, q.1 == k { to = nil }
            carry = (id, k, p, to, e.modifierFlags.contains(.option), false); needsDisplay = true
        }
    }
    /// Dragging along a send sets its level. Dragging it up or down out of its slot, or with Option held, picks it up like a plugin.
    private func carrySend(_ id: UUID, _ k: Int, _ p0: CGPoint, _ r: CGRect, _ was: SendSlot) {
        let level = drag; drag = { [unowned self] e in
            let p = convert(e.locationInWindow, from: nil), out = p.y < r.minY - 6 || p.y > r.maxY + 6 || e.modifierFlags.contains(.option) && hypot(p.x - p0.x, p.y - p0.y) > 5; guard carry != nil || out else { level?(e); return }
            if carry == nil { s.cancel() }; if p.x < 20 { x0 -= 14; clamp() } else if p.x > mainWidth - 20, p.x < mainWidth + 6 { x0 += 14; clamp() }
            var to: (UUID, Int)?; if let (t, l) = hit(p), t.kind.hasAudio, t.kind != .master, t.id == id || t.id != was.dest && s.canRoute(t.id, was.dest) {
                if t.id != id, let n = t.sends.firstIndex(where: { $0?.dest == was.dest }) { to = (t.id, n) }   // it already feeds that aux: take over that send
                else if let n = l.sends.firstIndex(where: { $0.insetBy(dx: -4, dy: -1).contains(p) }) { to = (t.id, n) } else if t.id != id, let n = t.sends.firstIndex(where: { $0 == nil }) { to = (t.id, n) } }; if let q = to, q.0 == id, q.1 == k { to = nil }
            carry = (id, k, p, to, e.modifierFlags.contains(.option) && to?.0 != id, true); needsDisplay = true
        }
    }
    private func dropSend(copy: Bool) {
        guard let c = carry, let (id, n) = c.to, let x = s.project[c.from]?.sends[c.slot] else { return }
        if id == c.from { return s.edit("Move Send") { $0[id]?.swapSends(c.slot, n) } }   // two sends to one aux from the same strip would only add up, so this always moves
        s.edit(copy ? "Copy Send" : "Move Send") { p in let lane = p[c.from]?.lane(.send(c.slot)); if !copy { p[c.from]?.clearSend(c.slot) }; p[id]?.clearSend(n); p[id]?.sends[n] = x; if !copy, let lane { p[id]?.setLane(.send(n), lane) } }
    }
    private func dropPlugin(copy: Bool) {
        guard let c = carry, let (id, n) = c.to, let x = s.project[c.from]?.inserts[c.slot] else { return }; let same = id == c.from; if !same || !copy { PluginWindow.closeAll() }
        s.edit(copy ? "Copy Plugin" : "Move Plugin") { p in
            if copy { p[id]?.setInsert(n, same ? x : StripMenus.fit(x, id)) } else if same { p[id]?.swapInserts(c.slot, n) }
            else { let lanes = (p[c.from]?.autos ?? []).filter { $0.slot == c.slot }; p[c.from]?.setInsert(c.slot, nil); p[id]?.setInsert(n, StripMenus.fit(x, id)); for l in lanes { switch l.target { case .param(_, let i): p[id]?.setLane(.param(n, i), l.points); case .bypass: p[id]?.setLane(.bypass(n), l.points); default: break } } }
        }
    }
    private func paintCarry() {
        guard let c = carry, let name = c.send ? s.project[c.from]?.sends[c.slot].map({ s.project[$0.dest]?.name ?? "Send" }) : s.project[c.from]?.inserts[c.slot].map({ PluginSpec.byID[$0.uid]?.name ?? "Plugin" }) else { return }; if let (id, n) = c.to, let (t, tx) = onScreen().first(where: { $0.0.id == id }) { let l = layout(t, tx), v = c.send ? l.sends : l.ins, j = c.send ? n : n - l.first; if v.indices.contains(j) { Draw.stroke(v[j].insetBy(dx: -1, dy: -1), Theme.solo, 3, 2) } else { Draw.stroke(l.r, Theme.solo, 3, 2) } }
        let r = CGRect(x: c.at.x + 8, y: c.at.y - 8, width: 112, height: 17); Draw.fill(r, (c.send ? Theme.green : Theme.accent).withAlphaComponent(0.92), 3); Draw.text((c.copy ? "+ " : "") + name, r.insetBy(dx: 5, dy: 0), Theme.font(10, .semibold), Theme.back)
    }
    override func flagsChanged(with e: NSEvent) { if carry != nil { carry!.copy = e.modifierFlags.contains(.option); needsDisplay = true } }
    private var pendingSelect: UUID?, drop: (() -> Void)?
    private func reorder(_ id: UUID) {
        var x: CGFloat?; drag = { [unowned self] e in
            let p = convert(e.locationInWindow, from: nil); x = x ?? p.x; guard abs(p.x - x!) > 8 || dropMark != nil else { return }; pendingSelect = nil; let f = free, u = (p.x + x0) / Self.W, i = max(0, min(f.count, Int(u.rounded()))), over = Int(u), ids = s.selectedStrips
            if p.x < 20 { x0 -= 14 } else if p.x > mainWidth - 20 { x0 += 14 }
            if over >= 0, over < f.count, f[over].kind.isFolder, !ids.contains(f[over].id), abs(u - CGFloat(over) - 0.5) < 0.25 { let fo = f[over].id; dropMark = (CGFloat(over) + 0.5) * Self.W - x0; drop = { [unowned self] in s.edit("Move to Folder") { p in for q in ids where q != fo && !p.descendants(of: q).contains(fo) { p[q]?.parent = fo }; p.normaliseOrder() } } }   // onto the middle of a folder
            else { dropMark = CGFloat(i) * Self.W - x0; let a = i < f.count ? f[i] : nil; drop = { [unowned self] in s.move(ids, before: a?.id, parent: a?.parent) } }
            refresh()
        }
    }
    override func mouseDragged(with e: NSEvent) { drag?(e) }
    override func mouseUp(with e: NSEvent) { if let p = pendingSelect { s.selectedStrips = [p] }; pendingSelect = nil; drag = nil; s.end(); if let f = tap { tap = nil; f() }; if let c = carry { let o = e.modifierFlags.contains(.option); c.send ? dropSend(copy: o) : dropPlugin(copy: o); carry = nil }; if dropMark != nil { drop?() }; dropMark = nil; drop = nil; needsDisplay = true }
    override func rightMouseDown(with e: NSEvent) { let p = convert(e.locationInWindow, from: nil); guard let (t, l) = hit(p) else { return }; if t.kind.hasAudio { for (j, r) in l.ins.enumerated() where r.contains(p) { return StripMenus.insert(t, l.first + j, self, r) }; if t.kind != .master { for (k, r) in l.sends.enumerated() where r.contains(p) { return StripMenus.send(t, k).pop(self, r) } } }; if !s.selectedStrips.contains(t.id) { s.selectedStrips = [t.id] }; StripMenus.strip(t).pop(self, CGRect(origin: p, size: .zero)) }
    private func editName(_ t: Strip, _ l: L) { drag = nil; InlineEditor.open(in: self, l.name, t.name) { n in if !n.isEmpty { self.s.edit("Rename") { $0[t.id]?.name = n } } } }
    @objc private func rename(_ n: Notification) { guard window != nil, !isHiddenOrHasHiddenAncestor, let id = n.object as? UUID else { return }; reveal(id); if let (t, x) = onScreen().first(where: { $0.0.id == id }) { editName(t, layout(t, x)) } }
    func tick() { overlay.needsDisplay = true }
}

/// Meters live above the console so animating them never redraws it.
final class MeterOverlay: NSView {
    weak var mix: MixView?; override var isFlipped: Bool { true }; override func hitTest(_ p: NSPoint) -> NSView? { nil }
    override init(frame: CGRect) { super.init(frame: frame); wantsLayer = true }; required init?(coder: NSCoder) { fatalError() }
    override func draw(_ d: CGRect) {
        guard let mix else { return }; let m = Meters.shared, s = Session.shared; let split = bounds.width - CGFloat(s.project.masters.count) * MixView.W - 6
        for (t, x) in mix.onScreen() where t.kind.hasAudio {
            NSGraphicsContext.saveGraphicsState(); if t.kind != .master { CGRect(x: 0, y: 0, width: split, height: bounds.height).clip() }; let r = mix.layout(t, x).meter, l = m.level[t.id] ?? (-99, -99), h = m.hold[t.id] ?? (-99, -99); let body = CGRect(x: r.minX, y: r.minY + 6, width: 8, height: r.height - 6)
            Draw.meter(body, l.0, hold: h.0); Draw.meter(body.offsetBy(dx: 10, dy: 0), l.1, hold: h.1); Draw.fill(CGRect(x: r.minX, y: r.minY, width: 18, height: 4), m.clipped.contains(t.id) ? Theme.rec : Theme.well, 1)
            if !Prefs.fadersOnly { let l = mix.layout(t, x); for (j, q) in l.ins.enumerated() { let k = l.first + j; if let i = t.inserts[k], !i.bypass { let g = tp_insert_meter(s.engine(t.id), Int32(k), 0); if abs(g) > 0.3 { Draw.fill(CGRect(x: q.minX + 3, y: q.maxY - 3, width: min(1, CGFloat(abs(g)) / 20) * (q.width - 6), height: 2), g < 0 ? Theme.rec : Theme.green) } } } }
            NSGraphicsContext.restoreGraphicsState()
        }
    }
}

// MARK: - Plugin picker

struct PluginPicker: View {
    static var popover: NSPopover?
    static func show(from v: NSView, _ r: CGRect, _ f: @escaping (PluginSpec) -> Void) { popover?.close(); let p = NSPopover(); p.behavior = .transient; p.contentViewController = NSHostingController(rootView: PluginPicker { x in p.close(); f(x) }); p.show(relativeTo: r, of: v, preferredEdge: .maxX); popover = p }
    let pick: (PluginSpec) -> Void
    @Local private var q = ""; @FocusState private var focus: Bool; @Local private var over: String? = nil
    private var found: [PluginSpec] { q.isEmpty ? PluginSpec.all : PluginSpec.all.filter { ($0.name + " " + $0.inspired + " " + $0.category + " " + $0.info).localizedCaseInsensitiveContains(q) } }
    var body: some View {
        VStack(spacing: 0) {
            TextField("Search by name or by the Waves plugin you know", text: $q).textFieldStyle(.roundedBorder).focused($focus).padding(10).onSubmit { if let f = found.first { pick(f) } }
            Divider()
            if found.isEmpty { Text("No plugins match “\(q)”.").foregroundStyle(.secondary).frame(maxHeight: .infinity) } else {
                ScrollView { LazyVStack(alignment: .leading, spacing: 1) { ForEach(Dictionary(grouping: found, by: \.category).sorted { a, b in order(a.key) < order(b.key) }, id: \.key) { c in
                    Text(c.key).font(.system(size: 11, weight: .bold)).foregroundStyle(.secondary).padding(.horizontal, 12).padding(.top, 10).padding(.bottom, 2)
                    ForEach(c.value) { p in Button { pick(p) } label: { HStack { Text(p.name).font(.system(size: 12, weight: .medium)); Spacer(); Text(p.inspired).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1) }.padding(.horizontal, 12).padding(.vertical, 4).background(over == p.id ? Color(Theme.slate) : .clear).contentShape(Rectangle()) }.buttonStyle(.plain).onHover { over = $0 ? p.id : over }.help(p.info) } } }.padding(.bottom, 8) }
            }
        }.frame(width: 430, height: 480).onAppear { focus = true }
    }
    private func order(_ c: String) -> Int { ["EQ", "Channel", "Dynamics", "Multiband", "Limiter", "Harmonics", "Reverb", "Delay", "Modulation", "Pitch", "Stereo", "Suites", "Guitar", "Utility"].firstIndex(of: c) ?? 99 }
}
