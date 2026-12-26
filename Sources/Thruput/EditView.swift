import AppKit
import SwiftUI
import TPEngine

/// Track headers on the left, clips and waveforms on a timeline.
final class EditView: NSView {
    override var isFlipped: Bool { true }; override var acceptsFirstResponder: Bool { true }
    private var RH: CGFloat { Prefs.tempoLane ? 58 : 40 }; private let HW: CGFloat = 236, FH: CGFloat = 26
    private var t0: Double = 0, spp: Double = 2000, y0: CGFloat = 0
    private var laneH: CGFloat { get { CGFloat(UserDefaults.standard.object(forKey: "laneH") as? Double ?? 58) } set { UserDefaults.standard.set(Double(max(24, min(260, newValue))), forKey: "laneH") } }
    private let head = NSView(), bar = NSScroller(), vbar = NSScroller(), meters = EditMeters(); private var drag: ((CGPoint, NSEvent) -> Void)?, up: (() -> Void)?, marquee: CGRect?, dropRow: CGFloat?, frame_ = 0
    private var s: Session { .shared }; private var rate: Double { s.project.rate }

    override init(frame: CGRect) {
        super.init(frame: frame); wantsLayer = true; head.wantsLayer = true; head.layer!.backgroundColor = Theme.text.cgColor; meters.edit = self; [meters, head, bar, vbar].forEach(addSubview)
        for b in [bar, vbar] { b.scrollerStyle = .overlay; b.controlSize = .small; b.target = self; b.isEnabled = true }; bar.action = #selector(hs); vbar.action = #selector(vs)
        for n in [Notification.Name.session, .selection, .transport] { NotificationCenter.default.addObserver(self, selector: #selector(refresh), name: n, object: nil) }; NotificationCenter.default.addObserver(self, selector: #selector(chase), name: .chase, object: nil); NotificationCenter.default.addObserver(self, selector: #selector(rename(_:)), name: .rename, object: nil)
    }
    required init?(coder: NSCoder) { fatalError() }

    struct Row { let s: Strip, y: CGFloat, h: CGFloat }
    func rows() -> [Row] { var y = RH - y0, o: [Row] = []; for t in s.project.visible { let h = t.kind == .track ? laneH : t.autoView != nil ? max(laneH, 50) : FH; o.append(Row(s: t, y: y, h: h)); y += h + 1 }; return o }
    private var contentH: CGFloat { rows().last.map { $0.y + $0.h + y0 } ?? RH }
    private func x(_ f: Int64) -> CGFloat { HW + CGFloat((Double(f) - t0) / spp) }
    private func time(_ x: CGFloat) -> Int64 { max(0, Int64(t0 + Double(x - HW) * spp)) }
    private var span: Double { max(Double(s.project.end), Double(s.position), rate * 60) * 1.1 + rate * 10 }

    override func layout() { super.layout(); meters.frame = bounds; bar.frame = CGRect(x: HW, y: bounds.height - 12, width: bounds.width - HW, height: 12); vbar.frame = CGRect(x: bounds.width - 12, y: RH, width: 12, height: bounds.height - RH - 12); refresh() }
    private var chaseN = 0; @objc private func chase() { chaseN += 1; if !isHidden, !s.playing || chaseN % 3 == 0 { setNeedsDisplay(CGRect(x: 0, y: 0, width: HW, height: bounds.height)) } }
    @objc func refresh() { clamp(); needsDisplay = true; placeHead() }
    private func clamp() {
        let w = Double(bounds.width - HW) * spp; t0 = max(0, min(t0, max(0, span - w * 0.5))); let my = max(0, contentH - bounds.height + 30); y0 = max(0, min(y0, my))
        bar.knobProportion = min(1, w / span); bar.doubleValue = span > w ? min(1, t0 / (span - w)) : 0; vbar.isHidden = my <= 0; vbar.knobProportion = min(1, bounds.height / max(1, contentH)); vbar.doubleValue = my > 0 ? Double(y0 / my) : 0
    }
    @objc private func hs() { let w = Double(bounds.width - HW) * spp; switch bar.hitPart { case .decrementPage: t0 -= w; case .incrementPage: t0 += w; default: t0 = bar.doubleValue * max(0, span - w) }; refresh() }
    @objc private func vs() { let my = max(0, contentH - bounds.height + 30); switch vbar.hitPart { case .decrementPage: y0 -= bounds.height / 2; case .incrementPage: y0 += bounds.height / 2; default: y0 = CGFloat(vbar.doubleValue) * my }; refresh() }
    override func scrollWheel(with e: NSEvent) {
        let k: CGFloat = e.hasPreciseScrollingDeltas ? 1 : 16, m = e.modifierFlags
        if m.contains(.command) { zoom(exp(-Double(e.scrollingDeltaY * k) * 0.01), at: convert(e.locationInWindow, from: nil).x) } else if m.contains(.option) { laneH += e.scrollingDeltaY * k * 0.3; refresh() } else { t0 -= Double(e.scrollingDeltaX * k) * spp; y0 -= e.scrollingDeltaY * k; refresh() }
    }
    override func magnify(with e: NSEvent) { zoom(1 / (1 + Double(e.magnification)), at: convert(e.locationInWindow, from: nil).x) }
    func zoom(_ f: Double, at px: CGFloat? = nil) { let c = max(HW, px ?? min(max(x(s.position), HW), bounds.width)), t = t0 + Double(c - HW) * spp; spp = max(0.5, min(rate * 30, spp * f)); t0 = t - Double(c - HW) * spp; refresh() }
    func zoomFit() { t0 = 0; spp = max(1, max(Double(s.project.end), rate * 10) * 1.03 / Double(max(100, bounds.width - HW))); refresh() }
    func laneZoom(_ d: CGFloat) { laneH += d; refresh() }

    func tick() {
        meters.needsDisplay = true; placeHead(); let p = x(s.position), ran = wasPlaying; wasPlaying = s.playing
        guard s.playing else { if ran, Prefs.follow, p > bounds.width || p < HW { t0 = max(0, Double(s.position) - Double(bounds.width - HW) * spp * 0.05); refresh() }; return }   // stopping sent the playhead back out of view
        if Prefs.follow, drag == nil, p > bounds.width - 30 || p < HW { t0 = Double(s.position) - Double(bounds.width - HW) * spp * 0.05; refresh() }; frame_ += 1; if s.recording, frame_ % 4 == 0 { needsDisplay = true }
    }
    private var wasPlaying = false; var headShown: Bool { let p = x(s.position); return p >= HW && p <= bounds.width }
    private func placeHead() { let p = x(s.position); head.isHidden = p < HW; head.frame = CGRect(x: p.rounded(), y: 16, width: 1, height: bounds.height - 28); head.layer?.backgroundColor = (s.recording ? Theme.rec : Theme.text).cgColor }

    // MARK: Drawing

    override func draw(_ d: CGRect) {
        Draw.fill(bounds, Theme.back); let rs = rows(), p = s.project, live = s.liveTakes()
        NSGraphicsContext.saveGraphicsState(); CGRect(x: HW, y: RH, width: bounds.width - HW, height: bounds.height - RH).clip()
        for r in rs where r.y + r.h > RH && r.y < bounds.height { Draw.fill(CGRect(x: HW, y: r.y, width: bounds.width - HW, height: r.h), r.s.kind == .track ? Theme.panel.withAlphaComponent(s.selectedStrips.contains(r.s.id) ? 1 : 0.6) : Theme.indigo.withAlphaComponent(0.6)) }
        for t in ticks() where t.major { Draw.fill(CGRect(x: t.x, y: RH, width: 1, height: bounds.height), Theme.slate.withAlphaComponent(0.28)) }
        for r in rs where r.s.kind == .track && r.y + r.h > RH && r.y < bounds.height {
            for c in r.s.clips { clip(c, r, r.s, Theme.strips[r.s.color % 8], sel: s.selectedClips.contains(c.id)) }
            for t in live[r.s.id] ?? [] { let a = x(t.start), b = x(t.start + t.length), box = CGRect(x: a, y: r.y + 1, width: b - a, height: r.h - 2); Draw.fill(box, Theme.rec.withAlphaComponent(0.22), 3); wave(t.files, box, t.offset, 1, Theme.rec) }
        }
        for r in rs where r.s.autoView != nil && r.y + r.h > RH && r.y < bounds.height { curve(r, r.s.autoView!) }
        beatLines(rs); clickLane(rs)
        if p.loopEnd > p.loopStart, p.loopOn { Draw.fill(CGRect(x: x(p.loopStart), y: RH, width: x(p.loopEnd) - x(p.loopStart), height: bounds.height), Theme.accent.withAlphaComponent(0.07)) }
        for m in p.markers { Draw.fill(CGRect(x: x(m.at), y: RH, width: 1, height: bounds.height), Theme.solo.withAlphaComponent(0.45)) }
        if let m = marquee { Draw.fill(m, Theme.accent.withAlphaComponent(0.15)); Draw.stroke(m, Theme.accent) }
        if p.end == 0, live.isEmpty, !rs.isEmpty { Draw.text("Arm tracks and record, or drop audio files here.", CGRect(x: HW, y: bounds.midY, width: bounds.width - HW, height: 20), Theme.font(13), Theme.dim, .center) }
        NSGraphicsContext.restoreGraphicsState(); ruler(p); defer { overlays(rs) }
        NSGraphicsContext.saveGraphicsState(); CGRect(x: 0, y: RH, width: HW, height: bounds.height - RH).clip(); Draw.fill(CGRect(x: 0, y: RH, width: HW, height: bounds.height), Theme.back); for r in rs where r.y + r.h > RH && r.y < bounds.height { header(r) }; if let y = dropRow { Draw.fill(CGRect(x: 0, y: y - 1.5, width: HW, height: 3), Theme.accent) }; NSGraphicsContext.restoreGraphicsState()
        Draw.fill(CGRect(x: 0, y: 0, width: HW, height: RH), Theme.charcoal); Draw.text("\(p.trackCount) tracks", CGRect(x: 12, y: 0, width: 120, height: RH), Theme.font(11), Theme.dim); Draw.button("Link clips", linkR, on: Prefs.linkClips, Theme.accent); Draw.fill(CGRect(x: HW - 1, y: 0, width: 1, height: bounds.height), Theme.line)
    }
    /// A clip on its way in from the clip list, and where the pointer is.
    var carry: (Clip, CGPoint)? { didSet { if carry != nil || oldValue != nil { needsDisplay = true } } }
    /// The track and time under a point. No track means a new one; nil is off the page.
    func dropSpot(_ p: CGPoint) -> (track: UUID?, at: Int64)? { guard bounds.contains(p) else { return nil }; let r = rows().first { p.y > RH && p.y >= $0.y && p.y < $0.y + $0.h }; return (r?.s.kind == .track && r?.s.click != true ? r!.s.id : nil, p.x < HW ? 0 : time(p.x)) }
    /// Scrolls to a clip, opening the folders it is in.
    func reveal(_ id: UUID) {
        guard let t = s.project.strips.first(where: { $0.clips.contains { $0.id == id } }), let c = s.clip(id) else { return }; if !s.project.visible.contains(where: { $0.id == t.id }) { s.edit("Fold") { p in var q = p[t.id]?.parent; while let f = q { p[f]?.collapsed = false; q = p[f]?.parent } } }
        guard let r = rows().first(where: { $0.s.id == t.id }) else { return }; if r.y < RH || r.y + r.h > bounds.height - 14 { y0 += r.y - (bounds.height - r.h) / 2 }; if x(c.end) < HW + 20 || x(c.start) > bounds.width - 20 { t0 = max(0, Double(c.start) - Double(bounds.width - HW) * spp * 0.1) }; refresh()
    }
    private func overlays(_ rs: [Row]) {
        if let (c, p) = carry, let d = dropSpot(p) { let r = d.track.flatMap { i in rs.first { $0.s.id == i } }, y = r?.y ?? max(RH, min(p.y - laneH / 2, bounds.height - laneH)), a = x(d.at), b = CGRect(x: a, y: y + 1, width: max(4, CGFloat(Double(c.length) / spp)), height: r?.h ?? laneH).intersection(CGRect(x: HW, y: RH, width: bounds.width - HW, height: bounds.height)); Draw.fill(b, Theme.accent.withAlphaComponent(0.35), 3); Draw.stroke(b, Theme.accent, 3); Draw.text(r == nil ? "\(c.name) on a new track" : c.name, b.insetBy(dx: 8, dy: 0), Theme.font(11, .medium), Theme.text) }
        if let held { for r in rs { if let c = r.s.clips.first(where: { $0.id == held }), let g = gainR(c, r) { bigGain(c, g) } } }
        if let (o, m) = hint { let w = CGFloat(m.count) * 6.5 + 14, b = CGRect(x: max(HW + 2, min(o.x + 12, bounds.width - w - 4)), y: max(RH + 2, o.y - 22), width: w, height: 17); Draw.fill(b, Theme.text, 3); Draw.text(m, b, Theme.mono(10, .medium), Theme.back, .center) }
    }
    /// While Fix Drum Timing is open: grid lines, and a flag on each hit. Orange moves, green is already in time, grey isn't on the grid.
    private func beatLines(_ rs: [Row]) {
        let d = DrumFix.shared; guard d.showing, let q = d.plan else { return }; let on = rs.filter { q.tracks.contains($0.s.id) && $0.y + $0.h > RH && $0.y < bounds.height }; guard !on.isEmpty else { return }; let a = Double(time(HW)), b = Double(time(bounds.width)), gap = Double(q.beats[1] - q.beats[0]) / spp / Double(q.perBeat)
        if gap * Double(q.perBeat) > 7 { let first = max(0, (q.beats.firstIndex { Double($0) >= a } ?? q.beats.count) - 1); for k in (first * q.perBeat)..<((q.beats.count - 1) * q.perBeat) { guard gap > 7 || k % q.perBeat == 0 else { continue }; guard let p = q.position(k) else { break }; if p > b { break }; for r in on { Draw.fill(CGRect(x: HW + CGFloat((p - t0) / spp), y: r.y, width: 1, height: r.h), Theme.accent.withAlphaComponent(k % q.perBeat == 0 ? 0.75 : 0.32)) } } }
        var last: CGFloat = -9; for i in q.hits.indices { let sh = q.shift(i), at = q.hits[i].at + (d.applied ? sh : 0); if Double(at) < a { continue }; if Double(at) > b { break }; let c = x(at); if c - last < 2 { continue }; last = c; let col = q.targets[i] < 0 ? Theme.faint : sh != 0 && !d.applied ? Theme.mute : Theme.green; for r in on { Draw.fill(CGRect(x: c, y: r.y + 1, width: 1.5, height: r.h - 2), col.withAlphaComponent(0.9)); Draw.fill(CGRect(x: c, y: r.y + 1, width: 6, height: 5), col) } }
    }
    private var linkR: CGRect { CGRect(x: HW - 84, y: 11, width: 74, height: 18) }
    private func ticks() -> [(x: CGFloat, t: Double, major: Bool)] { let steps = [0.001, 0.005, 0.01, 0.05, 0.1, 0.5, 1, 5, 10, 30, 60, 300, 600, 1800, 3600], want = 90 * spp / rate, st = steps.first { $0 >= want } ?? 7200, sub = st / 5; var o: [(CGFloat, Double, Bool)] = [], i = (t0 / rate / sub).rounded(.down); while true { let t = i * sub, px = HW + CGFloat((t * rate - t0) / spp); if px > bounds.width { break }; if px >= HW { o.append((px, t, Int(i) % 5 == 0)) }; i += 1 }; return o }
    // MARK: Tempo lane

    private var grid: (marks: [TempoMark], rate: Double, end: Int64, beats: [Beat])?
    private func beats() -> [Beat] { let end = time(bounds.width) + 1, m = s.project.marks; if let g = grid, g.marks == m, g.rate == rate, g.end >= end { return g.beats }; let e = end + Int64(rate * 600), b = s.project.beats(to: e); grid = (m, rate, e, b); return b }
    private func seen() -> ArraySlice<Beat> { let b = beats(), a = time(HW), z = time(bounds.width); var lo = 0, hi = b.count; while lo < hi { let k = (lo + hi) / 2; if b[k].at < a { lo = k + 1 } else { hi = k } }; let f = max(0, lo - 1); return b[f..<(b[f...].firstIndex { $0.at > z } ?? b.count)] }
    func tempoX(_ m: TempoMark) -> CGFloat { x(m.at) }
    private func tempoR(_ m: TempoMark) -> CGRect { CGRect(x: x(m.at), y: 41, width: CGFloat(TempoMark.text(m.bpm).count) * 6 + (m.glide == true ? 22 : 10), height: 14) }
    private func tempoLane(_ p: Project) {
        guard RH > 40 else { return }; Draw.fill(CGRect(x: HW, y: 40, width: bounds.width - HW, height: RH - 40), Theme.well); let v = seen(); if v.count > 1 { let gap = (x(v.last!.at) - x(v.first!.at)) / CGFloat(v.count - 1); for b in v where x(b.at) >= HW && (gap > 4 || b.beat == 0 && gap * 4 > 4) { Draw.fill(CGRect(x: x(b.at), y: b.beat == 0 ? 42 : 50, width: 1, height: RH - (b.beat == 0 ? 42 : 50)), Theme.accent.withAlphaComponent(b.beat == 0 ? 0.8 : 0.4)) } }
        for m in p.marks { let r = tempoR(m); if r.maxX > HW, r.minX < bounds.width { Draw.fill(r, Theme.accent, 2); Draw.text(TempoMark.text(m.bpm) + (m.glide == true ? " →" : ""), r.insetBy(dx: 4, dy: 0), Theme.font(9, .bold), Theme.back) } }
        Draw.fill(CGRect(x: HW, y: RH - 1, width: bounds.width - HW, height: 1), Theme.line)
    }
    private func clickLane(_ rs: [Row]) { guard let r = rs.first(where: { $0.s.click == true }), r.y + r.h > RH, r.y < bounds.height, r.s.autoView == nil else { return }; let on = s.project.clicker.on, v = seen(); guard v.count > 1, (x(v.last!.at) - x(v.first!.at)) / CGFloat(v.count - 1) > 3 else { return }; for b in v { let h = (r.h - 8) * (b.beat == 0 ? 1 : 0.5); Draw.fill(CGRect(x: x(b.at), y: r.y + r.h - 4 - h, width: 2, height: h), on ? Theme.accent.withAlphaComponent(b.beat == 0 ? 0.9 : 0.55) : Theme.faint) } }
    private func editMark(_ m: TempoMark) { InlineEditor.open(in: self, CGRect(x: max(HW, x(m.at)), y: 40, width: 56, height: 16), TempoMark.text(m.bpm)) { [unowned self] t in if let b = Double(t.replacingOccurrences(of: ",", with: ".")), TempoMark.range.contains(b) { s.edit("Tempo") { $0.setMark(m.id) { $0.bpm = b } } } else { NSSound.beep() } } }
    private func removeMark(_ m: TempoMark) { s.edit("Delete Tempo Change") { p in let v = p.marks.filter { $0.id != m.id }; p.tempo = v.isEmpty ? nil : v } }
    private func addMark(_ at: Int64) { var id: UUID?; s.edit("Add Tempo Change") { id = $0.addMark(at) }; if let m = s.project.marks.first(where: { $0.id == id }), !SelfCheck.active { editMark(m) } }
    private func tempoDown(_ p: CGPoint, _ e: NSEvent) {
        guard let m = s.project.marks.last(where: { tempoR($0).contains(p) }) else { if e.clickCount == 2 { addMark(time(p.x)) } else { s.locate(time(p.x)) }; return }
        if e.modifierFlags.contains(.option) { return removeMark(m) }; if e.clickCount == 2 { return editMark(m) }; let v = s.project.marks, i = v.firstIndex { $0.id == m.id }!, lo = i > 0 ? v[i - 1].at + Int64(rate / 20) : 0, hi = i + 1 < v.count ? v[i + 1].at - Int64(rate / 20) : Int64.max / 4; var moved = false; s.begin("Move Tempo Change")
        drag = { [unowned self] q, _ in if abs(q.x - p.x) > 3 { moved = true }; guard moved else { return }; let a = max(lo, min(hi, m.at + Int64(Double(q.x - p.x) * spp))); s.update { $0.setMark(m.id) { $0.at = a } } }; up = { [unowned self] in if !moved { s.locate(m.at) } }
    }
    private func tempoMenu(_ m: TempoMark?, _ at: Int64) -> [NSMenuItem] {
        guard let m else { return [ActionItem("Add Tempo Change Here…") { self.addMark(at) }, .separator(), ActionItem("Follow the Song's Tempo…") { ClickWindow.shared.open() }, ActionItem("Click and Count-Off…") { ClickWindow.shared.open() }] }; let set = { [unowned self] (n: String, f: @escaping (inout TempoMark) -> Void) in s.edit(n) { $0.setMark(m.id, f) } }
        return [ActionItem("Set Tempo…") { self.editMark(m) }, .sub("Beats per Bar", (2...12).map { n in ActionItem("\(n)", on: m.beats == n) { set("Beats per Bar") { $0.beats = n } } }), ActionItem("Glide to the Next Tempo", on: m.glide == true, enabled: s.project.marks.last?.id != m.id) { set("Glide") { $0.glide = $0.glide == true ? nil : true } }, ActionItem("Start a Bar Here", on: (m.beat ?? 0) == 0) { set("Start a Bar") { $0.beat = nil } }, .separator(), ActionItem("Delete") { self.removeMark(m) }]
    }
    /// What a right-click on the timeline offers.
    func rulerMenu(_ p: CGPoint) -> NSMenu {
        let at = time(p.x); if p.y >= 40 { return NSMenu(items: tempoMenu(s.project.marks.last { tempoR($0).contains(p) }, at)) }
        if let m = s.project.markers.last(where: { markerR($0).contains(p) }) { return NSMenu(items: [ActionItem("Rename…") { self.editMarker(m) }, ActionItem("Move to Playhead") { let at = self.s.position; self.s.edit("Move Marker") { $0.moveMarker(m.id, at) } }, .separator(), ActionItem("Delete") { self.s.edit("Delete Marker") { $0.markers.removeAll { $0.id == m.id } } }]) }
        return NSMenu(items: [ActionItem("Add Marker Here") { let m = Marker(name: "Marker \(self.s.project.markers.count + 1)", at: at); self.s.edit("Add Marker") { $0.markers.append(m); $0.markers.sort { $0.at < $1.at } }; if !SelfCheck.active { self.editMarker(m) } }, ActionItem("Add Tempo Change Here…") { if !Prefs.tempoLane { Prefs.tempoLane = true; self.refresh() }; self.addMark(at) }])
    }
    private func editMarker(_ m: Marker) { InlineEditor.open(in: self, markerR(m).insetBy(dx: -20, dy: 0), m.name) { n in if !n.isEmpty { self.s.edit("Rename Marker") { q in if let i = q.markers.firstIndex(where: { $0.id == m.id }) { q.markers[i].name = n } } } } }

    private func ruler(_ p: Project) {
        defer { tempoLane(p) }; let RH: CGFloat = 40; Draw.fill(CGRect(x: HW, y: 0, width: bounds.width - HW, height: RH), Theme.charcoal); if p.loopEnd > p.loopStart { Draw.fill(CGRect(x: max(HW, x(p.loopStart)), y: 0, width: max(0, x(p.loopEnd) - max(HW, x(p.loopStart))), height: 16), p.loopOn ? Theme.accent : Theme.slate) }
        for t in ticks() { Draw.fill(CGRect(x: t.x, y: t.major ? 22 : 33, width: 1, height: RH - (t.major ? 22 : 33)), Theme.dim.withAlphaComponent(t.major ? 0.8 : 0.4)); if t.major { let sec = t.t, f = spp / rate * 90 < 1 ? String(format: "%d:%06.3f", Int(sec) / 60, sec.truncatingRemainder(dividingBy: 60)) : sec >= 3600 ? String(format: "%d:%02d:%02d", Int(sec) / 3600, Int(sec) / 60 % 60, Int(sec) % 60) : String(format: "%d:%02d", Int(sec) / 60, Int(sec) % 60); Draw.text(f, CGRect(x: t.x + 4, y: 19, width: 80, height: 13), Theme.mono(9), Theme.dim) } }
        for m in p.markers { let r = markerR(m); if r.maxX > HW { Draw.fill(r, Theme.solo, 2); Draw.text(m.name, r.insetBy(dx: 4, dy: 0), Theme.font(9, .semibold), Theme.back) } }
    }
    private func markerR(_ m: Marker) -> CGRect { CGRect(x: x(m.at), y: 1, width: min(120, CGFloat(m.name.count) * 6 + 12), height: 14) }
    private func clip(_ c: Clip, _ r: Row, _ t: Strip, _ col: NSColor, sel: Bool) {
        let b = CGRect(x: x(c.start), y: r.y + 1, width: max(1, x(c.end) - x(c.start)), height: r.h - 2); guard b.maxX > HW, b.minX < bounds.width else { return }
        let vis = b.intersection(CGRect(x: HW - 6, y: 0, width: bounds.width - HW + 12, height: 1e5)); Draw.fill(vis, col.withAlphaComponent(sel ? 0.42 : 0.2), 3); wave(c.files.map(s.open(file:)), b, c.offset, pow(10, c.gain / 20), t.mute ? Theme.faint : sel ? .white : col.blended(withFraction: 0.25, of: .white)!)
        if r.h > 34 { Draw.text(c.name + (c.gain != 0 && gainR(c, r) == nil ? "  \(ClipGain.text(c.gain)) dB" : ""), CGRect(x: max(b.minX, HW) + 10, y: b.minY + 1, width: max(0, vis.width - 10), height: 12), Theme.font(9, .medium), Theme.text) }
        Theme.text.withAlphaComponent(0.7).setStroke(); let f = NSBezierPath(); if c.fadeIn > 0 { f.move(to: CGPoint(x: b.minX, y: b.maxY)); f.line(to: CGPoint(x: x(c.start + c.fadeIn), y: b.minY)) }; if c.fadeOut > 0 { f.move(to: CGPoint(x: x(c.end - c.fadeOut), y: b.minY)); f.line(to: CGPoint(x: b.maxX, y: b.maxY)) }; f.stroke(); Draw.stroke(vis, sel ? Theme.text : col.withAlphaComponent(0.7), 3)
        for out in [false, true] where s.selectedEdges.contains(ClipEdge(clip: c.id, out: out)) { let w = min(b.width / 2, max(16, CGFloat(Double(out ? c.fadeOut : c.fadeIn) / spp))), e = CGRect(x: out ? b.maxX - w : b.minX, y: b.minY, width: w, height: b.height).intersection(vis); if !e.isEmpty { Draw.fill(e, Theme.solo.withAlphaComponent(0.4)); Draw.fill(CGRect(x: out ? b.maxX - 3 : b.minX, y: b.minY, width: 3, height: b.height), Theme.solo) } }
        if t.autoView == nil, b.width > 24 { for h in [(c.fadeIn, x(c.start + c.fadeIn)), (c.fadeOut, x(c.end - c.fadeOut))] where sel || Double(h.0) / spp > 8 { Draw.fill(CGRect(x: min(max(h.1 - 3.5, b.minX), b.maxX - 7), y: b.minY, width: 7, height: 7), Theme.text, 1.5) } }
        if let g = gainR(c, r) { gainChip(c, g) }
    }
    /// The small clip gain fader at the left of each clip.
    private func gainR(_ c: Clip, _ r: Row) -> CGRect? { let a = max(x(c.start), HW), w = min(x(c.end), bounds.width) - a; return r.s.kind == .track && r.s.autoView == nil && r.h >= 42 && w > 96 ? CGRect(x: a + 8, y: r.y + r.h - 19, width: 56, height: 15) : nil }
    private func gainChip(_ c: Clip, _ g: CGRect) {
        Draw.fill(g, Theme.well.withAlphaComponent(0.85), 3); let k = g.maxY - 3.5 - ClipGain.position(c.gain) * (g.height - 7); Draw.fill(CGRect(x: g.minX + 6.5, y: g.minY + 2, width: 1, height: g.height - 4), Theme.dim); Draw.fill(CGRect(x: g.minX + 3, y: k - 1.5, width: 8, height: 3), c.gain == 0 ? Theme.text : Theme.solo, 1)
        Draw.text(ClipGain.text(c.gain) + " dB", CGRect(x: g.minX + 13, y: g.minY, width: g.width - 16, height: g.height), Theme.mono(8.5, .medium), c.gain == 0 ? Theme.dim : Theme.solo, .right)
    }
    /// The same fader while it is held, large enough to read.
    private func bigGain(_ c: Clip, _ g: CGRect) {
        let h: CGFloat = 190, b = CGRect(x: min(g.minX, bounds.width - 100), y: max(RH + 4, min(bounds.height - h - 16, g.midY - h / 2)), width: 92, height: h), lo = b.maxY - 14, tall: CGFloat = h - 56; Draw.fill(b, Theme.well, 7); Draw.stroke(b, Theme.accent, 7, 1.5)
        Draw.text(ClipGain.text(c.gain), CGRect(x: b.minX, y: b.minY + 6, width: b.width, height: 22), Theme.mono(19, .semibold), Theme.text, .center); Draw.text("dB", CGRect(x: b.minX, y: b.minY + 26, width: b.width, height: 11), Theme.font(9), Theme.dim, .center)
        for d in [36, 24, 12, 0, -12, -24, -36, -60] as [Float] { let y = lo - ClipGain.position(d) * tall; Draw.fill(CGRect(x: b.minX + 22, y: y, width: 20, height: 1), (d == 0 ? Theme.text : Theme.slate)); Draw.text(String(format: "%.0f", d), CGRect(x: b.minX + 54, y: y - 6, width: 28, height: 12), Theme.mono(9), Theme.dim, .right) }
        Draw.fill(CGRect(x: b.minX + 31, y: lo - tall, width: 2, height: tall), Theme.grey); Draw.fill(CGRect(x: b.minX + 16, y: lo - ClipGain.position(c.gain) * tall - 6, width: 32, height: 12), Theme.text, 3); Draw.fill(CGRect(x: b.minX + 16, y: lo - ClipGain.position(c.gain) * tall - 0.75, width: 32, height: 1.5), Theme.back)
    }
    private var held: UUID?, hint: (CGPoint, String)?, pop: NSPopover?
    private func wave(_ files: [Int32], _ b: CGRect, _ off: Int64, _ gain: Float, _ c: NSColor) {
        let a = max(b.minX.rounded(.down), HW), e = min(b.maxX, bounds.width), n = Int(e - a); guard n > 0, !files.isEmpty, let g = NSGraphicsContext.current?.cgContext else { return }; var mn = [Float](repeating: 0, count: n), mx = mn; let h = b.height / CGFloat(files.count); g.setFillColor(c.cgColor); var rects = [CGRect](); rects.reserveCapacity(n)
        for (i, f) in files.enumerated() where f >= 0 { tp_file_peaks(f, Double(off) + Double(a - b.minX) * spp, spp, &mn, &mx, Int32(n)); let mid = b.minY + h * (CGFloat(i) + 0.5), k = h / 2 - 1; rects.removeAll(keepingCapacity: true); for q in 0..<n { let hi = CGFloat(min(1, mx[q] * gain)) * k, lo = CGFloat(max(-1, mn[q] * gain)) * k; rects.append(CGRect(x: a + CGFloat(q), y: mid - hi, width: 1, height: max(0.6, hi - lo))) }; g.fill(rects) }
    }
    private func keyRects(_ r: Row) -> [CGRect] { (0..<4).map { CGRect(x: HW - 122 + CGFloat($0) * 24, y: r.y + (r.s.kind == .track ? min(8, (r.h - 17) / 2) : 5), width: 22, height: 17) } }
    private func volR(_ r: Row) -> CGRect? { r.s.kind == .track && r.h >= 50 ? CGRect(x: 14, y: r.y + 31, width: 118, height: 14) : nil }
    private func chipR(_ r: Row) -> CGRect? { r.h >= 50 ? CGRect(x: 136, y: r.y + 31, width: HW - 162, height: 14) : r.s.kind == .track ? nil : CGRect(x: HW - 122, y: r.y + 5, width: 46, height: 17) }
    private func indent(_ t: Strip) -> CGFloat { CGFloat(s.project.depth(t)) * 9 }
    private func header(_ r: Row) {
        let t = r.s, sel = s.selectedStrips.contains(t.id), col = Theme.strips[t.color % 8], ind = indent(t); Draw.fill(CGRect(x: ind, y: r.y, width: HW - 1 - ind, height: r.h), (t.kind == .track ? Theme.charcoal : t.kind == .dca ? Theme.grey.blended(withFraction: 0.35, of: Theme.back)! : Theme.indigo).blended(withFraction: sel ? 0.16 : 0, of: .white)!); Draw.fill(CGRect(x: ind, y: r.y, width: 4, height: r.h), col)
        let k = keyRects(r), nx = ind + (t.kind.isFolder ? 26 : 12); if t.kind.isFolder { Draw.symbol(t.collapsed ? "chevron.right" : "chevron.down", CGRect(x: ind + 8, y: r.y, width: 14, height: r.h), Theme.text, 9) }; Draw.text(t.name, CGRect(x: nx, y: k[0].minY, width: k[0].minX - nx - 4, height: 17), Theme.font(11, .semibold), Theme.text)
        if t.click == true { Draw.button("CLICK", k[0].union(k[1]), on: s.project.clicker.on, Theme.accent) } else if t.kind == .track { Draw.button("R", k[0], on: t.arm, Theme.rec); Draw.button("I", k[1], on: t.monitor, Theme.input) } else if r.h >= 50 { Draw.text(t.kind.label, CGRect(x: k[0].minX, y: k[0].minY, width: 46, height: 17), Theme.font(9, .bold), Theme.dim, .center) }; if t.kind != .master { Draw.button("S", k[2], on: t.solo, Theme.solo) }
        if let c = chipR(r) { let on = t.autos != nil || t.mode.writes; Draw.fill(c, t.mode.writes ? t.mode.color : Theme.well, 3); Draw.text(t.autoView.map(t.title) ?? (r.h >= 50 ? "Automation" : t.kind.label), c.insetBy(dx: 3, dy: 0), Theme.font(9, .medium), t.mode.writes ? Theme.back : on ? t.mode.color : Theme.dim, .center) }; Draw.button("M", k[3], on: t.mute, Theme.mute)
        if let v = volR(r) { Draw.fill(v, Theme.well, 3); Draw.fill(CGRect(x: v.minX, y: v.minY, width: v.width * Fader.position(t.fader), height: v.height), Theme.slate, 3); Draw.text(t.click == true ? "Click" : (s.virtualMode ? "To " : "In ") + { let i = s.virtualMode ? t.playback : t.input; return i[0] < 0 ? "-" : t.stereo ? "\(i[0] + 1)-\(i[1] + 1)" : "\(i[0] + 1)" }(), v.insetBy(dx: 6, dy: 0), Theme.font(9), Theme.text); Draw.text(Fader.text(t.fader) + " dB", v.insetBy(dx: 6, dy: 0), Theme.mono(9), Theme.text, .right) }
    }
    fileprivate func meterRects() -> [(UUID, CGRect)] { rows().filter { $0.y + $0.h > RH && $0.y < bounds.height && $0.s.kind.hasAudio }.map { ($0.s.id, CGRect(x: HW - 18, y: $0.y + 3, width: 12, height: $0.h - 6)) } }
    fileprivate var clipTop: CGFloat { RH }

    // MARK: Automation lanes

    private func ay(_ r: Row, _ v: Float) -> CGFloat { r.y + r.h - 6 - CGFloat(v) * (r.h - 12) }
    private func av(_ r: Row, _ y: CGFloat) -> Float { Float(max(0, min(1, (r.y + r.h - 6 - y) / (r.h - 12)))) }
    private var tip: (CGPoint, String)?
    private func curve(_ r: Row, _ t: AutoTarget) {
        guard let cur = r.s.value(t) else { return }; Draw.fill(CGRect(x: HW, y: r.y, width: bounds.width - HW, height: r.h), Theme.back.withAlphaComponent(0.5)); let p = r.s.lane(t) ?? [], st = r.s.steps(t), off = r.s.mode == .off, col = off ? Theme.faint : s.isWriting(r.s.id, t) ? Theme.rec : Theme.solo
        if t == .fader || t == .pan || { if case .send = t { return true }; return false }() { Draw.fill(CGRect(x: HW, y: ay(r, t == .pan ? 0.5 : 0.76), width: bounds.width - HW, height: 1), Theme.text.withAlphaComponent(0.14)) }
        let q = NSBezierPath(); q.lineWidth = 1.6; col.setStroke(); guard !p.isEmpty else { q.setLineDash([5, 4], count: 2, phase: 0); q.move(to: CGPoint(x: HW, y: ay(r, cur))); q.line(to: CGPoint(x: bounds.width, y: ay(r, cur))); q.stroke(); Draw.text("Click to add automation", CGRect(x: HW + 10, y: r.y + 3, width: 200, height: 12), Theme.font(9), Theme.dim); return }
        let a = time(HW), b = time(bounds.width); q.move(to: CGPoint(x: HW, y: ay(r, Curve.value(p, a, st)))); var last = Curve.value(p, a, st); for z in p where z.at > a && z.at < b { if st { q.line(to: CGPoint(x: x(z.at), y: ay(r, last))) }; q.line(to: CGPoint(x: x(z.at), y: ay(r, z.v))); last = z.v }; q.line(to: CGPoint(x: bounds.width, y: ay(r, Curve.value(p, b, st)))); q.stroke()
        var px: CGFloat = -99; for z in p where z.at >= a && z.at <= b { let c = x(z.at); if c - px < 5 { continue }; px = c; Draw.fill(CGRect(x: c - 3, y: ay(r, z.v) - 3, width: 6, height: 6), col, 3) }
        if let h = s.selectedAuto, h.lanes[r.s.id] == t { let l = max(HW, x(h.from)), z = h.to == .max ? bounds.width : min(bounds.width, x(h.to)); if z > l { Draw.fill(CGRect(x: l, y: r.y, width: z - l, height: r.h), Theme.accent.withAlphaComponent(0.28)); for q in p where q.at >= max(a, h.from) && q.at <= min(b, h.to) { Draw.fill(CGRect(x: x(q.at) - 3.5, y: ay(r, q.v) - 3.5, width: 7, height: 7), Theme.text, 3.5) } } }
        if let (o, m) = tip, o.y >= r.y - 20, o.y < r.y + r.h { let w = CGFloat(m.count) * 6 + 12, b = CGRect(x: min(o.x + 10, bounds.width - w - 4), y: max(r.y + 1, o.y - 18), width: w, height: 15); Draw.fill(b, Theme.text, 3); Draw.text(m, b, Theme.mono(9, .medium), Theme.back, .center) }
    }
    /// Click adds a point, dragging a point moves it, dragging anywhere else highlights, Option-click removes one, Command-drag draws freehand. Shift always highlights.
    private func curveDown(_ r: Row, _ t: AutoTarget, _ p: CGPoint, _ e: NSEvent) {
        s.selectedAuto = nil; s.selectedClips = []; s.selectedEdges = []; guard r.s.canAutomate(t) else { return }; let id = r.s.id, st = r.s.steps(t), pts = r.s.lane(t) ?? [], near = pts.indices.min { hypot(x(pts[$0].at) - p.x, ay(r, pts[$0].v) - p.y) < hypot(x(pts[$1].at) - p.x, ay(r, pts[$1].v) - p.y) }.flatMap { hypot(x(pts[$0].at) - p.x, st ? 0 : ay(r, pts[$0].v) - p.y) < 8 ? $0 : nil }
        let snap = { [unowned self] (y: CGFloat) -> Float in let v = av(r, y); if st { if case .param(let k, let i) = t, let q = r.s.inserts[k].flatMap({ PluginSpec.byID[$0.uid]?.params[i] }), q.isChoice { return Float(q.norm(q.value(CGFloat(v)).rounded())) }; return v > 0.5 ? 1 : 0 }; for z in [t == .pan ? 0.5 : 0.76] as [Float] where abs(ay(r, z) - y) < 3 { if t == .pan || t == .fader { return z } }; return v }
        if e.modifierFlags.contains(.option) { if let n = near { s.edit("Delete Point") { q in var a = pts; a.remove(at: n); q[id]?.setLane(t, a) } }; return }
        let show = { [unowned self] (q: CGPoint, v: Float) in tip = (CGPoint(x: q.x, y: ay(r, v)), r.s.text(t, v)) }; up = { [unowned self] in tip = nil; needsDisplay = true }
        if e.modifierFlags.contains(.command) {
            s.begin("Draw Automation"); var drawn = [AutoPoint(time(p.x), snap(p.y))], last = p
            drag = { [unowned self] q, _ in let step: CGFloat = q.x >= last.x ? 2 : -2; for c in stride(from: last.x, through: q.x, by: step) { let w = abs(q.x - last.x) < 1 ? 1 : (c - last.x) / (q.x - last.x); let z = AutoPoint(time(c), snap(last.y + (q.y - last.y) * w)); let end = time(last.x); drawn.removeAll { $0.at == z.at || ($0.at > z.at && $0.at < end) }; drawn.append(z) }; drawn.sort { $0.at < $1.at }; last = q; show(q, snap(q.y))
                let keep = pts.filter { $0.at < drawn[0].at } + Curve.thin(drawn) + pts.filter { $0.at > drawn.last!.at }; s.update { $0[id]?.setLane(t, keep) } }; return
        }
        if near == nil || e.modifierFlags.contains(.shift) {
            var moved = false; drag = { [unowned self] q, _ in if hypot(q.x - p.x, q.y - p.y) > 4 { moved = true }; guard moved else { return }; let top = min(p.y, q.y), low = max(p.y, q.y); s.selectedAuto = .init(lanes: Dictionary(uniqueKeysWithValues: rows().filter { $0.y <= low && $0.y + $0.h > top }.compactMap { z in z.s.autoView.map { (z.s.id, $0) } }), from: time(min(p.x, q.x)), to: time(max(p.x, q.x))) }
            up = { [unowned self] in if !moved, near == nil { addPoint(r, t, pts, p, snap(p.y)) } }; return
        }
        s.begin("Move Point"); var base = pts; let n = near!
        let lo = n > 0 ? base[n - 1].at + 1 : 0, hi = n + 1 < base.count ? base[n + 1].at - 1 : Int64.max, o = CGPoint(x: x(base[n].at), y: ay(r, base[n].v))
        drag = { [unowned self] q, _ in base[n] = AutoPoint(max(lo, min(hi, time(o.x + q.x - p.x))), snap(o.y + q.y - p.y)); s.update { $0[id]?.setLane(t, base) }; show(CGPoint(x: x(base[n].at), y: 0), base[n].v) }
    }

    private func addPoint(_ r: Row, _ t: AutoTarget, _ pts: [AutoPoint], _ p: CGPoint, _ v: Float) {
        let at = time(p.x); var a = pts, n = a.firstIndex { $0.at >= at } ?? a.count; if n < a.count, a[n].at == at { a[n].v = v } else { if r.s.steps(t), a.isEmpty, at > 0 { a.append(AutoPoint(0, r.s.value(t) ?? 0)); n = 1 }; a.insert(AutoPoint(at, v), at: n) }; s.edit("Add Point") { $0[r.s.id]?.setLane(t, a) }
    }

    // MARK: Mouse

    private enum Part { case body, left, right, fadeIn, fadeOut }
    private func clipAt(_ p: CGPoint) -> (Row, Clip, Part)? {
        guard p.x >= HW, p.y > RH, let r = rows().first(where: { p.y >= $0.y && p.y < $0.y + $0.h }), let c = r.s.clips.last(where: { x($0.start) <= p.x && x($0.end) >= p.x }) ?? r.s.clips.last(where: { x($0.start) - 2 <= p.x && x($0.end) + 2 >= p.x }) else { return nil }
        let a = x(c.start), b = x(c.end), top = p.y < r.y + 14, wide = b - a > 24; if top, wide, abs(p.x - x(c.start + c.fadeIn)) < 7 { return (r, c, .fadeIn) }; if top, wide, abs(p.x - x(c.end - c.fadeOut)) < 7 { return (r, c, .fadeOut) }; return (r, c, wide && p.x - a < 6 ? .left : wide && b - p.x < 6 ? .right : .body)
    }
    private func gainAt(_ p: CGPoint) -> Clip? { guard p.x >= HW, p.y > RH, let r = rows().first(where: { p.y >= $0.y && p.y < $0.y + $0.h }) else { return nil }; return r.s.clips.last { gainR($0, r)?.contains(p) == true } }
    override func mouseMoved(with e: NSEvent) { if gainAt(convert(e.locationInWindow, from: nil)) != nil { return NSCursor.resizeUpDown.set() }; switch clipAt(convert(e.locationInWindow, from: nil))?.2 { case .left, .right: NSCursor.resizeLeftRight.set(); case .fadeIn, .fadeOut: NSCursor.crosshair.set(); case .body: NSCursor.openHand.set(); default: NSCursor.arrow.set() } }
    override func updateTrackingAreas() { super.updateTrackingAreas(); trackingAreas.forEach(removeTrackingArea); addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseMoved, .activeInKeyWindow, .inVisibleRect], owner: self)) }
    override func acceptsFirstMouse(for e: NSEvent?) -> Bool { SelfCheck.active }
    override func mouseDown(with e: NSEvent) {
        window?.makeFirstResponder(self); let p = convert(e.locationInWindow, from: nil), m = e.modifierFlags; drag = nil; up = nil
        if linkR.contains(p) { Prefs.linkClips.toggle(); needsDisplay = true; return }
        if p.y < RH { if p.x > HW { rulerDown(p, e) }; return }; if p.x < HW { return headerDown(p, e) }; if s.recording { return }
        if let r = rows().first(where: { p.y >= $0.y && p.y < $0.y + $0.h }), let t = r.s.autoView { return curveDown(r, t, p, e) }
        if let c = gainAt(p) { return gainDown(c, p, e) }; let ends = m.contains(.shift) ? s.selectedEdges : []; s.selectedEdges = []; s.selectedAuto = nil
        guard let (_, c, part) = clipAt(p), !m.contains(.option) else {   // Option starts a highlight on top of a clip
            if !m.contains(.shift) { s.selectedClips = [] }; let keep = s.selectedClips; var moved = false
            // Only what is showing gets picked: clips on tracks showing audio. Off a track, a drag that reaches automation highlights that instead.
            let onAudio = rows().first { p.y >= $0.y && p.y < $0.y + $0.h }?.s.kind == .track
            drag = { [unowned self] q, _ in if hypot(q.x - p.x, q.y - p.y) > 4 { moved = true }; guard moved else { return }; let b = CGRect(x: min(p.x, q.x), y: min(p.y, q.y), width: abs(q.x - p.x), height: abs(q.y - p.y)); marquee = b
                let hit = rows().filter { $0.y < b.maxY && $0.y + $0.h > b.minY }, lanes = hit.compactMap { z in z.s.autoView.map { (z.s.id, $0) } }
                if !onAudio, !lanes.isEmpty { s.selectedClips = []; s.selectedEdges = []; s.selectedAuto = .init(lanes: Dictionary(uniqueKeysWithValues: lanes), from: time(b.minX), to: time(b.maxX)); needsDisplay = true; return }
                s.selectedAuto = nil; var ids = keep, eds = ends; for r in hit where r.s.autoView == nil { for c in r.s.clips where x(c.start) < b.maxX && x(c.end) > b.minX { ids.insert(c.id); let i = x(c.start) >= b.minX, o = x(c.end) <= b.maxX; if i != o { eds.insert(ClipEdge(clip: c.id, out: o)) } } }; s.selectedClips = ids; s.selectedEdges = eds; needsDisplay = true }
            up = { [unowned self] in marquee = nil; if !moved { s.locate(time(p.x)) }; needsDisplay = true }; return
        }
        let group = s.linked(c); if m.contains(.shift) || m.contains(.command) { s.selectedClips = s.selectedClips.contains(c.id) ? s.selectedClips.subtracting(group) : s.selectedClips.union(group) } else if !s.selectedClips.contains(c.id) { s.selectedClips = group }
        if e.clickCount == 2, !m.contains(.shift), !m.contains(.command) { return openClipPanel(c.id) }; let ids = s.selectedClips, orig = Dictionary(uniqueKeysWithValues: s.project.strips.flatMap(\.clips).filter { ids.contains($0.id) }.map { ($0.id, $0) }), minStart = orig.values.map(\.start).min() ?? 0, len = Dictionary(uniqueKeysWithValues: orig.values.map { ($0.id, tp_file_frames(s.open(file: $0.files[0]))) }); var moved = false
        s.begin(["Move Clip", "Trim Clip", "Trim Clip", "Fade", "Fade"][[Part.body, .left, .right, .fadeIn, .fadeOut].firstIndex(of: part)!])
        drag = { [unowned self] q, _ in if abs(q.x - p.x) > 3 { moved = true }; guard moved else { return }; let d = Int64(Double(q.x - p.x) * spp)
            s.update { pr in for i in pr.strips.indices { for k in pr.strips[i].clips.indices { guard let o = orig[pr.strips[i].clips[k].id] else { continue }; var n = o; let total = len[o.id] ?? o.length
                switch part { case .body: n.start = o.start + max(d, -minStart)
                case .left: let v = max(-o.offset, -o.start, min(d, o.length - 256)); n.start += v; n.offset += v; n.length -= v; n.fadeIn = min(n.fadeIn, n.length); n.lead = nil
                case .right: n.length = max(256, min(o.length + d, total - o.offset)); n.fadeOut = min(n.fadeOut, n.length)
                case .fadeIn: n.fadeIn = max(0, min(o.fadeIn + d, o.length - o.fadeOut)); case .fadeOut: n.fadeOut = max(0, min(o.fadeOut - d, o.length - o.fadeIn)) }; pr.strips[i].clips[k] = n } } }
            if part == .fadeIn || part == .fadeOut, let n = s.clip(c.id) { hint = (CGPoint(x: part == .fadeIn ? x(n.start + n.fadeIn) : x(n.end - n.fadeOut), y: p.y), ClipTime.text(part == .fadeIn ? n.fadeIn : n.fadeOut, rate)); needsDisplay = true } }
        up = { [unowned self] in hint = nil; needsDisplay = true; guard !moved else { return }; let a = p.x - x(c.start), b = x(c.end) - p.x
            if a + b > 40, min(a, b) < 14 || part != .body { let out = b < a, new = Set(s.linked(c).filter(s.selectedClips.contains).map { ClipEdge(clip: $0, out: out) }); s.selectedEdges = ends.union(new) } else { s.locate(time(p.x)) } }
    }
    /// Drag up or down: 0.1 dB a point, or 0.1 dB every five points with Command. Shift moves every selected clip.
    private func gainDown(_ c: Clip, _ p: CGPoint, _ e: NSEvent) {
        let ids = e.modifierFlags.contains(.shift) && s.selectedClips.contains(c.id) ? s.selectedClips : [c.id]; let set = { [unowned self] (f: (Clip) -> Float) in s.update { q in for i in q.strips.indices { for k in q.strips[i].clips.indices where ids.contains(q.strips[i].clips[k].id) { q.strips[i].clips[k].gain = ClipGain.clean(f(q.strips[i].clips[k])) } } } }
        s.begin("Clip Gain"); held = c.id; needsDisplay = true; up = { [unowned self] in held = nil; needsDisplay = true }; if e.clickCount == 2 { set { _ in 0 }; return }
        let was = Dictionary(uniqueKeysWithValues: s.project.strips.flatMap(\.clips).filter { ids.contains($0.id) }.map { ($0.id, $0.gain) }); var d: Float = 0, last = p.y
        drag = { q, e in d += Float(last - q.y) * (e.modifierFlags.contains(.command) ? 0.02 : 0.1); last = q.y; set { (was[$0.id] ?? 0) + d } }
    }
    /// Where a clip and its gain fader are drawn.
    func place(_ id: UUID) -> (clip: CGRect, gain: CGRect?)? { for r in rows() { if let c = r.s.clips.first(where: { $0.id == id }) { return (CGRect(x: x(c.start), y: r.y, width: x(c.end) - x(c.start), height: r.h), gainR(c, r)) } }; return nil }
    /// Fades and gain for a clip, beside it.
    func openClipPanel(_ id: UUID? = nil) {
        guard let id = id ?? s.selectedEdges.first?.clip ?? rows().flatMap(\.s.clips).first(where: { s.selectedClips.contains($0.id) })?.id, let r = rows().first(where: { $0.s.clips.contains { $0.id == id } }), let c = s.clip(id) else { return NSSound.beep() }
        pop?.close(); let v = NSPopover(); v.behavior = .transient; v.contentViewController = NSHostingController(rootView: ClipPanel(id: id, watch: ClipPanel.Watch())); pop = v; if SelfCheck.active { return }
        let box = CGRect(x: x(c.start), y: r.y, width: x(c.end) - x(c.start), height: r.h).intersection(CGRect(x: HW, y: RH, width: bounds.width - HW, height: bounds.height - RH)); v.show(relativeTo: box.isEmpty ? CGRect(x: bounds.midX, y: bounds.midY, width: 1, height: 1) : box, of: self, preferredEdge: .maxY)
    }
    private func rulerDown(_ p: CGPoint, _ e: NSEvent) {
        if p.y >= 40 { return tempoDown(p, e) }
        if let m = s.project.markers.last(where: { markerR($0).contains(p) }) { if e.clickCount == 2 { editMarker(m) } else if e.modifierFlags.contains(.option) { s.edit("Delete Marker") { $0.markers.removeAll { $0.id == m.id } } } else {
            var moved = false; s.begin("Move Marker"); drag = { [unowned self] q, _ in if abs(q.x - p.x) > 3 { moved = true }; if moved { let a = max(0, m.at + Int64(Double(q.x - p.x) * spp)); s.update { $0.moveMarker(m.id, a) } } }; up = { [unowned self] in if !moved { s.locate(m.at) } } }; return }
        if p.y < 17 { let a = time(p.x); if e.clickCount == 2 { return s.edit("Loop") { $0.loopOn.toggle() } }; s.begin("Loop Range"); drag = { [unowned self] q, _ in let b = time(q.x); if abs(q.x - p.x) > 3 { s.update { $0.loopStart = min(a, b); $0.loopEnd = max(a, b); $0.loopOn = true } } }; return }
        s.locate(time(p.x)); if !s.playing { drag = { [unowned self] q, _ in s.locate(time(q.x)) } }
    }
    private func headerDown(_ p: CGPoint, _ e: NSEvent) {
        guard let r = rows().first(where: { p.y >= $0.y && p.y < $0.y + $0.h }) else { s.selectedStrips = []; return }; let t = r.s, id = t.id, m = e.modifierFlags
        if t.click == true, keyRects(r)[0].union(keyRects(r)[1]).contains(p) { return ClickWindow.shared.open() }
        for (k, q) in keyRects(r).enumerated() where q.contains(p) { switch k { case 0 where t.kind == .track: if !s.recording { s.toggle(\.arm, id, m, "Record Arm") }; case 1 where t.kind == .track: s.toggle(\.monitor, id, m, "Input Monitor"); case 2 where t.kind != .master: if m.contains(.command) { s.edit("Clear Solos") { q in for i in q.strips.indices { q.strips[i].solo = false } } } else { s.toggle(\.solo, id, m, "Solo") }; case 3: s.toggle(\.mute, id, m, "Mute"); default: break }; return }
        if t.kind.isFolder, p.x < indent(t) + 24 { return s.edit("Fold") { $0[id]?.collapsed.toggle() } }
        if let c = chipR(r), c.contains(p) { return AutoMenu.lane(t).pop(self, c) }
        if let v = volR(r), v.contains(p) { if p.x < v.minX + 42, t.click != true { return StripMenus.inputs(t, playback: s.virtualMode).pop(self, v) }; if e.clickCount == 2 { return s.edit("Fader") { $0[id]?.fader = 0 } }; let b = Fader.position(t.fader); s.begin("Fader"); drag = { [unowned self] q, _ in s.update { $0[id]?.fader = Fader.db(max(0, min(1, b + (q.x - p.x) / v.width))) } }; return }
        if m.contains(.command) { s.selectedStrips.formSymmetricDifference([id]) } else if m.contains(.shift), let a = s.project.visible.firstIndex(where: { s.selectedStrips.contains($0.id) }), let b = s.project.visible.firstIndex(where: { $0.id == id }) { s.selectedStrips = Set(s.project.visible[min(a, b)...max(a, b)].map(\.id)) } else if !s.selectedStrips.contains(id) { s.selectedStrips = [id] }
        if e.clickCount == 2 { return editName(r) }; var drop: (() -> Void)?; let one = s.selectedStrips.count > 1 && !m.contains(.command) && !m.contains(.shift)
        drag = { [unowned self] q, _ in guard abs(q.y - p.y) > 6 || dropRow != nil else { return }; if q.y < RH + 16 { y0 -= 8 } else if q.y > bounds.height - 24 { y0 += 8 }; let rs = rows(), ids = s.selectedStrips
            if let f = rs.first(where: { q.y >= $0.y && q.y < $0.y + $0.h }), f.s.kind.isFolder, !ids.contains(f.s.id), abs(q.y - f.y - f.h / 2) < f.h / 4 { dropRow = f.y + f.h / 2; drop = { [unowned self] in s.edit("Move to Folder") { p in for i in ids where !p.descendants(of: i).contains(f.s.id) { p[i]?.parent = f.s.id }; p.normaliseOrder() } } }
            else { let i = rs.firstIndex { q.y < $0.y + $0.h / 2 }, a = i.map { rs[$0].s }; dropRow = i.map { rs[$0].y } ?? rs.last.map { $0.y + $0.h } ; let anchor = a?.id ?? s.project.strips.first { $0.parent == nil && ($0.kind == .aux || $0.kind == .master) }?.id; drop = { [unowned self] in s.move(ids, before: anchor, parent: a?.parent) } }; refresh() }
        up = { [unowned self] in if dropRow != nil { dropRow = nil; drop?() } else if one { s.selectedStrips = [id] }; needsDisplay = true }
    }
    private func editName(_ r: Row) { InlineEditor.open(in: self, CGRect(x: indent(r.s) + 12, y: r.y + 6, width: 110, height: 18), r.s.name) { n in if !n.isEmpty { self.s.edit("Rename") { $0[r.s.id]?.name = n } } } }
    @objc private func rename(_ n: Notification) { guard window != nil, !isHiddenOrHasHiddenAncestor, let id = n.object as? UUID, let r = rows().first(where: { $0.s.id == id }) else { return }; editName(r) }
    override func mouseDragged(with e: NSEvent) { drag?(convert(e.locationInWindow, from: nil), e) }
    override func mouseUp(with e: NSEvent) { let u = up; drag = nil; up = nil; s.end(); u?() }
    override func rightMouseDown(with e: NSEvent) {
        let p = convert(e.locationInWindow, from: nil); if p.x < HW { if let r = rows().first(where: { p.y >= $0.y && p.y < $0.y + $0.h }) { if !s.selectedStrips.contains(r.s.id) { s.selectedStrips = [r.s.id] }; StripMenus.strip(r.s).pop(self, CGRect(origin: p, size: .zero)) }; return }
        if p.y < RH { return rulerMenu(p).pop(self, CGRect(origin: p, size: .zero)) }
        if let r = rows().first(where: { p.y >= $0.y && p.y < $0.y + $0.h }), let t = r.s.autoView { return AutoMenu.points(r.s, t).pop(self, CGRect(origin: p, size: .zero)) }
        guard !s.recording, let (_, c, _) = clipAt(p) else { return }; if !s.selectedClips.contains(c.id) { s.selectedClips = s.linked(c) }; let r = Int64(rate)
        NSMenu(items: [ActionItem("Fix Drum Timing…") { DrumFix.shared.open() }, ActionItem("Split at Playhead") { self.s.split() }, ActionItem("Duplicate") { self.s.duplicateClips() }, ActionItem("Separate into Stems…") { StemsWindow.open([c]) }, ActionItem("Fades and Clip Gain…") { self.openClipPanel(c.id) }, .sub("Clip Gain", [ActionItem("Set Exact Gain…") { self.openClipPanel(c.id) }, .separator()] + [1, 0.5, 0.1, -0.1, -0.5, -1].map { (d: Float) in ActionItem(String(format: "%@ by %.1f dB", d > 0 ? "Raise" : "Lower", abs(d))) { self.s.editClips("Clip Gain") { $0.gain = ClipGain.clean($0.gain + d) } } } + [.separator()] + [12, 6, 3, 0, -3, -6, -12].map { d in ActionItem(d == 0 ? "0 dB" : String(format: "%+d dB", d), on: c.gain == Float(d)) { self.s.editClips("Clip Gain") { $0.gain = Float(d) } } }), ActionItem("Fade In and Out (1 s)") { self.s.editClips("Fades") { $0.fadeIn = min(r, $0.length / 2); $0.fadeOut = $0.fadeIn } }, ActionItem("Remove Fades") { self.s.editClips("Fades") { $0.fadeIn = 0; $0.fadeOut = 0 } }, .separator(), ActionItem("Loop Selection") { let v = self.s.project.strips.flatMap(\.clips).filter { self.s.selectedClips.contains($0.id) }; self.s.edit("Loop Range") { $0.loopStart = v.map(\.start).min() ?? 0; $0.loopEnd = v.map(\.end).max() ?? 0; $0.loopOn = true } }, .separator(), ActionItem("Delete") { self.s.deleteClips() }]).pop(self, CGRect(origin: p, size: .zero))
    }
}
final class EditMeters: NSView {
    weak var edit: EditView?; override var isFlipped: Bool { true }; override func hitTest(_ p: NSPoint) -> NSView? { nil }
    override init(frame: CGRect) { super.init(frame: frame); wantsLayer = true }; required init?(coder: NSCoder) { fatalError() }
    override func draw(_ d: CGRect) { guard let edit else { return }; CGRect(x: 0, y: edit.clipTop, width: bounds.width, height: bounds.height).clip(); for (id, r) in edit.meterRects() { let l = Meters.shared.level[id] ?? (-99, -99), h = Meters.shared.hold[id] ?? (-99, -99); Draw.meter(CGRect(x: r.minX, y: r.minY, width: 5, height: r.height), l.0, hold: h.0); Draw.meter(CGRect(x: r.minX + 7, y: r.minY, width: 5, height: r.height), l.1, hold: h.1) } }
}
