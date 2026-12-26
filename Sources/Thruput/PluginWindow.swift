import Accelerate
import AppKit
import TPEngine

/// Plugin editors float over the app, two at a time and side by side. Opening a third closes the one that has been open longest.
final class PluginWindow: NSPanel, NSWindowDelegate {
    private(set) static var open: [PluginWindow] = []
    let view: PluginView, key: String
    static func open(_ id: UUID, _ slot: Int) {
        let k = "\(id)-\(slot)"; if let w = open.first(where: { $0.key == k }) { return w.front() }; guard let s = Session.shared.project[id], let i = s.inserts[slot], let spec = PluginSpec.byID[i.uid] else { return }
        var freed: CGRect?; while open.count > 1 { let old = open.removeFirst(); freed = old.frame; old.close() }
        let w = PluginWindow(PluginView(id, slot, spec), k), main = NSApp.windows.first { $0.contentView is RootView }, bar = w.frame.height - w.view.frame.height
        if let a = open.first { let scr = (a.screen ?? main?.screen ?? NSScreen.main)?.visibleFrame ?? a.frame, (fa, fb, z) = place(a.frame, a.view.base, w.view.base, bar: bar, freed: freed, in: scr); a.fit(fa, z); w.fit(fb, z) }
        else if let m = main?.frame { w.setFrameOrigin(CGPoint(x: m.midX - w.frame.width / 2, y: m.midY - w.frame.height / 2)) }
        open.append(w); w.front()
    }
    /// Frames for the editor that stays (`a`, now at `at`) and the new one, and the scale both need to fit the screen together.
    /// The new one goes where the closed one was, else to the right, else to the left; failing that, the first one moves over.
    static func place(_ at: CGRect, _ a: CGSize, _ b: CGSize, bar: CGFloat, freed: CGRect?, in scr: CGRect) -> (CGRect, CGRect, CGFloat) {
        let gap: CGFloat = 8, z = max(0.5, min(1, (scr.width - gap) / (a.width + b.width), (scr.height - bar) / max(a.height, b.height))), size = { (s: CGSize) in CGSize(width: (s.width * z).rounded(.down), height: (s.height * z).rounded(.down) + bar) }, sa = size(a), sb = size(b), tall = max(sa.height, sb.height)
        let top = min(scr.maxY, max(scr.minY + tall, at.maxY)); var x = min(max(at.minX, scr.minX), scr.maxX - sa.width); let right = { x + sa.width + gap + sb.width <= scr.maxX }, left = { x - gap - sb.width >= scr.minX }; let toLeft = freed.map { $0.midX < at.midX && left() } ?? false || !right() && left(); if !toLeft && !right() { x = scr.maxX - sb.width - gap - sa.width }
        return (CGRect(x: x, y: top - sa.height, width: sa.width, height: sa.height), CGRect(x: toLeft ? x - gap - sb.width : x + sa.width + gap, y: top - sb.height, width: sb.width, height: sb.height), z)
    }
    static func closeAll() { while let w = open.popLast() { w.close() } }
    static func tickAll() { open.forEach { $0.view.tick() } }
    private func front() { if !SelfCheck.active { makeKeyAndOrderFront(nil) } }
    private func fit(_ f: CGRect, _ z: CGFloat) { view.zoom = z; setFrame(f, display: true); view.rescale() }
    private init(_ v: PluginView, _ k: String) { view = v; key = k; super.init(contentRect: CGRect(origin: .zero, size: v.frame.size), styleMask: [.titled, .closable, .utilityWindow, .nonactivatingPanel], backing: .buffered, defer: false); contentView = v; delegate = self; isFloatingPanel = true; hidesOnDeactivate = true; becomesKeyOnlyIfNeeded = true; isReleasedWhenClosed = false; appearance = NSAppearance(named: .darkAqua); NotificationCenter.default.addObserver(self, selector: #selector(changed), name: .session, object: nil); changed() }
    @objc private func changed() { guard let s = Session.shared.project[view.id], s.inserts[view.slot]?.uid == view.spec.uid else { return close() }; title = "\(s.name): \(view.spec.name)"; view.needsDisplay = true }
    func windowWillClose(_ n: Notification) {
        view.stop(); NotificationCenter.default.removeObserver(self); guard let i = Self.open.firstIndex(where: { $0 === self }) else { return }; Self.open.remove(at: i)
        if let w = Self.open.first, w.view.zoom < 1 { let bar = w.frame.height - w.view.frame.height, z = w.view.base, scr = w.screen?.visibleFrame ?? w.frame, h = z.height + bar; w.fit(CGRect(x: max(scr.minX, min(w.frame.minX, scr.maxX - z.width)), y: max(scr.minY, w.frame.maxY - h), width: z.width, height: h), 1) }   // room for full size again
    }
}

/// One editor for every plugin: a display chosen by type, then its parameters in named groups.
final class PluginView: NSView {
    override var isFlipped: Bool { true }; override var acceptsFirstResponder: Bool { true }; override func acceptsFirstMouse(for e: NSEvent?) -> Bool { true }
    let id: UUID, slot: Int, spec: PluginSpec
    private struct Cell { let i: Int, r: CGRect }; private struct Group { let name: String, r: CGRect, cells: [Cell] }
    private var groups: [Group] = [], band = 0, drag: ((CGPoint, NSEvent) -> Void)?, frames = 0
    var base = CGSize.zero, zoom: CGFloat = 1, graph = CGRect.zero, side = CGRect.zero, grips: [Grip] = [], switches: [(CGRect, Int)] = [], tint = Theme.accent, history = [Float](repeating: 0, count: 300), out = [Float](repeating: -99, count: 300), spec_ = [Float](repeating: -120, count: 256), tapL = [Float](repeating: 0, count: 4096), tapR = [Float](repeating: 0, count: 4096)
    var inp = [Float](repeating: -99, count: 300), inLevel: Float = -99, outLevel: Float = -99, gain: Float = 0, swing: Float = 0, detector: Float = -120, notes = [(Float, Float)](repeating: (0, 0), count: 240), probe = ProbeResult(), probed: [Float]?, probedIR: [String]?, probing = false
    private static let fft = vDSP.FFT(log2n: 12, radix: .radix2, ofType: DSPSplitComplex.self)!; private static let hann = vDSP.window(ofType: Float.self, usingSequence: .hanningNormalized, count: 4096, isHalfWindow: false)
    var s: Session { .shared }; var ins: Insert? { s.project[id]?.inserts[slot] }; var e: Int32 { s.engine(id) }; var sl: Int32 { Int32(slot) }
    private var banded: Bool { spec.ui == Int32(TP_UI_EQ) && spec.bandCount > 0 && spec.bandStride >= 5 }
    private let CW: CGFloat = 66, CH: CGFloat = 78

    init(_ id: UUID, _ slot: Int, _ spec: PluginSpec) { self.id = id; self.slot = slot; self.spec = spec; super.init(frame: .zero); tint = Self.tint(spec); wantsLayer = true; arrange(); tp_insert_tap(e, sl, true) }
    required init?(coder: NSCoder) { fatalError() }
    func rescale() { setBoundsSize(base) }
    func stop() { tp_insert_tap(e, sl, false) }

    private func arrange() {
        let scr = Self.screen(spec), strip = spec.category == "Channel", W: CGFloat = spec.ui == Int32(TP_UI_MULTI) || strip ? 900 : spec.params.count > 16 || banded ? 800 : spec.params.count > 6 || scr != .plain ? 680 : 480, gh: CGFloat = scr != .plain ? Self.height(scr) : [Int32(TP_UI_KNOBS): 96, Int32(TP_UI_EQ): 240, Int32(TP_UI_MULTI): 210, Int32(TP_UI_ANALYZER): 340, Int32(TP_UI_VU): 220, Int32(TP_UI_KEY): 200][spec.ui] ?? 150
        graph = CGRect(x: 12, y: 44, width: W - 24, height: gh); if strip { side = CGRect(x: graph.maxX - 292, y: 44, width: 292, height: gh); graph.size.width -= 300 }; var order: [String] = [], map: [String: [Int]] = [:]; for (i, p) in spec.params.enumerated() { if banded, i >= spec.bandBase, i < spec.bandBase + spec.bandCount * spec.bandStride, (i - spec.bandBase) / spec.bandStride != band { continue }; if map[p.group] == nil { order.append(p.group) }; map[p.group, default: []].append(i) }
        if let g = order.firstIndex(of: "Global") { order.append(order.remove(at: g)) }; if banded, let b = order.firstIndex(where: { $0.hasPrefix("Band ") }) { order.insert(order.remove(at: b), at: 0) }
        var x: CGFloat = 12, y = graph.maxY + (banded ? 40 : 10), rowH: CGFloat = 0; groups = []
        for g in order { let ix = map[g]!, maxC = max(1, Int((W - 24 - 12) / CW)), cols = spec.ui == Int32(TP_UI_MULTI) && ix.count >= 6 ? 2 : ix.count > maxC ? maxC : min(ix.count, maxC), rows = (ix.count + cols - 1) / cols, w = CGFloat(cols) * CW + 12, h = CGFloat(rows) * CH + 24; if x + w > W - 12 + 0.5, x > 12 { x = 12; y += rowH + 8; rowH = 0 }; let cells = ix.enumerated().map { n, i in Cell(i: i, r: CGRect(x: x + 6 + CGFloat(n % cols) * CW, y: y + 20 + CGFloat(n / cols) * CH, width: CW, height: CH)) }; groups.append(Group(name: g, r: CGRect(x: x, y: y, width: w, height: h), cells: cells)); x += w + 8; rowH = max(rowH, h) }
        base = CGSize(width: W, height: y + rowH + 12); setFrameSize(CGSize(width: W * zoom, height: base.height * zoom)); rescale()
    }

    // MARK: Drawing

    private var bypassR: CGRect { CGRect(x: 12, y: 11, width: 62, height: 22) }; private var presetR: CGRect { CGRect(x: 80, y: 11, width: 74, height: 22) }; private var keyR: CGRect { CGRect(x: 160, y: 11, width: 150, height: 22) }; private var irR: CGRect { CGRect(x: 160, y: 11, width: 90, height: 22) }
    override func draw(_ d: CGRect) {
        Draw.fill(bounds, Theme.charcoal); guard let ins else { return }; Draw.button(ins.bypass ? "Bypassed" : "Active", bypassR, on: !ins.bypass, Theme.accent); Draw.button("Presets", presetR, on: false, Theme.accent)
        if spec.sidechain { Draw.button("Key: " + (ins.key.flatMap { s.project[$0]?.name } ?? "Internal"), keyR, on: ins.key != nil, Theme.solo) }; if spec.uid == "impulseverb" { Draw.button("Load IR…", irR, on: false, Theme.accent) }
        let lat = tp_insert_latency(e, sl); Draw.text((spec.inspired.isEmpty ? "" : "Similar to \(spec.inspired)") + (lat > 0 ? String(format: "   %.1f ms delay", Double(lat) / s.project.rate * 1000) : ""), CGRect(x: spec.sidechain ? 316 : 256, y: 11, width: bounds.width - (spec.sidechain ? 328 : 268), height: 22), Theme.font(10), Theme.dim, .right)
        grips = []; switches = []; Draw.fill(graph, Theme.well, 5); NSGraphicsContext.saveGraphicsState(); NSBezierPath(roundedRect: graph, xRadius: 5, yRadius: 5).addClip()
        if !drawScreen(ins) { switch spec.ui { case Int32(TP_UI_MULTI): bands(ins); response(ins); case Int32(TP_UI_EQ): response(ins); case Int32(TP_UI_VU): vu(); case Int32(TP_UI_TUNER): tuner(); case Int32(TP_UI_KEY): keyView(); case Int32(TP_UI_ANALYZER): analyzer(); default: spectrum(graph, Theme.accent, grid: true) } }; NSGraphicsContext.restoreGraphicsState(); if side.width > 0 { Draw.fill(side, Theme.well, 5); let q = side.insetBy(dx: 10, dy: 10); curve(CGRect(x: q.minX, y: q.minY + 22, width: 158, height: 158)); Draw.text("Compressor and gate", CGRect(x: q.minX, y: q.minY, width: 158, height: 16), Theme.font(10, .medium), Theme.dim); meters(CGRect(x: q.maxX - 96, y: q.minY, width: 92, height: q.height)) }
        if banded { for b in 0..<spec.bandCount { let on = ins.params[spec.bandBase + b * spec.bandStride + spec.bandOn] > 0.5; Draw.fill(tab(b), b == band ? Theme.accent : Theme.slate.withAlphaComponent(on ? 0.7 : 0.25), 4); Draw.text("\(b + 1)", tab(b), Theme.font(11, .semibold), b == band ? Theme.back : on ? Theme.text : Theme.faint, .center) } }
        for g in groups { Draw.fill(g.r, Theme.back.withAlphaComponent(0.45), 5); Draw.text(g.name, CGRect(x: g.r.minX + 8, y: g.r.minY + 3, width: g.r.width - 10, height: 16), Theme.font(10, .semibold), Theme.dim); for c in g.cells where c.i < ins.params.count { cell(c, ins.params[c.i]) } }
    }
    private func tab(_ b: Int) -> CGRect { CGRect(x: 12 + CGFloat(b) * 40, y: graph.maxY + 10, width: 36, height: 22) }
    private func cell(_ c: Cell, _ v: Float) {
        let p = spec.params[c.i], r = c.r, tg = AutoTarget.param(slot, c.i), au = s.project[id]?.lane(tg) != nil, wr = s.isWriting(id, tg); Draw.text(p.name, CGRect(x: r.minX, y: r.minY, width: r.width, height: 13), Theme.font(9, au || wr ? .bold : .regular), wr ? Theme.rec : au ? Theme.green : Theme.dim, .center)
        if p.isToggle { return Draw.button(v > 0.5 ? "On" : "Off", CGRect(x: r.minX + 10, y: r.minY + 24, width: r.width - 20, height: 22), on: v > 0.5, tint) }
        if p.isChoice { let b = CGRect(x: r.minX + 2, y: r.minY + 24, width: r.width - 4, height: 22); Draw.fill(b, Theme.slate, 3); return Draw.text(p.text(v), b.insetBy(dx: 2, dy: 0), Theme.font(10, .medium), Theme.text, .center) }
        let m = CGPoint(x: r.midX, y: r.minY + 34), n = p.norm(v), a0 = 135.0, zero: CGFloat = p.min < 0 && p.max > 0 && !p.isLog ? p.norm(0) : 0; let arc = { (a: CGFloat, b: CGFloat, c: NSColor) in let q = NSBezierPath(); q.lineWidth = 3; q.lineCapStyle = .round; q.appendArc(withCenter: m, radius: 17, startAngle: a0 + 270 * Swift.min(a, b), endAngle: a0 + 270 * Swift.max(a, b)); c.setStroke(); q.stroke() }
        let ray = { (n: CGFloat, a: CGFloat, b: CGFloat, c: NSColor, w: CGFloat) in let t = (a0 + 270 * n) * .pi / 180, q = NSBezierPath(); q.lineWidth = w; q.lineCapStyle = .round; q.move(to: CGPoint(x: m.x + cos(t) * a, y: m.y + sin(t) * a)); q.line(to: CGPoint(x: m.x + cos(t) * b, y: m.y + sin(t) * b)); c.setStroke(); q.stroke() }
        for k in 0...10 { ray(CGFloat(k) / 10, 20.5, 22.5, Theme.faint.withAlphaComponent(0.7), 1) }; arc(0, 1, Theme.line); if abs(n - zero) > 0.003 { arc(zero, n, tint) }
        let cap = CGRect(x: m.x - 13, y: m.y - 13, width: 26, height: 26); Draw.fill(cap.offsetBy(dx: 0, dy: 1.5), Theme.line.withAlphaComponent(0.8), 13); NSGradient(starting: Theme.grey, ending: Theme.back)!.draw(in: NSBezierPath(ovalIn: cap), angle: 90); NSGradient(starting: Theme.teal, ending: Theme.slate)!.draw(in: NSBezierPath(ovalIn: cap.insetBy(dx: 2.5, dy: 2.5)), angle: 90); ray(n, 4, 11, Theme.text, 2)
        Draw.text(p.text(v), CGRect(x: r.minX, y: r.minY + 58, width: r.width, height: 13), Theme.mono(10), Theme.text, .center)
    }
    private func fx(_ hz: Float) -> CGFloat { graph.minX + graph.width * CGFloat(log(hz / 20) / log(1000)) }; private func hz(_ x: CGFloat) -> Float { 20 * pow(1000, Float((x - graph.minX) / graph.width)) }
    private var range: Float { 24 }; private func gy(_ db: Float) -> CGFloat { graph.midY - graph.height / 2 * CGFloat(db / range) }
    private func gridF() { for f in [50, 100, 200, 500, 1000, 2000, 5000, 10000] as [Float] { let x = fx(f); Draw.fill(CGRect(x: x, y: graph.minY, width: 1, height: graph.height), Theme.slate.withAlphaComponent(0.25)); Draw.text(f >= 1000 ? "\(Int(f / 1000))k" : "\(Int(f))", CGRect(x: x + 3, y: graph.maxY - 13, width: 30, height: 12), Theme.mono(8), Theme.faint) } }
    private func spectrum(_ g: CGRect, _ c: NSColor, grid: Bool) { if grid { gridF() }; let p = NSBezierPath(); p.move(to: CGPoint(x: g.minX, y: g.maxY)); for (i, v) in spec_.enumerated() { p.line(to: CGPoint(x: g.minX + g.width * CGFloat(i) / 255, y: g.maxY - g.height * CGFloat(max(0, min(1, (v + 90) / 90))))) }; p.line(to: CGPoint(x: g.maxX, y: g.maxY)); p.close(); c.withAlphaComponent(0.3).setFill(); p.fill() }
    func response(_ ins: Insert) {
        spectrum(graph, Theme.slate, grid: true); for d in stride(from: Float(-18), through: 18, by: 6) { Draw.fill(CGRect(x: graph.minX, y: gy(d), width: graph.width, height: 1), Theme.slate.withAlphaComponent(d == 0 ? 0.7 : 0.22)); Draw.text(String(format: "%+.0f", d), CGRect(x: graph.minX + 4, y: gy(d) - 12, width: 26, height: 12), Theme.mono(8), Theme.faint) }
        let n = Int(graph.width / 2); var f = (0..<n).map { hz(graph.minX + CGFloat($0) * 2) }, d = [Float](repeating: 0, count: n); tp_insert_response(e, sl, &f, &d, Int32(n)); let p = NSBezierPath(); p.lineWidth = 2; for i in 0..<n { let q = CGPoint(x: graph.minX + CGFloat(i) * 2, y: max(graph.minY - 4, min(graph.maxY + 4, gy(d[i])))); i == 0 ? p.move(to: q) : p.line(to: q) }; (ins.bypass ? Theme.faint : Theme.text).setStroke(); p.stroke()
        if spec.bandFreq >= 0, spec.bandCount > 0 { for b in 0..<spec.bandCount { let q = node(b, ins), on = spec.bandOn < 0 || ins.params[spec.bandBase + b * spec.bandStride + spec.bandOn] > 0.5; let r = CGRect(x: q.x - 9, y: q.y - 9, width: 18, height: 18); Draw.fill(r, (b == band && banded ? Theme.accent : Theme.slate).withAlphaComponent(on ? 1 : 0.4), 9); Draw.stroke(r, Theme.text.withAlphaComponent(on ? 0.9 : 0.3), 9); Draw.text("\(b + 1)", r, Theme.font(10, .bold), b == band && banded ? Theme.back : Theme.text, .center) } }
    }
    private func node(_ b: Int, _ i: Insert) -> CGPoint { let k = spec.bandBase + b * spec.bandStride; return CGPoint(x: fx(i.params[k + spec.bandFreq]), y: gy(i.params[k + spec.bandGain])) }
    func meter(_ i: Int32) -> Float { tp_insert_meter(e, sl, i) }
    private func vu() { for c in 0..<2 { let r = CGRect(x: graph.minX + 8 + CGFloat(c) * (graph.width / 2 - 2), y: graph.minY + 8, width: graph.width / 2 - 14, height: graph.height - 16), R = min(r.height * 1.02, (r.width / 2 - 16) / 0.69), m = CGPoint(x: r.midX, y: r.minY + 26 + R); let ang = { (v: Float) -> CGFloat in let n = CGFloat(pow(10, min(v, 4) / 20) / 1.4125); return (-90 - 42 + 84 * max(-0.02, min(1.04, n))) * .pi / 180 }; face(r); let ink = NSColor(hex: 0x3A3226), hot = NSColor(hex: 0xB23A2E); for v in [-20, -10, -5, -3, -1, 0, 1, 2, 3] as [Float] { let a = ang(v), q = CGPoint(x: m.x + cos(a) * R, y: m.y + sin(a) * R); let l = NSBezierPath(); l.move(to: q); l.line(to: CGPoint(x: m.x + cos(a) * (R - 8), y: m.y + sin(a) * (R - 8))); (v > 0 ? hot : ink).setStroke(); l.stroke(); Draw.text("\(Int(abs(v)))", CGRect(x: q.x - 12, y: q.y - 13, width: 24, height: 12), Theme.mono(9), v > 0 ? hot : ink, .center) }; let a = ang(meter(Int32(1 + c))), n = NSBezierPath(); n.lineWidth = 2; n.move(to: CGPoint(x: m.x + cos(a) * R * 0.32, y: m.y + sin(a) * R * 0.32)); n.line(to: CGPoint(x: m.x + cos(a) * (R - 6), y: m.y + sin(a) * (R - 6))); hot.setStroke(); n.stroke(); Draw.text(c == 0 ? "L" : "R", CGRect(x: r.minX, y: r.maxY - 22, width: r.width, height: 16), Theme.font(11, .bold), ink, .center) } }
    func note(_ m: Float) -> String { let k = Int(m.rounded()); return ["C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B"][((k % 12) + 12) % 12] + "\(k / 12 - 1)" }
    private func tuner() { let h = meter(1), m = meter(2), ct = (m - m.rounded()) * 100, on = h > 0; Draw.text(on ? note(m) : "-", CGRect(x: graph.minX, y: graph.minY + 10, width: graph.width, height: 60), Theme.font(44, .bold), on && abs(ct) < 5 ? Theme.green : Theme.text, .center); Draw.text(on ? String(format: "%.1f Hz   %+.0f cents", h, ct) + "" : "Waiting for a single note", CGRect(x: graph.minX, y: graph.minY + 78, width: graph.width, height: 18), Theme.mono(12), Theme.dim, .center); let r = CGRect(x: graph.minX + 40, y: graph.maxY - 32, width: graph.width - 80, height: 6); Draw.fill(r, Theme.slate, 3); Draw.fill(CGRect(x: r.midX - 1, y: r.minY - 6, width: 2, height: 18), Theme.dim); if on { Draw.fill(CGRect(x: r.midX + r.width / 2 * CGFloat(ct / 50) - 4, y: r.minY - 6, width: 8, height: 18), abs(ct) < 5 ? Theme.green : Theme.solo, 3) } }
    private func keyView() { let n = ["C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B"], k = Int(meter(1)) - 1; Draw.text(k < 0 ? "Listening" : "\(n[k % 12]) \(k < 12 ? "major" : "minor")", CGRect(x: graph.minX, y: graph.minY + 8, width: graph.width, height: 48), Theme.font(32, .bold), Theme.text, .center); if k >= 0 { Draw.text(String(format: "%.0f%% confidence", meter(2) * 100), CGRect(x: graph.minX, y: graph.minY + 58, width: graph.width, height: 16), Theme.font(11), Theme.dim, .center) }; let w = (graph.width - 40) / 12; for i in 0..<12 { let h = CGFloat(meter(Int32(3 + i))) * 70; Draw.fill(CGRect(x: graph.minX + 20 + CGFloat(i) * w + 3, y: graph.maxY - 22 - h, width: w - 6, height: h), Theme.accent, 2); Draw.text(n[i], CGRect(x: graph.minX + 20 + CGFloat(i) * w, y: graph.maxY - 19, width: w, height: 14), Theme.font(10), Theme.dim, .center) } }
    private func analyzer() {
        let keep = graph; graph.size.height = 200; spectrum(graph, Theme.accent, grid: true); graph = keep; let g = CGRect(x: graph.minX + 16, y: graph.minY + 206, width: 128, height: 128); scope(g)
        for (i, (n, v)) in [("Peak L", meter(1)), ("Peak R", meter(2)), ("RMS L", meter(3)), ("RMS R", meter(4))].enumerated() { let r = CGRect(x: g.maxX + 20, y: g.minY + CGFloat(i) * 24, width: graph.maxX - g.maxX - 36, height: 16); Draw.text(n, CGRect(x: r.minX, y: r.minY, width: 50, height: 16), Theme.font(10), Theme.dim); let b = CGRect(x: r.minX + 54, y: r.minY + 4, width: r.width - 114, height: 8); Draw.fill(b, Theme.panel, 2); Draw.fill(CGRect(x: b.minX, y: b.minY, width: b.width * CGFloat(max(0, min(1, (v + 60) / 60))), height: 8), v > -1 ? Theme.rec : Theme.green, 2); Draw.text(v < -90 ? "-∞" : String(format: "%.1f", v), CGRect(x: b.maxX + 6, y: r.minY, width: 50, height: 16), Theme.mono(10), Theme.text, .right) }
        let r = CGRect(x: g.maxX + 74, y: g.minY + 108, width: graph.maxX - g.maxX - 150, height: 8), v = CGFloat(meter(5)); Draw.text("Phase", CGRect(x: g.maxX + 20, y: r.minY - 4, width: 50, height: 16), Theme.font(10), Theme.dim); Draw.fill(r, Theme.panel, 2); Draw.fill(CGRect(x: r.midX + r.width / 2 * v - 3, y: r.minY - 3, width: 6, height: 14), v < 0 ? Theme.rec : Theme.green, 2)
    }
    func tick() {
        frames += 1; gain = meter(0); history.removeFirst(); history.append(gain); swing += (gain - swing) * 0.35; _ = tp_insert_tap_read(e, sl, &tapL, &tapR, 4096); var pk: Float = 0, l: Float = 0, r: Float = 0; for i in 2496..<4096 { pk = max(pk, abs(tapL[i]), abs(tapR[i])) }; tp_insert_level(e, sl, &l, &r); let db = { (x: Float) in 20 * log10(max(x, 1e-6)) }
        out.removeFirst(); out.append(db(pk)); inp.removeFirst(); inp.append(db(max(l, r))); inLevel = max(inp.last!, inLevel - 1); outLevel = max(out.last!, outLevel - 1); detector = max(meter(15), detector - 1.5); if spec.uid == "vocaltune" { let n = meter(1) > 0 ? meter(2) : 0; notes.removeFirst(); notes.append((n, n + meter(4) / 100)) }; if frames % 4 == 1 { refreshProbe() }; if frames % 2 == 0 { analyse() }; if frames % 2 == 0 { needsDisplay = true }
    }
    private func analyse() {
        guard [Int32(TP_UI_KNOBS), Int32(TP_UI_EQ), Int32(TP_UI_MULTI), Int32(TP_UI_ANALYZER)].contains(spec.ui) || Self.screen(spec) == .deess else { return }; let x = vDSP.multiply(vDSP.multiply(0.5, vDSP.add(tapL, tapR)), Self.hann); var re = [Float](repeating: 0, count: 2048), im = re, mag = re
        re.withUnsafeMutableBufferPointer { r in im.withUnsafeMutableBufferPointer { m in var z = DSPSplitComplex(realp: r.baseAddress!, imagp: m.baseAddress!); x.withUnsafeBytes { vDSP_ctoz($0.bindMemory(to: DSPComplex.self).baseAddress!, 2, &z, 1, 2048) }; Self.fft.forward(input: z, output: &z); z.imagp[0] = 0; vDSP.squareMagnitudes(z, result: &mag) } }
        let bin = Float(s.project.rate) / 4096, fall: Float = spec.uid == "analyzer" ? [4, 2, 0.8][Int(ins?.params.first ?? 1)] : 2; for i in 0..<256 { let a = 20 * pow(1000, Float(i) / 255) / bin, b = max(a + 1, 20 * pow(1000, Float(i + 1) / 255) / bin); var m: Float = 0; for k in max(1, Int(a))..<min(2047, max(Int(a) + 1, Int(b))) + 1 { m = max(m, mag[k]) }; let d = 10 * log10(m / (4096 * 4096) * 1.0 + 1e-13) + 6 + 3 * log2(max(1, a * bin / 1000 + 1)); spec_[i] = max(d, spec_[i] - fall) }
    }

    // MARK: Mouse

    private func set(_ i: Int, _ v: Float) { s.update { $0[id]?.inserts[slot]?.params[i] = v } }
    override func mouseDown(with ev: NSEvent) {
        let p = convert(ev.locationInWindow, from: nil); drag = nil; guard let ins else { return }; window?.makeFirstResponder(self)
        if bypassR.contains(p) { return s.edit("Bypass") { $0[self.id]?.inserts[self.slot]?.bypass.toggle() } }; if presetR.contains(p) { return presets() }; if spec.sidechain, keyR.contains(p) { return keys() }; if spec.uid == "impulseverb", irR.contains(p) { return loadIR() }
        if banded { for b in 0..<spec.bandCount where tab(b).contains(p) { let k = spec.bandBase + b * spec.bandStride + spec.bandOn; if ev.clickCount == 2 { s.edit("Band On/Off") { $0[self.id]?.inserts[self.slot]?.params[k] = ins.params[k] > 0.5 ? 0 : 1 } }; band = b; arrange(); needsDisplay = true; return } }
        if graph.contains(p), spec.bandFreq >= 0, spec.bandCount > 0, let b = (0..<spec.bandCount).min(by: { dist(node($0, ins), p) < dist(node($1, ins), p) }), dist(node(b, ins), p) < 16 { band = b; if banded { arrange() }; let k = spec.bandBase + b * spec.bandStride, fp = spec.params[k + spec.bandFreq], gp = spec.params[k + spec.bandGain]; if ev.clickCount == 2 { return s.edit("Band Gain") { $0[self.id]?.inserts[self.slot]?.params[k + self.spec.bandGain] = 0 } }; s.begin("EQ Band"); let o = node(b, ins); drag = { [unowned self] q, _ in set(k + spec.bandFreq, min(fp.max, max(fp.min, hz(o.x + q.x - p.x)))); set(k + spec.bandGain, min(gp.max, max(gp.min, (Float(graph.midY - (o.y + q.y - p.y)) / Float(graph.height / 2)) * range))) }; return }
        if let (_, i) = switches.first(where: { $0.0.contains(p) }) { return s.edit(spec.params[i].name) { $0[self.id]?.inserts[self.slot]?.params[i] = ins.params[i] > 0.5 ? 0 : 1 } }
        if let g = grips.last(where: { $0.r.contains(p) }) { s.begin(g.name); drag = { [unowned self] q, _ in for (i, v) in g.set(q) { let k = spec.params[i]; set(i, min(k.max, max(k.min, v))) } }; return }
        for g in groups { for c in g.cells where c.r.contains(p) { let q = spec.params[c.i], v = ins.params[c.i]
            if q.isToggle { return s.edit(q.name) { $0[self.id]?.inserts[self.slot]?.params[c.i] = v > 0.5 ? 0 : 1 } }
            if q.isChoice { return NSMenu(items: q.choices.enumerated().map { n, t in ActionItem(t, on: Int(v + 0.5) == n) { self.s.edit(q.name) { $0[self.id]?.inserts[self.slot]?.params[c.i] = Float(n) } } }).pop(self, CGRect(x: c.r.minX, y: c.r.minY + 24, width: c.r.width, height: 22)) }
            if p.y > c.r.minY + 55 { return InlineEditor.open(in: self, CGRect(x: c.r.minX, y: c.r.minY + 56, width: c.r.width, height: 17), q.text(v)) { t in if let n = q.parse(t) { self.s.edit(q.name) { $0[self.id]?.inserts[self.slot]?.params[c.i] = n } } } }
            if ev.clickCount == 2 || ev.modifierFlags.contains(.option) { return s.edit(q.name) { $0[self.id]?.inserts[self.slot]?.params[c.i] = q.def } }
            s.begin(q.name); var n = q.norm(v), last = p; drag = { [unowned self] z, e in n = max(0, min(1, n + (last.y - z.y + (z.x - last.x) * 0.5) / (e.modifierFlags.contains(.command) ? 1200 : 180))); last = z; set(c.i, q.value(n)) }; return } }
    }
    private func dist(_ a: CGPoint, _ b: CGPoint) -> CGFloat { hypot(a.x - b.x, a.y - b.y) }
    override func mouseDragged(with e: NSEvent) { drag?(convert(e.locationInWindow, from: nil), e) }; override func mouseUp(with e: NSEvent) { drag = nil; s.end() }
    override func scrollWheel(with ev: NSEvent) {
        let p = convert(ev.locationInWindow, from: nil), d = ev.scrollingDeltaY * (ev.hasPreciseScrollingDeltas ? 0.004 : 0.04); guard let ins, d != 0 else { return }; var i: Int?
        if graph.contains(p), spec.bandQ >= 0, spec.bandCount > 0 { i = spec.bandBase + band * spec.bandStride + spec.bandQ } else { for g in groups { for c in g.cells where c.r.contains(p) && !spec.params[c.i].isChoice && !spec.params[c.i].isToggle { i = c.i } } }; if let i { s.edit(spec.params[i].name) { $0[self.id]?.inserts[self.slot]?.params[i] = self.spec.params[i].value(self.spec.params[i].norm(ins.params[i]) + d) } }
    }
    override func rightMouseDown(with ev: NSEvent) {
        let p = convert(ev.locationInWindow, from: nil); guard let t = s.project[id] else { return }; var tg: AutoTarget? = bypassR.contains(p) ? .bypass(slot) : nil; for g in groups { for c in g.cells where c.r.contains(p) { tg = .param(slot, c.i) } }; guard let tg, t.canAutomate(tg) else { return }
        NSMenu(items: [ActionItem("Show \(t.title(tg)) Automation") { self.s.update { $0[self.id]?.autoView = tg }; AppDelegate.shared.editPage() }, ActionItem("Clear \(t.title(tg)) Automation", enabled: t.lane(tg) != nil) { self.s.edit("Clear Automation") { $0[self.id]?.setLane(tg, []) } }]).pop(self, CGRect(origin: p, size: .zero))
    }
    private func keys() { let cur = ins?.key; let c = s.project.strips.filter { $0.id != id && $0.kind.hasAudio && $0.kind != .master }; NSMenu(items: [ActionItem("Internal", on: cur == nil) { self.s.edit("Key") { $0[self.id]?.inserts[self.slot]?.key = nil } }, .separator()] + c.map { t in ActionItem(t.name, on: cur == t.id, enabled: s.canRoute(t.id, id)) { self.s.edit("Key") { $0[self.id]?.inserts[self.slot]?.key = t.id } } }).pop(self, keyR) }
    private func presets() {
        let d = UserDefaults.standard, k = "presets." + spec.uid, all = d.dictionary(forKey: k) as? [String: [Double]] ?? [:]; let load = { (v: [Float]) in self.s.edit("Load Preset") { p in if v.count == self.spec.params.count { p[self.id]?.inserts[self.slot]?.params = v } } }
        NSMenu(items: [ActionItem("Default") { load(self.spec.params.map(\.def)) }, .separator()] + all.keys.sorted().map { n in ActionItem(n) { load(all[n]!.map(Float.init)) } } + [.separator(), ActionItem("Save Preset…") { let a = NSAlert(); a.messageText = "Save preset"; let f = NSTextField(frame: CGRect(x: 0, y: 0, width: 240, height: 24)); f.placeholderString = "Preset name"; a.accessoryView = f; a.addButton(withTitle: "Save"); a.addButton(withTitle: "Cancel"); a.window.initialFirstResponder = f; if a.runModal() == .alertFirstButtonReturn, !f.stringValue.isEmpty { var q = all; q[f.stringValue] = (self.ins?.params ?? []).map(Double.init); d.set(q, forKey: k) } }] + (all.isEmpty ? [] : [.sub("Delete Preset", all.keys.sorted().map { n in ActionItem(n) { var q = all; q[n] = nil; d.set(q, forKey: k) } })])).pop(self, presetR)
    }
    private func loadIR() {
        let o = NSOpenPanel(); o.allowedContentTypes = [.audio]; o.message = "Choose an impulse response"; guard o.runModal() == .OK, let u = o.url else { return }
        do { let f = try IRImport.run(u, into: s.audioFolder!, rate: s.project.rate); s.edit("Load IR") { $0[self.id]?.inserts[self.slot]?.impulse = f; $0[self.id]?.inserts[self.slot]?.params[0] = 7 } } catch { warn("That impulse response couldn't be loaded", error.localizedDescription) }
    }
}
