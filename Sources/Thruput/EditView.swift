import AppKit
import TPEngine

/// Track headers on the left, clips and waveforms on a timeline.
final class EditView: NSView {
    override var isFlipped: Bool { true }; override var acceptsFirstResponder: Bool { true }
    private let HW: CGFloat = 236, RH: CGFloat = 40, FH: CGFloat = 26
    private var t0: Double = 0, spp: Double = 2000, y0: CGFloat = 0
    private var laneH: CGFloat { get { CGFloat(UserDefaults.standard.object(forKey: "laneH") as? Double ?? 58) } set { UserDefaults.standard.set(Double(max(24, min(260, newValue))), forKey: "laneH") } }
    private let head = NSView(), bar = NSScroller(), vbar = NSScroller(), meters = EditMeters(); private var drag: ((CGPoint, NSEvent) -> Void)?, up: (() -> Void)?, marquee: CGRect?, dropRow: CGFloat?, frame_ = 0
    private var s: Session { .shared }; private var rate: Double { s.project.rate }

    override init(frame: CGRect) {
        super.init(frame: frame); wantsLayer = true; head.wantsLayer = true; head.layer!.backgroundColor = Theme.text.cgColor; meters.edit = self; [meters, head, bar, vbar].forEach(addSubview)
        for b in [bar, vbar] { b.scrollerStyle = .overlay; b.controlSize = .small; b.target = self; b.isEnabled = true }; bar.action = #selector(hs); vbar.action = #selector(vs)
        for n in [Notification.Name.session, .selection, .transport] { NotificationCenter.default.addObserver(self, selector: #selector(refresh), name: n, object: nil) }; NotificationCenter.default.addObserver(self, selector: #selector(rename(_:)), name: .rename, object: nil)
    }
    required init?(coder: NSCoder) { fatalError() }

    struct Row { let s: Strip, y: CGFloat, h: CGFloat }
    func rows() -> [Row] { var y = RH - y0, o: [Row] = []; for t in s.project.visible where t.kind == .track || t.kind.isFolder { let h = t.kind == .track ? laneH : FH; o.append(Row(s: t, y: y, h: h)); y += h + 1 }; return o }
    private var contentH: CGFloat { rows().last.map { $0.y + $0.h + y0 } ?? RH }
    private func x(_ f: Int64) -> CGFloat { HW + CGFloat((Double(f) - t0) / spp) }
    private func time(_ x: CGFloat) -> Int64 { max(0, Int64(t0 + Double(x - HW) * spp)) }
    private var span: Double { max(Double(s.project.end), Double(s.position), rate * 60) * 1.1 + rate * 10 }

    override func layout() { super.layout(); meters.frame = bounds; bar.frame = CGRect(x: HW, y: bounds.height - 12, width: bounds.width - HW, height: 12); vbar.frame = CGRect(x: bounds.width - 12, y: RH, width: 12, height: bounds.height - RH - 12); refresh() }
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
        meters.needsDisplay = true; placeHead(); guard s.playing else { return }; let p = x(s.position)
        if Prefs.follow, drag == nil, p > bounds.width - 30 || p < HW { t0 = Double(s.position) - Double(bounds.width - HW) * spp * 0.05; refresh() }; frame_ += 1; if s.recording, frame_ % 4 == 0 { needsDisplay = true }
    }
    private func placeHead() { let p = x(s.position); head.isHidden = p < HW; head.frame = CGRect(x: p.rounded(), y: 16, width: 1, height: bounds.height - 28); head.layer?.backgroundColor = (s.recording ? Theme.rec : Theme.text).cgColor }

    // MARK: Drawing

    override func draw(_ d: CGRect) {
        Draw.fill(bounds, Theme.back); let rs = rows(), p = s.project, live = s.liveTakes()
        NSGraphicsContext.saveGraphicsState(); CGRect(x: HW, y: RH, width: bounds.width - HW, height: bounds.height - RH).clip()
        for r in rs where r.y + r.h > RH && r.y < bounds.height { Draw.fill(CGRect(x: HW, y: r.y, width: bounds.width - HW, height: r.h), r.s.kind == .track ? Theme.panel.withAlphaComponent(s.selectedStrips.contains(r.s.id) ? 1 : 0.6) : Theme.indigo.withAlphaComponent(0.6)) }
        for t in ticks() where t.major { Draw.fill(CGRect(x: t.x, y: RH, width: 1, height: bounds.height), Theme.slate.withAlphaComponent(0.28)) }
        for r in rs where r.s.kind == .track && r.y + r.h > RH && r.y < bounds.height {
            for c in r.s.clips { clip(c, r, r.s, Theme.strips[r.s.color % 8], sel: s.selectedClips.contains(c.id)) }
            if let t = live[r.s.id], t.start >= 0 { let a = x(t.start), b = x(t.start + t.length), box = CGRect(x: a, y: r.y + 1, width: b - a, height: r.h - 2); Draw.fill(box, Theme.rec.withAlphaComponent(0.22), 3); wave([t.file.0, t.file.1].filter { $0 >= 0 }, box, 0, 1, Theme.rec) }
        }
        if p.loopEnd > p.loopStart, p.loopOn { Draw.fill(CGRect(x: x(p.loopStart), y: RH, width: x(p.loopEnd) - x(p.loopStart), height: bounds.height), Theme.accent.withAlphaComponent(0.07)) }
        for m in p.markers { Draw.fill(CGRect(x: x(m.at), y: RH, width: 1, height: bounds.height), Theme.solo.withAlphaComponent(0.45)) }
        if let m = marquee { Draw.fill(m, Theme.accent.withAlphaComponent(0.15)); Draw.stroke(m, Theme.accent) }
        if p.end == 0, live.isEmpty, !rs.isEmpty { Draw.text("Arm tracks and record, or drop audio files here.", CGRect(x: HW, y: bounds.midY, width: bounds.width - HW, height: 20), Theme.font(13), Theme.dim, .center) }
        NSGraphicsContext.restoreGraphicsState(); ruler(p)
        NSGraphicsContext.saveGraphicsState(); CGRect(x: 0, y: RH, width: HW, height: bounds.height - RH).clip(); Draw.fill(CGRect(x: 0, y: RH, width: HW, height: bounds.height), Theme.back); for r in rs where r.y + r.h > RH && r.y < bounds.height { header(r) }; if let y = dropRow { Draw.fill(CGRect(x: 0, y: y - 1.5, width: HW, height: 3), Theme.accent) }; NSGraphicsContext.restoreGraphicsState()
        Draw.fill(CGRect(x: 0, y: 0, width: HW, height: RH), Theme.charcoal); Draw.text("\(p.trackCount) tracks", CGRect(x: 12, y: 0, width: 120, height: RH), Theme.font(11), Theme.dim); Draw.button("Link clips", linkR, on: Prefs.linkClips, Theme.accent); Draw.fill(CGRect(x: HW - 1, y: 0, width: 1, height: bounds.height), Theme.line)
    }
    private var linkR: CGRect { CGRect(x: HW - 84, y: 11, width: 74, height: 18) }
    private func ticks() -> [(x: CGFloat, t: Double, major: Bool)] { let steps = [0.001, 0.005, 0.01, 0.05, 0.1, 0.5, 1, 5, 10, 30, 60, 300, 600, 1800, 3600], want = 90 * spp / rate, st = steps.first { $0 >= want } ?? 7200, sub = st / 5; var o: [(CGFloat, Double, Bool)] = [], i = (t0 / rate / sub).rounded(.down); while true { let t = i * sub, px = HW + CGFloat((t * rate - t0) / spp); if px > bounds.width { break }; if px >= HW { o.append((px, t, Int(i) % 5 == 0)) }; i += 1 }; return o }
    private func ruler(_ p: Project) {
        Draw.fill(CGRect(x: HW, y: 0, width: bounds.width - HW, height: RH), Theme.charcoal); if p.loopEnd > p.loopStart { Draw.fill(CGRect(x: max(HW, x(p.loopStart)), y: 0, width: max(0, x(p.loopEnd) - max(HW, x(p.loopStart))), height: 16), p.loopOn ? Theme.accent : Theme.slate) }
        for t in ticks() { Draw.fill(CGRect(x: t.x, y: t.major ? 22 : 33, width: 1, height: RH - (t.major ? 22 : 33)), Theme.dim.withAlphaComponent(t.major ? 0.8 : 0.4)); if t.major { let sec = t.t, f = spp / rate * 90 < 1 ? String(format: "%d:%06.3f", Int(sec) / 60, sec.truncatingRemainder(dividingBy: 60)) : sec >= 3600 ? String(format: "%d:%02d:%02d", Int(sec) / 3600, Int(sec) / 60 % 60, Int(sec) % 60) : String(format: "%d:%02d", Int(sec) / 60, Int(sec) % 60); Draw.text(f, CGRect(x: t.x + 4, y: 19, width: 80, height: 13), Theme.mono(9), Theme.dim) } }
        for m in p.markers { let r = markerR(m); if r.maxX > HW { Draw.fill(r, Theme.solo, 2); Draw.text(m.name, r.insetBy(dx: 4, dy: 0), Theme.font(9, .semibold), Theme.back) } }
    }
    private func markerR(_ m: Marker) -> CGRect { CGRect(x: x(m.at), y: 1, width: min(120, CGFloat(m.name.count) * 6 + 12), height: 14) }
    private func clip(_ c: Clip, _ r: Row, _ t: Strip, _ col: NSColor, sel: Bool) {
        let b = CGRect(x: x(c.start), y: r.y + 1, width: max(1, x(c.end) - x(c.start)), height: r.h - 2); guard b.maxX > HW, b.minX < bounds.width else { return }
        let vis = b.intersection(CGRect(x: HW - 6, y: 0, width: bounds.width - HW + 12, height: 1e5)); Draw.fill(vis, col.withAlphaComponent(sel ? 0.42 : 0.2), 3); wave(c.files.map(s.open(file:)), b, c.offset, pow(10, c.gain / 20), t.mute ? Theme.faint : sel ? .white : col.blended(withFraction: 0.25, of: .white)!)
        if r.h > 34 { Draw.text(c.name + (c.gain != 0 ? String(format: "  %+.1f dB", c.gain) : ""), CGRect(x: max(b.minX, HW) + 5, y: b.minY + 1, width: max(0, vis.width - 10), height: 12), Theme.font(9, .medium), Theme.text) }
        Theme.text.withAlphaComponent(0.7).setStroke(); let f = NSBezierPath(); if c.fadeIn > 0 { f.move(to: CGPoint(x: b.minX, y: b.maxY)); f.line(to: CGPoint(x: x(c.start + c.fadeIn), y: b.minY)) }; if c.fadeOut > 0 { f.move(to: CGPoint(x: x(c.end - c.fadeOut), y: b.minY)); f.line(to: CGPoint(x: b.maxX, y: b.maxY)) }; f.stroke(); Draw.stroke(vis, sel ? Theme.text : col.withAlphaComponent(0.7), 3)
    }
    private func wave(_ files: [Int32], _ b: CGRect, _ off: Int64, _ gain: Float, _ c: NSColor) {
        let a = max(b.minX.rounded(.down), HW), e = min(b.maxX, bounds.width), n = Int(e - a); guard n > 0, !files.isEmpty, let g = NSGraphicsContext.current?.cgContext else { return }; var mn = [Float](repeating: 0, count: n), mx = mn; let h = b.height / CGFloat(files.count); g.setFillColor(c.cgColor); var rects = [CGRect](); rects.reserveCapacity(n)
        for (i, f) in files.enumerated() where f >= 0 { tp_file_peaks(f, Double(off) + Double(a - b.minX) * spp, spp, &mn, &mx, Int32(n)); let mid = b.minY + h * (CGFloat(i) + 0.5), k = h / 2 - 1; rects.removeAll(keepingCapacity: true); for q in 0..<n { let hi = CGFloat(min(1, mx[q] * gain)) * k, lo = CGFloat(max(-1, mn[q] * gain)) * k; rects.append(CGRect(x: a + CGFloat(q), y: mid - hi, width: 1, height: max(0.6, hi - lo))) }; g.fill(rects) }
    }
    private func keyRects(_ r: Row) -> [CGRect] { (0..<4).map { CGRect(x: HW - 122 + CGFloat($0) * 24, y: r.y + (r.s.kind == .track ? min(8, (r.h - 17) / 2) : 5), width: 22, height: 17) } }
    private func volR(_ r: Row) -> CGRect? { r.s.kind == .track && r.h >= 50 ? CGRect(x: 14, y: r.y + 31, width: HW - 40, height: 14) : nil }
    private func indent(_ t: Strip) -> CGFloat { CGFloat(s.project.depth(t)) * 9 }
    private func header(_ r: Row) {
        let t = r.s, sel = s.selectedStrips.contains(t.id), col = Theme.strips[t.color % 8], ind = indent(t); Draw.fill(CGRect(x: ind, y: r.y, width: HW - 1 - ind, height: r.h), (t.kind == .track ? Theme.charcoal : t.kind == .dca ? Theme.grey.blended(withFraction: 0.35, of: Theme.back)! : Theme.indigo).blended(withFraction: sel ? 0.16 : 0, of: .white)!); Draw.fill(CGRect(x: ind, y: r.y, width: 4, height: r.h), col)
        let k = keyRects(r), nx = ind + (t.kind.isFolder ? 26 : 12); if t.kind.isFolder { Draw.symbol(t.collapsed ? "chevron.right" : "chevron.down", CGRect(x: ind + 8, y: r.y, width: 14, height: r.h), Theme.text, 9) }; Draw.text(t.name, CGRect(x: nx, y: k[0].minY, width: k[0].minX - nx - 4, height: 17), Theme.font(11, .semibold), Theme.text)
        if t.kind == .track { Draw.button("R", k[0], on: t.arm, Theme.rec); Draw.button("I", k[1], on: t.monitor, Theme.input) } else { Draw.text(t.kind.label, CGRect(x: k[0].minX, y: k[0].minY, width: 46, height: 17), Theme.font(9, .bold), Theme.dim, .center) }; Draw.button("S", k[2], on: t.solo, Theme.solo); Draw.button("M", k[3], on: t.mute, Theme.mute)
        if let v = volR(r) { Draw.fill(v, Theme.well, 3); Draw.fill(CGRect(x: v.minX, y: v.minY, width: v.width * Fader.position(t.fader), height: v.height), Theme.slate, 3); Draw.text((s.virtualMode ? "To " : "In ") + { let i = s.virtualMode ? t.playback : t.input; return i[0] < 0 ? "-" : t.stereo ? "\(i[0] + 1)-\(i[1] + 1)" : "\(i[0] + 1)" }(), v.insetBy(dx: 6, dy: 0), Theme.font(9), Theme.text); Draw.text(Fader.text(t.fader) + " dB", v.insetBy(dx: 6, dy: 0), Theme.mono(9), Theme.text, .right) }
    }
    fileprivate func meterRects() -> [(UUID, CGRect)] { rows().filter { $0.y + $0.h > RH && $0.y < bounds.height && $0.s.kind.hasAudio }.map { ($0.s.id, CGRect(x: HW - 18, y: $0.y + 3, width: 12, height: $0.h - 6)) } }
    fileprivate var clipTop: CGFloat { RH }

    // MARK: Mouse

    private enum Part { case body, left, right, fadeIn, fadeOut }
    private func clipAt(_ p: CGPoint) -> (Row, Clip, Part)? {
        guard p.x >= HW, p.y > RH, let r = rows().first(where: { p.y >= $0.y && p.y < $0.y + $0.h }), let c = r.s.clips.last(where: { x($0.start) - 2 <= p.x && x($0.end) + 2 >= p.x }) else { return nil }
        let a = x(c.start), b = x(c.end), top = p.y < r.y + 14, wide = b - a > 24; if top, wide, abs(p.x - x(c.start + c.fadeIn)) < 7 { return (r, c, .fadeIn) }; if top, wide, abs(p.x - x(c.end - c.fadeOut)) < 7 { return (r, c, .fadeOut) }; return (r, c, wide && p.x - a < 6 ? .left : wide && b - p.x < 6 ? .right : .body)
    }
    override func mouseMoved(with e: NSEvent) { switch clipAt(convert(e.locationInWindow, from: nil))?.2 { case .left, .right: NSCursor.resizeLeftRight.set(); case .fadeIn, .fadeOut: NSCursor.crosshair.set(); case .body: NSCursor.openHand.set(); default: NSCursor.arrow.set() } }
    override func updateTrackingAreas() { super.updateTrackingAreas(); trackingAreas.forEach(removeTrackingArea); addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseMoved, .activeInKeyWindow, .inVisibleRect], owner: self)) }
    override func mouseDown(with e: NSEvent) {
        window?.makeFirstResponder(self); let p = convert(e.locationInWindow, from: nil), m = e.modifierFlags; drag = nil; up = nil
        if linkR.contains(p) { Prefs.linkClips.toggle(); needsDisplay = true; return }
        if p.y < RH { if p.x > HW { rulerDown(p, e) }; return }; if p.x < HW { return headerDown(p, e) }; if s.recording { return }
        guard let (_, c, part) = clipAt(p) else {
            if !m.contains(.shift) { s.selectedClips = [] }; let keep = s.selectedClips; var moved = false
            drag = { [unowned self] q, _ in if hypot(q.x - p.x, q.y - p.y) > 4 { moved = true }; guard moved else { return }; let b = CGRect(x: min(p.x, q.x), y: min(p.y, q.y), width: abs(q.x - p.x), height: abs(q.y - p.y)); marquee = b; var ids = keep; for r in rows() where r.y < b.maxY && r.y + r.h > b.minY { for c in r.s.clips where x(c.start) < b.maxX && x(c.end) > b.minX { ids.insert(c.id) } }; s.selectedClips = ids; needsDisplay = true }
            up = { [unowned self] in marquee = nil; if !moved { s.locate(time(p.x)) }; needsDisplay = true }; return
        }
        let group = s.linked(c); if m.contains(.shift) || m.contains(.command) { s.selectedClips = s.selectedClips.contains(c.id) ? s.selectedClips.subtracting(group) : s.selectedClips.union(group) } else if !s.selectedClips.contains(c.id) { s.selectedClips = group }
        let ids = s.selectedClips, orig = Dictionary(uniqueKeysWithValues: s.project.strips.flatMap(\.clips).filter { ids.contains($0.id) }.map { ($0.id, $0) }), minStart = orig.values.map(\.start).min() ?? 0, len = Dictionary(uniqueKeysWithValues: orig.values.map { ($0.id, tp_file_frames(s.open(file: $0.files[0]))) }); var moved = false
        s.begin(["Move Clip", "Trim Clip", "Trim Clip", "Fade", "Fade"][[Part.body, .left, .right, .fadeIn, .fadeOut].firstIndex(of: part)!])
        drag = { [unowned self] q, _ in if abs(q.x - p.x) > 3 { moved = true }; guard moved else { return }; let d = Int64(Double(q.x - p.x) * spp)
            s.update { pr in for i in pr.strips.indices { for k in pr.strips[i].clips.indices { guard let o = orig[pr.strips[i].clips[k].id] else { continue }; var n = o; let total = len[o.id] ?? o.length
                switch part { case .body: n.start = o.start + max(d, -minStart)
                case .left: let v = max(-o.offset, -o.start, min(d, o.length - 256)); n.start += v; n.offset += v; n.length -= v; n.fadeIn = min(n.fadeIn, n.length)
                case .right: n.length = max(256, min(o.length + d, total - o.offset)); n.fadeOut = min(n.fadeOut, n.length)
                case .fadeIn: n.fadeIn = max(0, min(o.fadeIn + d, o.length - o.fadeOut)); case .fadeOut: n.fadeOut = max(0, min(o.fadeOut - d, o.length - o.fadeIn)) }; pr.strips[i].clips[k] = n } } } }
        up = { [unowned self] in if !moved { s.locate(time(p.x)) } }
    }
    private func rulerDown(_ p: CGPoint, _ e: NSEvent) {
        if let m = s.project.markers.last(where: { markerR($0).contains(p) }) { if e.clickCount == 2 { InlineEditor.open(in: self, markerR(m).insetBy(dx: -20, dy: 0), m.name) { n in self.s.edit("Rename Marker") { q in if let i = q.markers.firstIndex(where: { $0.id == m.id }) { q.markers[i].name = n } } } } else if e.modifierFlags.contains(.option) { s.edit("Delete Marker") { $0.markers.removeAll { $0.id == m.id } } } else { s.locate(m.at) }; return }
        if p.y < 17 { let a = time(p.x); if e.clickCount == 2 { return s.edit("Loop") { $0.loopOn.toggle() } }; s.begin("Loop Range"); drag = { [unowned self] q, _ in let b = time(q.x); if abs(q.x - p.x) > 3 { s.update { $0.loopStart = min(a, b); $0.loopEnd = max(a, b); $0.loopOn = true } } }; return }
        s.locate(time(p.x)); if !s.playing { drag = { [unowned self] q, _ in s.locate(time(q.x)) } }
    }
    private func headerDown(_ p: CGPoint, _ e: NSEvent) {
        guard let r = rows().first(where: { p.y >= $0.y && p.y < $0.y + $0.h }) else { s.selectedStrips = []; return }; let t = r.s, id = t.id, m = e.modifierFlags
        for (k, q) in keyRects(r).enumerated() where q.contains(p) { switch k { case 0 where t.kind == .track: if !s.recording { s.toggle(\.arm, id, m, "Record Arm") }; case 1 where t.kind == .track: s.toggle(\.monitor, id, m, "Input Monitor"); case 2: if m.contains(.command) { s.edit("Clear Solos") { q in for i in q.strips.indices { q.strips[i].solo = false } } } else { s.toggle(\.solo, id, m, "Solo") }; case 3: s.toggle(\.mute, id, m, "Mute"); default: break }; return }
        if t.kind.isFolder, p.x < indent(t) + 24 { return s.edit("Fold") { $0[id]?.collapsed.toggle() } }
        if let v = volR(r), v.contains(p) { if p.x < v.minX + 42 { return StripMenus.inputs(t, playback: s.virtualMode).pop(self, v) }; if e.clickCount == 2 { return s.edit("Fader") { $0[id]?.fader = 0 } }; let b = Fader.position(t.fader); s.begin("Fader"); drag = { [unowned self] q, _ in s.update { $0[id]?.fader = Fader.db(max(0, min(1, b + (q.x - p.x) / v.width))) } }; return }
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
        guard !s.recording, let (_, c, _) = clipAt(p) else { return }; if !s.selectedClips.contains(c.id) { s.selectedClips = s.linked(c) }; let r = Int64(rate)
        NSMenu(items: [ActionItem("Split at Playhead") { self.s.split() }, ActionItem("Duplicate") { self.s.duplicateClips() }, .sub("Clip Gain", [12, 6, 3, 0, -3, -6, -12].map { d in ActionItem(String(format: "%+d dB", d), on: c.gain == Float(d)) { self.s.editClips("Clip Gain") { $0.gain = Float(d) } } }), ActionItem("Fade In and Out (1 s)") { self.s.editClips("Fades") { $0.fadeIn = min(r, $0.length / 2); $0.fadeOut = $0.fadeIn } }, ActionItem("Remove Fades") { self.s.editClips("Fades") { $0.fadeIn = 0; $0.fadeOut = 0 } }, .separator(), ActionItem("Loop Selection") { let v = self.s.project.strips.flatMap(\.clips).filter { self.s.selectedClips.contains($0.id) }; self.s.edit("Loop Range") { $0.loopStart = v.map(\.start).min() ?? 0; $0.loopEnd = v.map(\.end).max() ?? 0; $0.loopOn = true } }, .separator(), ActionItem("Delete") { self.s.deleteClips() }]).pop(self, CGRect(origin: p, size: .zero))
    }
}
final class EditMeters: NSView {
    weak var edit: EditView?; override var isFlipped: Bool { true }; override func hitTest(_ p: NSPoint) -> NSView? { nil }
    override init(frame: CGRect) { super.init(frame: frame); wantsLayer = true }; required init?(coder: NSCoder) { fatalError() }
    override func draw(_ d: CGRect) { guard let edit else { return }; CGRect(x: 0, y: edit.clipTop, width: bounds.width, height: bounds.height).clip(); for (id, r) in edit.meterRects() { let l = Meters.shared.level[id] ?? (-99, -99), h = Meters.shared.hold[id] ?? (-99, -99); Draw.meter(CGRect(x: r.minX, y: r.minY, width: 5, height: r.height), l.0, hold: h.0); Draw.meter(CGRect(x: r.minX + 7, y: r.minY, width: 5, height: r.height), l.1, hold: h.1) } }
}
