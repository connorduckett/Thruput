import AppKit
import TPEngine

/// What a lane controls. Values are 0...1 along the control's own travel.
enum AutoTarget: Codable, Hashable { case fader, pan, mute, send(Int), param(Int, Int), bypass(Int) }
enum AutoMode: Int, Codable, CaseIterable {
    case off, read, touch, latch, write
    var label: String { ["Off", "Read", "Touch", "Latch", "Write"][rawValue] }; var writes: Bool { rawValue >= 2 }
    var help: String { ["Automation is ignored", "Plays automation back", "Writes while you hold a control, then returns", "Writes from your first move until you stop", "Overwrites everything while playing, then switches to Touch"][rawValue] }
    var color: NSColor { [Theme.faint, Theme.green, Theme.solo, Theme.mute, Theme.rec][rawValue] }
}
struct AutoPoint: Codable, Equatable {
    var at: Int64, v: Float
    init(_ at: Int64, _ v: Float) { self.at = at; self.v = v }
    // Stored as [position, value]: a written mix has thousands of these.
    init(from d: Decoder) throws { var c = try d.unkeyedContainer(); at = try c.decode(Int64.self); v = try c.decode(Float.self) }
    func encode(to e: Encoder) throws { var c = e.unkeyedContainer(); try c.encode(at); try c.encode(v) }
}
struct AutoLane: Codable, Equatable { var target: AutoTarget; var points: [AutoPoint] }

enum Curve {
    static func value(_ p: [AutoPoint], _ t: Int64, _ step: Bool) -> Float {
        var a = 0, b = p.count; while a < b { let m = (a + b) / 2; if p[m].at <= t { a = m + 1 } else { b = m } }; if a == 0 { return p[0].v }; let q = p[a - 1]; if step || a == p.count { return q.v }
        return q.v + (p[a].v - q.v) * Float(Double(t - q.at) / Double(p[a].at - q.at))
    }
    /// Drops points a straight line already covers.
    static func thin(_ p: [AutoPoint], _ tol: Float = 0.002) -> [AutoPoint] {
        guard p.count > 2 else { return p }; var keep = [Bool](repeating: false, count: p.count); keep[0] = true; keep[p.count - 1] = true; var stack = [(0, p.count - 1)]
        while let (a, b) = stack.popLast() { guard b - a > 1 else { continue }; var best = tol, at = -1; for i in a + 1..<b { let w = Float(Double(p[i].at - p[a].at) / Double(max(1, p[b].at - p[a].at))), d = abs(p[i].v - (p[a].v + (p[b].v - p[a].v) * w)); if d > best { best = d; at = i } }; if at >= 0 { keep[at] = true; stack.append((a, at)); stack.append((at, b)) } }
        return p.indices.filter { keep[$0] }.map { p[$0] }
    }
    /// Merge one written stretch into a lane. `base` is where the control sat before; `returns` glides back afterwards.
    static func write(_ old: [AutoPoint], base: Float, _ seg: [AutoPoint], step: Bool, returns: Bool, rate: Double) -> [AutoPoint] {
        guard let f = seg.first, let l = seg.last else { return old }; let had = !old.isEmpty, was = { (t: Int64) in had ? value(old, t, step) : base }; var o = old.filter { $0.at < f.at }
        if step {
            if o.isEmpty, f.at > 0 { o.append(AutoPoint(0, was(f.at))) }; for q in seg where o.last?.v != q.v { o.append(q) }
            if !returns, had { let v = was(l.at + 1); if o.last?.v != v { o.append(AutoPoint(l.at + 1, v)) } }; return o + old.filter { $0.at > l.at + 1 }
        }
        if f.at > 0 { o.append(AutoPoint(f.at, was(f.at))) }; let quick = Double(l.at - f.at) < rate * 0.05; o += thin((f.at > 0 ? seg.map { AutoPoint($0.at + 1, $0.v) } : seg))
        if quick { return o + old.filter { $0.at > l.at + 1 } }                       // a click or a typed value holds until the next point
        guard had || returns else { return o }; let g = l.at + 1 + Int64(rate * 0.12); o.append(AutoPoint(g, was(g))); return o + old.filter { $0.at > g }
    }
}

extension Strip {
    var mode: AutoMode { autoMode ?? .read }
    func lane(_ t: AutoTarget) -> [AutoPoint]? { autos?.first { $0.target == t && !$0.points.isEmpty }?.points }
    var liveLanes: [AutoLane] { mode == .off ? [] : (autos ?? []).filter { !$0.points.isEmpty && value($0.target) != nil } }
    mutating func setLane(_ t: AutoTarget, _ p: [AutoPoint]) { var a = autos ?? []; if let i = a.firstIndex(where: { $0.target == t }) { if p.isEmpty { a.remove(at: i) } else { a[i].points = p } } else if !p.isEmpty { a.append(AutoLane(target: t, points: p)) }; autos = a.isEmpty ? nil : a }
    private func spec(_ k: Int, _ i: Int) -> ParamSpec? { guard k < inserts.count, let x = inserts[k], let s = PluginSpec.byID[x.uid], i < s.params.count, i < x.params.count else { return nil }; return s.params[i] }
    func value(_ t: AutoTarget) -> Float? {
        switch t { case .fader: return Float(Fader.position(fader)); case .pan: return kind.hasAudio ? (pan + 1) / 2 : nil; case .mute: return mute ? 1 : 0; case .send(let k): return k < sends.count ? sends[k].map { Float(Fader.position($0.level)) } : nil
        case .param(let k, let i): return spec(k, i).map { Float($0.norm(inserts[k]!.params[i])) }; case .bypass(let k): return k < inserts.count ? inserts[k].map { $0.bypass ? 1 : 0 } : nil }
    }
    mutating func set(_ t: AutoTarget, _ v: Float) {
        switch t { case .fader: fader = Fader.db(CGFloat(v)); case .pan: pan = abs(v - 0.5) < 0.0005 ? 0 : v * 2 - 1; case .mute: mute = v > 0.5; case .send(let k): sends[k]?.level = Fader.db(CGFloat(v))
        case .param(let k, let i): if let s = spec(k, i) { inserts[k]!.params[i] = s.isToggle || s.isChoice ? s.value(CGFloat(v)).rounded() : s.value(CGFloat(v)) }; case .bypass(let k): inserts[k]?.bypass = v > 0.5 }
    }
    func steps(_ t: AutoTarget) -> Bool { switch t { case .mute, .bypass: return true; case .param(let k, let i): return spec(k, i).map { $0.isToggle || $0.isChoice } ?? false; default: return false } }
    /// Can't follow a moving value without rebuilding its impulse on the audio thread.
    func canAutomate(_ t: AutoTarget) -> Bool { if case .param(let k, let i) = t { return !(inserts[k]?.uid == "impulseverb" && i < 2) }; return value(t) != nil }
    func title(_ t: AutoTarget) -> String {
        switch t { case .fader: return "Volume"; case .pan: return "Pan"; case .mute: return "Mute"; case .send(let k): return "Send: " + (sends[k].flatMap { Session.shared.project[$0.dest]?.name } ?? "-")
        case .param(let k, let i): return spec(k, i).map { p in (p.group.hasPrefix("Band") || p.group.hasPrefix("Voice") || p.group.hasPrefix("Tap") ? p.group + " " : "") + p.name } ?? "-"; case .bypass(let k): return (inserts[k].flatMap { PluginSpec.byID[$0.uid]?.name } ?? "Plugin") + " bypass" }
    }
    func text(_ t: AutoTarget, _ v: Float) -> String {
        switch t { case .fader, .send: return Fader.text(Fader.db(CGFloat(v))) + " dB"; case .pan: let p = v * 2 - 1; return abs(p) < 0.005 ? "C" : String(format: "%@%.0f", p < 0 ? "L" : "R", abs(p) * 100); case .mute: return v > 0.5 ? "Muted" : "On"; case .bypass: return v > 0.5 ? "Bypassed" : "Active"; case .param(let k, let i): return spec(k, i).map { $0.text($0.value(CGFloat(v))) } ?? "" }
    }
    // Plugins and sends take their lanes with them.
    mutating func setInsert(_ k: Int, _ x: Insert?) { inserts[k] = x; autos = autos?.filter { $0.slot != k }; if autoView.map({ AutoLane(target: $0, points: []).slot }) == k { autoView = nil } }
    mutating func swapInserts(_ a: Int, _ b: Int) { inserts.swapAt(a, b); let m = { (k: Int) in k == a ? b : k == b ? a : k }, f = { (t: AutoTarget) -> AutoTarget in switch t { case .param(let k, let i): return .param(m(k), i); case .bypass(let k): return .bypass(m(k)); default: return t } }; autos = autos?.map { AutoLane(target: f($0.target), points: $0.points) }; autoView = autoView.map(f) }
    mutating func swapSends(_ a: Int, _ b: Int) { sends.swapAt(a, b); let f = { (t: AutoTarget) -> AutoTarget in t == .send(a) ? .send(b) : t == .send(b) ? .send(a) : t }; autos = autos?.map { AutoLane(target: f($0.target), points: $0.points) }; autoView = autoView.map(f) }
    mutating func clearSend(_ k: Int) { sends[k] = nil; setLane(.send(k), []); if autoView == .send(k) { autoView = nil } }
    /// Controls that differ between two versions of the same strip.
    func moved(from o: Strip) -> [AutoTarget] {
        var c: [AutoTarget] = []; if o.fader != fader { c.append(.fader) }; if o.pan != pan { c.append(.pan) }; if o.mute != mute { c.append(.mute) }
        if o.sends != sends { for k in sends.indices { if let a = o.sends[k], let b = sends[k], a.dest == b.dest, a.level != b.level { c.append(.send(k)) } } }
        if o.inserts != inserts { for k in inserts.indices { if let a = o.inserts[k], let b = inserts[k], a.uid == b.uid { if a.bypass != b.bypass { c.append(.bypass(k)) }; let d = b.params.indices.filter { $0 < a.params.count && a.params[$0] != b.params[$0] }; c += (d.count > 4 ? d.filter { lane(.param(k, $0)) != nil } : d).map { .param(k, $0) } } } }   // loading a preset isn't a move
        return c.filter(canAutomate)
    }
}
extension AutoLane { var slot: Int? { switch target { case .param(let k, _), .bypass(let k): return k; default: return nil } } }

/// A control being written while the transport runs.
struct AutoPass { let base: Float; var segs: [[AutoPoint]]; mutating func add(_ p: Int64, _ v: Float) { if let l = segs[segs.count - 1].last { if p < l.at { segs.append([]) } else if p == l.at { segs[segs.count - 1].removeLast() } }; segs[segs.count - 1].append(AutoPoint(p, v)) } }
struct AutoKey: Hashable { let id: UUID, target: AutoTarget }

extension Session {
    /// Deletes the highlighted points. The line then runs straight between what is left on either side.
    func deleteAuto() {
        guard let h = selectedAuto, !recording else { return NSSound.beep() }; let was = project; edit("Delete Automation") { p in for (id, t) in h.lanes { if let v = p[id]?.lane(t) { p[id]?.setLane(t, v.filter { $0.at < h.from || $0.at > h.to }) } } }; selectedAuto = nil; if project == was { NSSound.beep() }
    }
    func clearAuto(_ ids: Set<UUID>) { edit("Clear Automation") { p in for i in ids { p[i]?.autos = nil } }; selectedAuto = nil }
}
enum AutoMenu {
    static func clear(_ ids: Set<UUID>) -> ActionItem { let s = Session.shared; return ActionItem(ids.count > 1 ? "Clear Automation on \(ids.count) Strips" : "Clear Automation", enabled: !s.recording && ids.contains { s.project[$0]?.autos != nil }) { s.clearAuto(ids) } }
    /// Right-clicking a lane on the Edit page.
    static func points(_ t: Strip, _ v: AutoTarget) -> NSMenu {
        let s = Session.shared, h = s.selectedAuto, ids = s.selectedStrips.contains(t.id) ? s.selectedStrips : [t.id]
        return NSMenu(items: [ActionItem("Delete Highlighted Automation", enabled: h != nil && !s.recording) { s.deleteAuto() }, ActionItem("Highlight All of It", enabled: t.lane(v) != nil) { s.selectedClips = []; s.selectedAuto = .init(lanes: [t.id: v], from: 0, to: .max) }, .separator(), ActionItem("Clear \(t.title(v)) Automation", enabled: t.lane(v) != nil && !s.recording) { s.edit("Clear Automation") { $0[t.id]?.setLane(v, []) }; s.selectedAuto = nil }, clear(ids)])
    }
    static func modes(_ ids: @escaping () -> [UUID], current: AutoMode?) -> [NSMenuItem] { AutoMode.allCases.map { m in let i = ActionItem(m.label, on: m == current) { Session.shared.edit("Automation Mode") { p in for x in ids() { p[x]?.autoMode = m } } }; i.toolTip = m.help; return i } }
    static func lane(_ t: Strip) -> NSMenu {
        let s = Session.shared, show = { (v: AutoTarget?) in s.update { $0[t.id]?.autoView = v } }, item = { (x: AutoTarget) in ActionItem(t.title(x) + (t.lane(x) != nil ? "  •" : ""), on: t.autoView == x) { show(x) } }
        var m: [NSMenuItem] = [.sectionHeader(title: "Show"), ActionItem(t.kind == .track ? "Waveform" : "Nothing", on: t.autoView == nil) { show(nil) }, item(.fader)]; if t.kind.hasAudio { m.append(item(.pan)) }; m.append(item(.mute)); for k in t.sends.indices where t.sends[k] != nil { m.append(item(.send(k))) }
        for k in t.inserts.indices { if let x = t.inserts[k], let sp = PluginSpec.byID[x.uid] { let used = (t.autos ?? []).contains { $0.slot == k }; m.append(.sub(sp.name + (used ? "  •" : ""), [item(.bypass(k)), .separator()] + sp.params.indices.filter { t.canAutomate(.param(k, $0)) }.map { item(.param(k, $0)) })) } }
        m += [.sectionHeader(title: "Mode")] + modes({ [t.id] }, current: t.mode) + [.separator()]
        if let v = t.autoView, t.lane(v) != nil { let p = s.project; if p.loopEnd > p.loopStart { m.append(ActionItem("Clear \(t.title(v)) in Loop Range") { s.edit("Clear Automation") { q in let keep = (q[t.id]?.lane(v) ?? []).filter { $0.at < p.loopStart || $0.at > p.loopEnd }; q[t.id]?.setLane(v, keep) } }) }; m.append(ActionItem("Clear \(t.title(v)) Automation") { s.edit("Clear Automation") { $0[t.id]?.setLane(v, []) } }) }
        m.append(ActionItem("Clear All Automation on \(t.name)", enabled: t.autos != nil) { s.edit("Clear Automation") { $0[t.id]?.autos = nil } }); return NSMenu(items: m)
    }
}
