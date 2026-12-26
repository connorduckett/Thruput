import AppKit
import TPEngine

/// A spot on a plugin's screen that can be dragged; `set` turns a point into parameter values.
struct Grip { let r: CGRect, name: String, set: (CGPoint) -> [(Int, Float)] }

/// What an offline copy of the plugin did to a test signal, reduced to what the screen shows.
struct ProbeResult { var a: [Float] = [], b: [Float] = [], seconds = 0.0, note = "" }

/// The screens that make a plugin look like what it does. Curves, tails and echoes come from the engine itself, never from a drawing of them.
extension PluginView {
    enum Screen { case plain, comp, needle, deess, transient, pump, rider, limiter, bands5, bass, exciter, drive, verb, echo, voices, flyby, comb, lfo, pedals, suite, stereo, tune }
    static func screen(_ s: PluginSpec) -> Screen {
        switch s.uid {
        case "busglue", "diodecomp", "hybridcomp": return .needle
        case "deess", "deessheritage", "deessrelative": return .deess
        case "transient": return .transient
        case "onepump": return .pump
        case "vocalrider": return .rider
        case "peaklimit1", "peaklimit2": return .limiter
        case "multilimit", "multilimitll": return .bands5
        case "psychobass", "heritagebass", "subair", "deepsub": return .bass
        case "bandexciter": return .exciter
        case "onedrive", "tonewarmth", "retrolofi", "amproom", "quickamps": return .drive
        case "hybriddelay", "tapdelay6": return .echo
        case "doubler", "harmonizer": return .voices
        case "flyby": return .flyby
        case "riddle", "motionfilter", "tapeflanger": return .comb
        case "modtrio": return .lfo
        case "stompboard": return .pedals
        case "acousticsuite", "drumsuite", "keyssuite": return .suite
        case "stereofield", "stereomaker": return .stereo
        case "vocaltune": return .tune
        default: return s.category == "Reverb" ? .verb : s.ui == Int32(TP_UI_COMP) ? .comp : .plain
        }
    }
    static func height(_ s: Screen) -> CGFloat { switch s { case .plain: return 0; case .pedals: return 176; case .lfo, .bass, .exciter, .suite, .comb: return 210; default: return 226 } }
    static func tint(_ s: PluginSpec) -> NSColor {
        switch s.category { case "Dynamics": return Theme.mute; case "Limiter": return Theme.solo; case "Harmonics": return Theme.strips[5]; case "Guitar": return Theme.strips[4]; case "Suites", "Stereo": return Theme.strips[3]; case "Reverb": return Theme.strips[1]; case "Delay": return Theme.strips[2]; case "Modulation": return Theme.strips[6]; default: return Theme.accent }
    }
    func index(_ n: String) -> Int? { spec.params.firstIndex { $0.name == n } }
    private func p(_ n: String) -> Float { index(n).flatMap { i in ins.map { $0.params[i] } } ?? 0 }
    private func clamp(_ x: CGFloat) -> CGFloat { max(0, min(1, x)) }
    private func label(_ s: String, _ r: CGRect, _ c: NSColor = Theme.dim, _ a: NSTextAlignment = .left) { Draw.text(s, r, Theme.font(10, .medium), c, a) }
    private func line(_ a: CGPoint, _ b: CGPoint, _ c: NSColor, _ w: CGFloat = 1, dash: Bool = false) { let q = NSBezierPath(); q.lineWidth = w; if dash { q.setLineDash([4, 4], count: 2, phase: 0) }; q.move(to: a); q.line(to: b); c.setStroke(); q.stroke() }
    private func trace(_ n: Int, _ r: CGRect, _ c: NSColor, _ w: CGFloat = 1.5, fill: NSColor? = nil, base: CGFloat? = nil, _ y: (Int) -> CGFloat) {
        guard n > 1 else { return }; let q = NSBezierPath(), x = { (i: Int) in r.minX + r.width * CGFloat(i) / CGFloat(n - 1) }; q.lineWidth = w; q.lineJoinStyle = .round; for i in 0..<n { let z = CGPoint(x: x(i), y: y(i)); i == 0 ? q.move(to: z) : q.line(to: z) }; c.setStroke()
        if let fill, let base { let f = q.copy() as! NSBezierPath; f.line(to: CGPoint(x: r.maxX, y: base)); f.line(to: CGPoint(x: r.minX, y: base)); f.close(); fill.setFill(); f.fill() }; q.stroke()
    }
    private func clip(_ r: CGRect, _ f: () -> Void) { NSGraphicsContext.saveGraphicsState(); NSBezierPath(rect: r).addClip(); f(); NSGraphicsContext.restoreGraphicsState() }

    /// Returns false when the plugin keeps its original display.
    func drawScreen(_ ins: Insert) -> Bool {
        let g = graph.insetBy(dx: 10, dy: 10), sq = CGRect(x: g.minX, y: g.minY, width: g.height, height: g.height), mw: CGFloat = 108, m = CGRect(x: g.maxX - mw, y: g.minY, width: mw, height: g.height), mid = CGRect(x: sq.maxX + 12, y: g.minY, width: m.minX - sq.maxX - 24, height: g.height)
        switch Self.screen(spec) {
        case .plain: return false
        case .comp: curve(sq); history(mid); meters(m)
        case .needle: curve(sq); needle(mid); meters(m)
        case .limiter: curve(sq, ceiling: index("Ceiling")); history(mid); meters(m)
        case .bands5: let b = CGRect(x: g.minX, y: g.minY, width: 170, height: g.height); fiveBands(b); history(CGRect(x: b.maxX + 12, y: g.minY, width: m.minX - b.maxX - 24, height: g.height)); meters(m)
        case .deess: sibilance(CGRect(x: g.minX, y: g.minY, width: m.minX - g.minX - sq.width - 24, height: g.height)); curve(sq.offsetBy(dx: m.minX - sq.width - 12 - sq.minX, dy: 0)); meters(m)
        case .rider: let f = CGRect(x: m.minX - 66, y: g.minY, width: 54, height: g.height); ride(CGRect(x: g.minX, y: g.minY, width: f.minX - g.minX - 12, height: g.height)); rideFader(f); meters(m)
        case .transient: hit(CGRect(x: g.minX, y: g.minY, width: m.minX - g.minX - 12, height: g.height)); meters(m)
        case .pump: pump(CGRect(x: g.minX, y: g.minY, width: m.minX - g.minX - 12, height: g.height)); meters(m)
        case .bass: low(g)
        case .exciter: exciter(g)
        case .drive: shape(sq); let r = CGRect(x: sq.maxX + 12, y: g.minY, width: g.maxX - sq.maxX - 12, height: g.height); spectrumBox(r)
        case .verb: tail(g)
        case .echo: echoes(g)
        case .voices: voices(g)
        case .flyby: flyby(g)
        case .comb: response(ins)
        case .suite: response(ins); let r = CGRect(x: graph.maxX - 44, y: graph.minY + 10, width: 14, height: graph.height - 34); gainBar(r, history.last ?? 0); label("Comp", CGRect(x: r.minX - 16, y: r.maxY + 2, width: 46, height: 14), Theme.dim, .center)
        case .lfo: lfos(g)
        case .pedals: pedals(g)
        case .stereo: stereo(g)
        case .tune: tune(g)
        }
        return true
    }

    // MARK: Dynamics

    /// Level in across, level out up, with the live level riding on the line.
    func curve(_ r: CGRect, ceiling: Int? = nil) {
        guard let ins else { return }; let lo: Float = spec.uid == "sourceexpander" || spec.uid == "quadlevel" || spec.uid == "trackstrip" || spec.uid == "heritagechannel" ? -80 : -60, x = { (d: Float) in r.minX + r.width * CGFloat((d - lo) / -lo) }, y = { (d: Float) in r.maxY - r.height * CGFloat((d - lo) / -lo) }
        Draw.fill(r, Theme.line, 3); clip(r) {
            for d in stride(from: lo + 10, to: 0, by: 10) { let c = Theme.strips[2].withAlphaComponent(Int(d) % 20 == 0 ? 0.42 : 0.2); Draw.fill(CGRect(x: x(d), y: r.minY, width: 1, height: r.height), c); Draw.fill(CGRect(x: r.minX, y: y(d), width: r.width, height: 1), c); if Int(d) % 20 == 0 { Draw.text("\(Int(d))", CGRect(x: r.minX + 3, y: y(d) - 12, width: 24, height: 11), Theme.mono(8), Theme.dim); Draw.text("\(Int(d))", CGRect(x: x(d) + 2, y: r.maxY - 12, width: 24, height: 11), Theme.mono(8), Theme.dim) } }
            line(CGPoint(x: r.minX, y: r.maxY), CGPoint(x: r.maxX, y: r.minY), Theme.faint.withAlphaComponent(0.5), 1, dash: true)
            if spec.uid == "dynone" && ins.params[6] > 0.5 || spec.category == "Channel" && p("Gate On") > 0.5 { upright(r, lo, index("Open") ?? index("Gate Thresh")!, Theme.green) }
            if let c = ceiling { let v = ins.params[c]; Draw.fill(CGRect(x: r.minX, y: y(v), width: r.width, height: 1.5), Theme.rec); grips.append(Grip(r: CGRect(x: r.minX, y: y(v) - 5, width: r.width * 0.45, height: 11), name: "Ceiling") { q in [(c, lo * Float((q.y - r.minY) / r.height))] }) }
            if let t = index("Threshold") ?? index("Comp") ?? index("High Level") { upright(r, lo, t, Theme.mute) }
            let n = Int(r.width); var a = (0...n).map { lo - lo * Float($0) / Float(n) }, o = [Float](repeating: 0, count: n + 1); tp_insert_transfer(e, sl, &a, &o, Int32(n + 1)); trace(n + 1, r, ins.bypass ? Theme.faint : .white, 2) { max(r.minY - 5, min(r.maxY + 5, y(o[$0]))) }
            if detector > lo, !ins.bypass { var d = min(0, detector), z: Float = 0; tp_insert_transfer(e, sl, &d, &z, 1); let c = CGPoint(x: x(d), y: max(r.minY + 5, min(r.maxY - 5, y(z)))); Draw.fill(CGRect(x: c.x - 8, y: c.y - 8, width: 16, height: 16), Theme.solo.withAlphaComponent(0.25), 8); Draw.fill(CGRect(x: c.x - 4.5, y: c.y - 4.5, width: 9, height: 9), Theme.solo, 4.5) }
        }
        Draw.stroke(r, Theme.slate, 3)
    }
    private func upright(_ r: CGRect, _ lo: Float, _ i: Int, _ c: NSColor) {
        let x = r.minX + r.width * CGFloat(max(0, min(1, (ins!.params[i] - lo) / -lo))); Draw.fill(CGRect(x: min(x, r.maxX - 2), y: r.minY, width: 2, height: r.height), c)
        grips.append(Grip(r: CGRect(x: x - 7, y: r.minY, width: 14, height: r.height), name: spec.params[i].name) { q in [(i, lo - lo * Float((q.x - r.minX) / r.width))] })
    }
    /// The last ten seconds: level in behind, level out in front, gain change hanging from the top.
    func history(_ r: CGRect) {
        Draw.fill(r, Theme.line, 3); clip(r) {
            let y = { (d: Float) in r.maxY - r.height * CGFloat(max(0, min(1, (d + 60) / 60))) }; trace(300, r, Theme.slate, 1, fill: Theme.slate.withAlphaComponent(0.45), base: r.maxY) { y(self.inp[$0]) }; trace(300, r, Theme.accent, 1, fill: Theme.accent.withAlphaComponent(0.35), base: r.maxY) { y(self.out[$0]) }
            let up = history.contains { $0 > 0.2 }, z = up ? r.midY : r.minY, k = r.height / (up ? 48 : 36); for d in [6, 12, 18, 24] as [CGFloat] where z + d * k < r.maxY - 16 { Draw.fill(CGRect(x: r.minX, y: z + d * k, width: r.width, height: 1), Theme.slate.withAlphaComponent(0.28)); Draw.text("-\(Int(d))", CGRect(x: r.maxX - 28, y: z + d * k - 12, width: 24, height: 11), Theme.mono(8), Theme.faint, .right) }
            trace(300, r, Theme.mute, 1.5, fill: Theme.mute.withAlphaComponent(0.4), base: z) { z - CGFloat(self.history[$0]) * k }
        }
        Draw.stroke(r, Theme.slate, 3); label("In", CGRect(x: r.minX + 8, y: r.maxY - 18, width: 20, height: 14), Theme.faint); label("Out", CGRect(x: r.minX + 26, y: r.maxY - 18, width: 26, height: 14), Theme.accent); label("Gain change", CGRect(x: r.minX + 52, y: r.maxY - 18, width: 90, height: 14), Theme.mute)
    }
    func gainBar(_ r: CGRect, _ v: Float) { Draw.fill(r, Theme.line, 2); let k = clamp(CGFloat(abs(v) / 24)); if v < 0 { Draw.fill(CGRect(x: r.minX, y: r.minY, width: r.width, height: r.height * k), Theme.mute, 2) } else if v > 0 { Draw.fill(CGRect(x: r.minX, y: r.maxY - r.height * k, width: r.width, height: r.height * k), Theme.green, 2) } }
    func meters(_ r: CGRect) {
        let w: CGFloat = 20, gap = (r.width - 3 * w) / 2, h = r.height - 34; for (i, n) in ["In", [.rider, .transient].contains(Self.screen(spec)) ? "Gain" : "GR", "Out"].enumerated() { let b = CGRect(x: r.minX + CGFloat(i) * (w + gap), y: r.minY + 16, width: w, height: h), v = i == 0 ? inLevel : i == 1 ? gain : outLevel
            label(n, CGRect(x: b.midX - 20, y: r.minY, width: 40, height: 14), Theme.dim, .center); if i == 1 { gainBar(b, v); for d in [6, 12, 18] { Draw.text("\(d)", CGRect(x: b.minX, y: b.minY + h * CGFloat(d) / 24 - 6, width: w, height: 12), Theme.mono(8), Theme.dim, .center) } } else { Draw.meter(b, v, hold: v) }
            Draw.text(i != 1 && v < -90 ? "-∞" : String(format: "%.1f", i == 1 && abs(v) < 0.05 ? 0 : v), CGRect(x: b.midX - 24, y: b.maxY + 3, width: 48, height: 13), Theme.mono(9), i == 1 ? Theme.mute : Theme.text, .center) }
    }
    /// Console-style gain reduction meter: rests at 0 on the right and swings left.
    func needle(_ r: CGRect) {
        face(r); let R = min(r.height * 1.02, (r.width / 2 - 18) / 0.69), c = CGPoint(x: r.midX, y: r.minY + 40 + R), a = { (d: Float) in (-90 + 42 - 84 * CGFloat(max(0, min(21, d))) / 20) * .pi / 180 }, at = { (t: CGFloat, k: CGFloat) in CGPoint(x: c.x + cos(t) * k, y: c.y + sin(t) * k) }, ink = NSColor(hex: 0x3A3226)
        clip(r) { let q = NSBezierPath(); q.lineWidth = 1.5; q.appendArc(withCenter: c, radius: R, startAngle: -132, endAngle: -48); ink.setStroke(); q.stroke(); for d in stride(from: Float(0), through: 20, by: 2) { let big = Int(d) % 4 == 0; line(at(a(d), R), at(a(d), R + (big ? 9 : 5)), ink, big ? 1.5 : 1); if big { let z = at(a(d), R + 18); Draw.text("\(Int(d))", CGRect(x: z.x - 12, y: z.y - 7, width: 24, height: 13), Theme.mono(10, .medium), ink, .center) } }
            line(at(a(-swing), R * 0.45), at(a(-swing), R + 3), NSColor(hex: 0xB23A2E), 2) }
        Draw.text("dB compression", CGRect(x: r.minX, y: r.maxY - 24, width: r.width, height: 16), Theme.font(10, .medium), ink, .center); Draw.stroke(r, Theme.line, 5, 2)
    }
    func face(_ r: CGRect) { NSGradient(starting: NSColor(hex: 0xF3E9CF), ending: NSColor(hex: 0xD9C9A2))!.draw(in: NSBezierPath(roundedRect: r, xRadius: 5, yRadius: 5), angle: 90) }
    /// Multiband screen: each band's room to move shaded from its gain to its range, with a bright bar where it is right now.
    func bands(_ ins: Insert) {
        let nb = spec.uid == "linearmulti" ? 5 : 4, P = ins.params, xs = (1..<nb).map { P[$0] }.sorted(), ed = [Float(20)] + xs + [20000], y = { (d: Float) in self.graph.midY - self.graph.height / 48 * CGFloat(max(-24, min(24, d))) }
        for b in 0..<nb { let k = nb + b * 6, c = Theme.strips[(b + 2) % 8], x0 = lx(ed[b], graph, 20, 20000), w = lx(ed[b + 1], graph, 20, 20000) - x0, on = P[k] > 0.5, g = P[k + 3], a = y(g), z = y(g + P[k + 2]); label("\(b + 1)", CGRect(x: x0, y: graph.minY + 4, width: w, height: 14), on ? c : Theme.faint, .center); guard on else { continue }
            Draw.fill(CGRect(x: x0 + 1, y: min(a, z), width: w - 2, height: max(1, abs(a - z))), c.withAlphaComponent(0.28)); Draw.fill(CGRect(x: x0 + 1, y: y(g + (ins.bypass ? 0 : meter(Int32(1 + b)))) - 2, width: w - 2, height: 4), c, 2)
            grips.append(Grip(r: CGRect(x: x0 + 8, y: z - 6, width: max(4, w - 16), height: 12), name: "Range") { [unowned self] q in [(k + 2, Float((graph.midY - q.y) / (graph.height / 48)) - g)] }); grips.append(Grip(r: CGRect(x: x0 + 8, y: a - 5, width: max(4, w - 16), height: 10), name: "Gain") { [unowned self] q in [(k + 3, Float((graph.midY - q.y) / (graph.height / 48)))] }) }
        for i in 1..<nb { freqGrip(graph, i, 20, 20000, Theme.faint) }
    }
    private func fiveBands(_ r: CGRect) { let w = (r.width - 32) / 5; for i in 0..<5 { let b = CGRect(x: r.minX + CGFloat(i) * (w + 8), y: r.minY + 16, width: w, height: r.height - 34), v = meter(Int32(1 + i)); label(["Low", "LoM", "Mid", "HiM", "High"][i], CGRect(x: b.minX - 4, y: r.minY, width: w + 8, height: 14), Theme.dim, .center); gainBar(b, v); Draw.text(String(format: "%.1f", abs(v) < 0.05 ? 0 : v), CGRect(x: b.minX - 6, y: b.maxY + 3, width: w + 12, height: 13), Theme.mono(9), Theme.mute, .center) } }
    private func sibilance(_ r: CGRect) {
        spectrumBox(r); let f = index("Freq")!, x = lx(p("Freq"), r, 20, 20000), k = clamp(CGFloat(-gain / 24)), z = CGRect(x: x, y: r.minY, width: r.maxX - x, height: r.height); Draw.fill(z, Theme.mute.withAlphaComponent(0.12)); Draw.fill(CGRect(x: x, y: r.minY, width: z.width, height: r.height * k), Theme.mute.withAlphaComponent(0.45)); freqGrip(r, f, 20, 20000, Theme.mute); label("Pulls down here", CGRect(x: max(r.minX + 4, x - 96), y: r.minY + 4, width: 90, height: 14), Theme.mute, .right)
    }
    private func ride(_ r: CGRect) {
        let t = index("Target")!, y = { (d: Float) in r.maxY - r.height * CGFloat(max(0, min(1, (d + 60) / 60))) }; Draw.fill(r, Theme.line, 3); clip(r) { trace(300, r, Theme.slate, 1, fill: Theme.slate.withAlphaComponent(0.45), base: r.maxY) { y(self.inp[$0]) }; line(CGPoint(x: r.minX, y: r.midY), CGPoint(x: r.maxX, y: r.midY), Theme.slate); trace(300, r, Theme.green, 2, fill: Theme.green.withAlphaComponent(0.25), base: r.midY) { r.midY - CGFloat(self.history[$0]) * r.height / 40 }; Draw.fill(CGRect(x: r.minX, y: y(p("Target")), width: r.width, height: 1.5), Theme.mute) }
        Draw.stroke(r, Theme.slate, 3); label("Target", CGRect(x: r.maxX - 56, y: y(p("Target")) - 15, width: 50, height: 14), Theme.mute, .right); label("Level in", CGRect(x: r.minX + 8, y: r.maxY - 18, width: 50, height: 14), Theme.faint); label("Ride", CGRect(x: r.minX + 58, y: r.maxY - 18, width: 40, height: 14), Theme.green); grips.append(Grip(r: CGRect(x: r.minX, y: y(p("Target")) - 6, width: r.width, height: 12), name: "Target") { q in [(t, -60 * Float((q.y - r.minY) / r.height))] })
    }
    private func rideFader(_ r: CGRect) {
        let y = { (d: Float) in r.midY - CGFloat(d) / 18 * (r.height / 2 - 14) }, c = r.midX; Draw.fill(CGRect(x: c - 3, y: r.minY, width: 6, height: r.height), Theme.line, 3); Draw.fill(CGRect(x: c - 3, y: y(p("Range Max")), width: 6, height: y(p("Range Min")) - y(p("Range Max"))), Theme.green.withAlphaComponent(0.4), 3)
        for d in [-12, -6, 0, 6, 12] as [Float] { Draw.fill(CGRect(x: c - 16, y: y(d), width: 8, height: 1), Theme.faint) }; let k = CGRect(x: c - 15, y: y(gain) - 11, width: 30, height: 22); NSGradient(starting: Theme.grey, ending: Theme.teal)!.draw(in: NSBezierPath(roundedRect: k, xRadius: 4, yRadius: 4), angle: 90); Draw.fill(CGRect(x: k.minX + 3, y: k.midY - 1, width: 24, height: 2), Theme.text)
    }

    // MARK: Test-signal screens

    var probeKind: Bool { [.verb, .echo, .drive, .transient, .pump].contains(Self.screen(spec)) }
    /// Redraws the test-signal picture when the settings have changed. The work runs off the main thread, one at a time.
    func refreshProbe() {
        guard probeKind, !probing, let ins, probed != ins.params || probedIR != ins.impulse, let h = tp_probe_new(e, sl) else { return }
        probing = true; probed = ins.params; probedIR = ins.impulse; let kind = Self.screen(spec), rate = s.project.rate, P = ins.params, secs: Double = { switch kind { case .verb: return min(12, max(1.5, Double(p("Time") + p("Decay") + p("Reverb")) * (spec.uid == "impulseverb" ? 0 : 1.3) + 1)) + (spec.uid == "impulseverb" ? 3 : 0); case .echo: return 6; case .drive: return 0.4; case .transient: return 0.6; default: return 4 * 60 / Double(max(20, P[1])) * 2 / pow(2, Double(P[2])) } }()
        nonisolated(unsafe) let box = h; DispatchQueue.global(qos: .userInitiated).async { let r = Self.runProbe(box, kind, rate, secs); DispatchQueue.main.async { [weak self] in guard let self else { return }; probe = r; probing = false; needsDisplay = true } }
    }
    nonisolated static func runProbe(_ h: UnsafeMutableRawPointer, _ kind: Screen, _ rate: Double, _ secs: Double) -> ProbeResult {
        let n = Int(secs * rate); var l = [Float](repeating: 0, count: n)
        switch kind { case .verb, .echo: l[0] = 1; case .pump: l = [Float](repeating: 1, count: n)
        case .drive: for i in 0..<n { l[i] = 0.5 * Float(sin(2 * .pi * 100 * Double(i) / rate)) }
        default: for i in Int(0.05 * rate)..<n { let t = Double(i) / rate - 0.05; l[i] = 0.5 * Float(sin(2 * .pi * 190 * t + 1) * exp(-t / 0.09) * min(1, t / 0.0015)) } }
        let dry = l; var r = l; tp_probe_run(h, &l, &r, Int32(n))
        func cols(_ x: [Float], _ k: Int, _ upTo: Int, rms: Bool) -> [Float] { (0..<k).map { c in let a = c * upTo / k, b = max(a + 1, (c + 1) * upTo / k); var m: Float = 0; for i in a..<min(b, x.count) { rms ? (m += x[i] * x[i]) : (m = max(m, abs(x[i]))) }; return rms ? (m / Float(b - a)).squareRoot() : m } }
        let nice = { (t: Double) -> Double in [0.25, 0.5, 1, 1.5, 2, 3, 4, 6, 8, 12].first { $0 >= t && $0 <= secs } ?? secs }
        switch kind {
        case .verb: let q = Int(0.02 * rate), k = n / q, e = zip(cols(l, k, k * q, rms: true), cols(r, k, k * q, rms: true)).map { max($0, $1) }, pk = max(1e-9, e.max() ?? 0), at = e.firstIndex(of: pk) ?? 0, end = e.lastIndex { $0 > pk / 1000 } ?? 0, T = nice(Double(end) * 0.02 + 0.1), c = Int(T * rate); let one = pk > 1e-6 && end + 2 < k; return ProbeResult(a: cols(l, 320, c, rms: true).map { 20 * log10(max(1e-6, $0 / pk)) }, b: cols(r, 320, c, rms: true).map { 20 * log10(max(1e-6, $0 / pk)) }, seconds: T, note: pk <= 1e-6 ? "" : one ? String(format: "Falls 60 dB in %.2f s", Double(end - at) * 0.02) : String(format: "Longer than %.0f s", secs))
        case .echo: let pk = max(1e-6, zip(l, r).reduce(Float(0)) { max($0, abs($1.0), abs($1.1)) }), end = (0..<n).last { abs(l[$0]) > pk / 30 || abs(r[$0]) > pk / 30 } ?? 0, T = nice(Double(end) / rate * 1.08 + 0.05), c = Int(T * rate); return ProbeResult(a: cols(l, 480, c, rms: false).map { 20 * log10(max(1e-6, $0 / pk)) }, b: cols(r, 480, c, rms: false).map { 20 * log10(max(1e-6, $0 / pk)) }, seconds: T)
        case .drive: let a = Int(0.3 * rate), m = Int(0.02 * rate); return ProbeResult(a: Array(dry[a..<a + m]), b: Array(l[a..<a + m]), seconds: 0.02)
        case .transient: return ProbeResult(a: cols(dry, 240, n, rms: false), b: cols(l, 240, n, rms: false), seconds: secs)
        default: return ProbeResult(a: cols(l, 320, n, rms: false), seconds: secs) }
    }
    private func timeGrid(_ r: CGRect, _ T: Double) { guard T > 0 else { return }; let st = [0.02, 0.05, 0.1, 0.25, 0.5, 1, 2].first { T / $0 <= 8 } ?? 2; for t in stride(from: st, to: T, by: st) { let x = r.minX + r.width * CGFloat(t / T); Draw.fill(CGRect(x: x, y: r.minY, width: 1, height: r.height), Theme.slate.withAlphaComponent(0.25)); Draw.text(t < 1 && st < 0.5 ? "\(Int(t * 1000 + 0.5)) ms" : String(format: st == 0.25 ? "%.2f s" : "%.1f s", t), CGRect(x: x + 3, y: r.maxY - 13, width: 44, height: 12), Theme.mono(8), Theme.faint) } }
    private func tail(_ r: CGRect) {
        let y = { (d: Float) in r.maxY - r.height * CGFloat(max(0, min(1, (d + 66) / 66))) }; Draw.fill(r, Theme.line, 3); clip(r) { timeGrid(r, probe.seconds); for d in [-20, -40, -60] as [Float] { Draw.fill(CGRect(x: r.minX, y: y(d), width: r.width, height: 1), Theme.slate.withAlphaComponent(0.3)); Draw.text("\(Int(d))", CGRect(x: r.minX + 3, y: y(d) - 12, width: 24, height: 11), Theme.mono(8), Theme.faint) }
            for (v, c) in [(probe.b, Theme.accent), (probe.a, tint)] { trace(v.count, r, c, 1.2, fill: c.withAlphaComponent(0.3), base: r.maxY) { y(v[$0]) } } }; Draw.stroke(r, Theme.slate, 3)
        label("Left", CGRect(x: r.maxX - 74, y: r.minY + 6, width: 30, height: 14), tint); label("Right", CGRect(x: r.maxX - 42, y: r.minY + 6, width: 34, height: 14), Theme.accent); Draw.text(probe.note, CGRect(x: r.maxX - 250, y: r.minY + 24, width: 240, height: 16), Theme.mono(11, .medium), Theme.text, .right); outDot(r)
    }
    private func outDot(_ r: CGRect) { let k = clamp(CGFloat((outLevel + 60) / 60)); Draw.fill(CGRect(x: r.maxX - 5, y: r.maxY - r.height * k, width: 4, height: r.height * k), Theme.green, 2) }
    private func echoes(_ r: CGRect) {
        Draw.fill(r, Theme.line, 3); clip(r) { timeGrid(r, probe.seconds); Draw.fill(CGRect(x: r.minX, y: r.midY, width: r.width, height: 1), Theme.slate); for (v, s, c) in [(probe.a, CGFloat(-1), tint), (probe.b, 1, Theme.accent)] { for (i, d) in v.enumerated() where d > -42 { let h = (r.height / 2 - 14) * CGFloat((d + 42) / 42); Draw.fill(CGRect(x: r.minX + r.width * CGFloat(i) / CGFloat(v.count), y: s < 0 ? r.midY - h : r.midY, width: 3, height: h), c, 1) } } }; Draw.stroke(r, Theme.slate, 3)
        label("Left", CGRect(x: r.maxX - 44, y: r.minY + 6, width: 34, height: 14), tint, .right); label("Right", CGRect(x: r.maxX - 44, y: r.maxY - 32, width: 34, height: 14), Theme.accent, .right); outDot(r)
    }
    private func shape(_ r: CGRect) {
        Draw.fill(r, Theme.line, 3); let pk = max(0.55, probe.b.map(abs).max() ?? 0), y = { (v: Float) in r.midY - CGFloat(v / pk) * (r.height / 2 - 18) }; clip(r) { Draw.fill(CGRect(x: r.minX, y: r.midY, width: r.width, height: 1), Theme.slate.withAlphaComponent(0.5)); trace(probe.a.count, r, Theme.faint, 1) { y(probe.a[$0]) }; trace(probe.b.count, r, tint, 2.5) { y(probe.b[$0]) } }; Draw.stroke(r, Theme.slate, 3); label("Clean", CGRect(x: r.minX + 8, y: r.minY + 4, width: 40, height: 14), Theme.faint); label("Driven", CGRect(x: r.minX + 46, y: r.minY + 4, width: 50, height: 14), tint)
    }
    private func hit(_ r: CGRect) {
        Draw.fill(r, Theme.line, 3); let pk = max(0.5, probe.b.max() ?? 0), y = { (v: Float) in r.maxY - CGFloat((v / pk).squareRoot()) * (r.height - 24) }; clip(r) { timeGrid(r, probe.seconds); trace(probe.a.count, r, Theme.faint, 1, fill: Theme.slate.withAlphaComponent(0.5), base: r.maxY) { y(probe.a[$0]) }; trace(probe.b.count, r, tint, 2, fill: tint.withAlphaComponent(0.22), base: r.maxY) { y(probe.b[$0]) } }; Draw.stroke(r, Theme.slate, 3)
        label("A drum hit going in", CGRect(x: r.maxX - 240, y: r.minY + 6, width: 110, height: 14), Theme.dim, .right); label("and coming out", CGRect(x: r.maxX - 124, y: r.minY + 6, width: 110, height: 14), tint); Draw.text(String(format: "Now %+.1f dB", abs(gain) < 0.05 ? 0 : gain), CGRect(x: r.maxX - 124, y: r.minY + 24, width: 110, height: 16), Theme.mono(11), Theme.text)
    }
    private func pump(_ r: CGRect) { Draw.fill(r, Theme.line, 3); let y = { (d: Float) in r.minY + 10 + (r.height - 20) * CGFloat(max(0, min(1, -d / 32))) }; clip(r) { timeGrid(r, probe.seconds); for d in [-6, -12, -18, -24] as [Float] { Draw.fill(CGRect(x: r.minX, y: y(d), width: r.width, height: 1), Theme.slate.withAlphaComponent(0.25)); Draw.text("\(Int(d))", CGRect(x: r.minX + 3, y: y(d) - 12, width: 24, height: 11), Theme.mono(8), Theme.faint) }; trace(probe.a.count, r, tint, 2, fill: tint.withAlphaComponent(0.25), base: r.maxY) { y(20 * log10(max(1e-5, probe.a[$0]))) }; line(CGPoint(x: r.minX, y: y(gain)), CGPoint(x: r.maxX, y: y(gain)), Theme.solo, 1, dash: true) }; Draw.stroke(r, Theme.slate, 3) }

    // MARK: Tone

    func lx(_ f: Float, _ r: CGRect, _ a: Float, _ b: Float) -> CGFloat { r.minX + r.width * CGFloat(log(f / a) / log(b / a)) }
    private func freqGrip(_ r: CGRect, _ i: Int, _ a: Float, _ b: Float, _ c: NSColor) { let x = lx(ins!.params[i], r, a, b); Draw.fill(CGRect(x: x - 1, y: r.minY, width: 2, height: r.height), c); grips.append(Grip(r: CGRect(x: x - 7, y: r.minY, width: 14, height: r.height), name: spec.params[i].name) { q in [(i, a * pow(b / a, Float((q.x - r.minX) / r.width)))] }) }
    func spectrumBox(_ r: CGRect, _ a: Float = 20, _ b: Float = 20000) {
        Draw.fill(r, Theme.line, 3); clip(r) { for f in [30, 50, 100, 200, 500, 1000, 2000, 5000, 10000] as [Float] where f > a && f < b { let x = lx(f, r, a, b); Draw.fill(CGRect(x: x, y: r.minY, width: 1, height: r.height), Theme.slate.withAlphaComponent(0.25)); Draw.text(f >= 1000 ? "\(Int(f / 1000))k" : "\(Int(f))", CGRect(x: x + 3, y: r.maxY - 13, width: 30, height: 12), Theme.mono(8), Theme.faint) }
            let v = spec_, n = 200; trace(n, r, tint, 1.2, fill: tint.withAlphaComponent(0.28), base: r.maxY) { i in let f = a * pow(b / a, Float(i) / Float(n - 1)), k = max(0, min(254.99, 255 * log(f / 20) / log(1000))), j = Int(k), d = v[j] + (v[j + 1] - v[j]) * (k - Float(j)); return r.maxY - r.height * CGFloat(max(0, min(1, (d + 90) / 90))) } }; Draw.stroke(r, Theme.slate, 3)
    }
    private func low(_ r: CGRect) {
        let sub = spec.uid == "subair" || spec.uid == "deepsub", f = ins!.params[0], a: Float = 20, b: Float = 1000; spectrumBox(r, a, b); let zone = { (lo: Float, hi: Float, db: Float, n: String, c: NSColor) in let x0 = self.lx(max(a, lo), r, a, b), x1 = self.lx(min(b, hi), r, a, b), h = r.height * CGFloat(max(0, min(1, (db + 60) / 72))) * 0.8; let z = CGRect(x: x0, y: r.maxY - h, width: x1 - x0, height: h); Draw.fill(z, c.withAlphaComponent(0.25), 3); Draw.fill(CGRect(x: x0, y: z.minY, width: z.width, height: 2), c); self.label(n, CGRect(x: x0 + 5, y: max(r.minY + 20, z.minY - 16), width: 150, height: 14), c) }
        if sub { zone(f * 0.25, f * 0.6, ins!.params[1], "One octave down", Theme.green); if spec.uid == "deepsub" { zone(20, f * 0.32, ins!.params[2], "Two down", Theme.strips[1]) } } else { zone(f * 1.1, f * 4.5, ins!.params[1], "Added harmonics", Theme.green) }
        freqGrip(r, 0, a, b, Theme.mute); let x = lx(f, r, a, b); label(sub ? "Listens below here" : "Bass below here", CGRect(x: x - 122, y: r.minY + 5, width: 114, height: 14), Theme.mute, .right)
    }
    private func exciter(_ r: CGRect) {
        spectrumBox(r); let xs = (2...5).map { ins!.params[$0] }.sorted(), ed = [Float(20)] + xs + [20000]; for i in 0..<4 { freqGrip(r, 2 + i, 20, 20000, Theme.faint) }
        for b in 0..<5 { let k = 6 + b * 2, v = ins!.params[k], z = CGRect(x: lx(ed[b], r, 20, 20000) + 2, y: 0, width: lx(ed[b + 1], r, 20, 20000) - lx(ed[b], r, 20, 20000) - 4, height: 0), y = r.maxY - 16 - (r.height - 40) * CGFloat(v / 10), c = Theme.strips[(b + 3) % 8]; Draw.fill(CGRect(x: z.minX, y: y, width: z.width, height: r.maxY - y), c.withAlphaComponent(0.3)); Draw.fill(CGRect(x: z.minX, y: y - 1, width: z.width, height: 3), c); label(["Low", "Low Mid", "Mid", "High Mid", "High"][b], CGRect(x: z.minX, y: r.minY + 4, width: z.width, height: 14), c, .center); grips.append(Grip(r: CGRect(x: z.minX + 8, y: y - 7, width: max(4, z.width - 16), height: 14), name: "Excite") { q in [(k, Float((r.maxY - 16 - q.y) / (r.height - 40)) * 10)] }) }
    }

    // MARK: Space and movement

    private func voices(_ r: CGRect) {
        let har = spec.uid == "harmonizer", n = har ? 3 : 4, base = har ? 3 : 5, st = har ? 6 : 5, top: Float = har ? 24 : 100, q = r.insetBy(dx: 34, dy: 16); Draw.fill(r, Theme.line, 3); for k in [-1, -0.5, 0, 0.5, 1] as [CGFloat] { let y = q.midY - k * q.height / 2; Draw.fill(CGRect(x: r.minX, y: y, width: r.width, height: 1), Theme.slate.withAlphaComponent(k == 0 ? 0.6 : 0.25)); Draw.text(String(format: "%+.0f", Float(k) * top), CGRect(x: r.minX + 3, y: y - 12, width: 30, height: 11), Theme.mono(8), Theme.faint) }; Draw.fill(CGRect(x: q.midX, y: r.minY, width: 1, height: r.height), Theme.slate.withAlphaComponent(0.4))
        label("Left", CGRect(x: r.minX + 34, y: r.maxY - 17, width: 40, height: 14)); label("Right", CGRect(x: r.maxX - 48, y: r.maxY - 17, width: 40, height: 14), Theme.dim, .right); label(har ? "semitones" : "cents", CGRect(x: r.minX + 34, y: r.minY + 3, width: 70, height: 14)); Draw.stroke(CGRect(x: q.midX - 24, y: q.midY - 10, width: 48, height: 20), Theme.text.withAlphaComponent(0.7), 4); label("Direct", CGRect(x: q.midX - 24, y: q.midY - 10, width: 48, height: 20), Theme.text, .center)
        for v in 0..<n { let o = base + v * st, P = ins!.params, on = P[o] > 0.5, pi = har ? 1 : 2, gi = har ? 3 : 1, pan = P[o + (har ? 5 : 4)], y = har ? P[o + 1] + P[o + 2] / 100 : P[o + 2], c = CGPoint(x: q.midX + CGFloat(pan / 100) * q.width / 2, y: q.midY - CGFloat(max(-top, min(top, y)) / top) * q.height / 2), R = 9 + 9 * CGFloat(max(0, (P[o + gi] + 40) / 46)), b = CGRect(x: c.x - R, y: c.y - R, width: 2 * R, height: 2 * R), col = Theme.strips[v + 3]
            line(CGPoint(x: q.midX, y: q.midY), c, col.withAlphaComponent(on ? 0.5 : 0.12), 1); Draw.fill(b, col.withAlphaComponent(on ? 0.95 : 0.22), R); Draw.text("\(v + 1)", b, Theme.font(11, .bold), on ? Theme.back : Theme.dim, .center); grips.append(Grip(r: b, name: "Voice \(v + 1)") { z in let k = -Float((z.y - q.midY) / (q.height / 2)) * top; return [(o + (har ? 5 : 4), Float((z.x - q.midX) / (q.width / 2)) * 100), (o + pi, har ? k.rounded() : k)] }) }; Draw.stroke(r, Theme.slate, 3)
    }
    private func flyby(_ r: CGRect) {
        Draw.fill(r, Theme.line, 3); let ear = CGPoint(x: r.midX, y: r.maxY - 34), half = p("Speed") * p("Time") / 2, d = p("Distance"), k = min((r.width / 2 - 30) / CGFloat(max(half, 1)), (r.height - 80) / CGFloat(max(d, 1)) * 1.0), y = ear.y - max(16, min(r.height - 60, CGFloat(d) * k)), hw = min(r.width / 2 - 24, CGFloat(half) * k), src = CGPoint(x: r.midX + (CGFloat(meter(1)) * 2 - 1) * hw, y: y)
        clip(r) { for i in 1...6 { let R = CGFloat(i) * 42, q = NSBezierPath(ovalIn: CGRect(x: ear.x - R, y: ear.y - R, width: 2 * R, height: 2 * R)); Theme.slate.withAlphaComponent(0.25).setStroke(); q.stroke() }; line(CGPoint(x: r.midX - hw, y: y), CGPoint(x: r.midX + hw, y: y), tint.withAlphaComponent(0.6), 2, dash: true); line(src, ear, Theme.solo.withAlphaComponent(0.5), 1); Draw.fill(CGRect(x: src.x - 9, y: src.y - 9, width: 18, height: 18), Theme.solo, 9); Draw.fill(CGRect(x: ear.x - 9, y: ear.y - 9, width: 18, height: 18), Theme.text, 9) }
        label("You", CGRect(x: ear.x - 30, y: ear.y + 10, width: 60, height: 14), Theme.text, .center); label(p("Direction") > 0.5 ? "Right to left" : "Left to right", CGRect(x: r.minX + 8, y: r.minY + 5, width: 120, height: 14), tint); Draw.text(String(format: "%.0f m away at its closest", d), CGRect(x: r.maxX - 190, y: r.minY + 5, width: 182, height: 14), Theme.font(10), Theme.dim, .right); Draw.stroke(r, Theme.slate, 3)
    }
    private func lfos(_ r: CGRect) {
        let h = (r.height - 16) / 3; for (i, n) in ["Volume", "Pitch", "Rotation"].enumerated() { let b = CGRect(x: r.minX, y: r.minY + CGFloat(i) * (h + 8), width: r.width, height: h), d = ins!.params[i * 3] / 100, f = ins!.params[i * 3 + 1], sh = Int(ins!.params[i * 3 + 2] + 0.5), c = Theme.strips[[4, 3, 6][i]]; Draw.fill(b, Theme.line, 3); Draw.fill(CGRect(x: b.minX, y: b.midY, width: b.width, height: 1), Theme.slate.withAlphaComponent(0.4))
            clip(b) { trace(500, b, c.withAlphaComponent(d > 0 ? 1 : 0.35), 2) { k in let t = Float(k) / 499 * 2 * f, u = t - t.rounded(.down), w: Float = sh == 0 ? sin(2 * .pi * u) : sh == 1 ? 4 * abs(u - 0.5) - 1 : sh == 2 ? 2 * u - 1 : u < 0.5 ? 1 : -1; return b.midY - CGFloat(w * d) * (b.height / 2 - 5) } }; Draw.stroke(b, Theme.slate, 3); label(n, CGRect(x: b.minX + 8, y: b.minY + 3, width: 80, height: 14), c); Draw.text(String(format: "%.2f Hz, 2 seconds shown", f), CGRect(x: b.maxX - 170, y: b.minY + 3, width: 162, height: 14), Theme.mono(9), Theme.dim, .right) }
    }
    private func pedals(_ r: CGRect) {
        let on = spec.params.indices.filter { spec.params[$0].isToggle }, w = (r.width - 8 * CGFloat(on.count - 1)) / CGFloat(on.count); for (n, i) in on.enumerated() { let b = CGRect(x: r.minX + CGFloat(n) * (w + 8), y: r.minY, width: w, height: r.height), lit = ins!.params[i] > 0.5, c = Theme.strips[[0, 4, 5, 6, 2, 3, 1][n % 7]]
            NSGradient(starting: c.blended(withFraction: lit ? 0.05 : 0.5, of: Theme.back)!, ending: c.blended(withFraction: lit ? 0.45 : 0.75, of: Theme.back)!)!.draw(in: NSBezierPath(roundedRect: b, xRadius: 8, yRadius: 8), angle: 90); Draw.stroke(b, Theme.line, 8, 2); let led = CGRect(x: b.midX - 5, y: b.minY + 14, width: 10, height: 10); if lit { Draw.fill(led.insetBy(dx: -5, dy: -5), Theme.rec.withAlphaComponent(0.35), 10) }; Draw.fill(led, lit ? Theme.rec : Theme.line, 5)
            Draw.text(spec.params[i].group, CGRect(x: b.minX + 3, y: b.minY + 38, width: w - 6, height: 18), Theme.font(12, .bold), lit ? Theme.back : Theme.text, .center); let f = CGRect(x: b.midX - 17, y: b.maxY - 52, width: 34, height: 34); Draw.fill(f, Theme.line, 17); NSGradient(starting: Theme.text, ending: Theme.slate)!.draw(in: NSBezierPath(ovalIn: f.insetBy(dx: 4, dy: 4)), angle: 90); switches.append((b, i)) }
    }
    /// The stereo picture: up is centre, sideways is width. `tap` is what the plugin puts out.
    func scope(_ g: CGRect) {
        Draw.fill(g, Theme.line, 4); clip(g) { line(CGPoint(x: g.midX, y: g.minY), CGPoint(x: g.midX, y: g.maxY), Theme.slate.withAlphaComponent(0.4)); line(CGPoint(x: g.minX, y: g.minY), CGPoint(x: g.maxX, y: g.maxY), Theme.slate.withAlphaComponent(0.4)); line(CGPoint(x: g.maxX, y: g.minY), CGPoint(x: g.minX, y: g.maxY), Theme.slate.withAlphaComponent(0.4)); let h = g.width / 2 - 2, q = NSBezierPath(); for i in stride(from: 0, to: 2048, by: 2) { let m = (tapL[2048 + i] + tapR[2048 + i]) * 0.707, d = (tapR[2048 + i] - tapL[2048 + i]) * 0.707, z = CGPoint(x: g.midX + CGFloat(max(-1, min(1, d))) * h, y: g.midY - CGFloat(max(-1, min(1, m))) * h); i == 0 ? q.move(to: z) : q.line(to: z) }; q.lineWidth = 0.7; Theme.green.withAlphaComponent(0.85).setStroke(); q.stroke() }; Draw.stroke(g, Theme.slate, 4)
    }
    private func stereo(_ r: CGRect) {
        let g = CGRect(x: r.minX, y: r.minY, width: r.height, height: r.height); scope(g); label("L", CGRect(x: g.minX + 5, y: g.minY + 3, width: 14, height: 14)); label("R", CGRect(x: g.maxX - 18, y: g.minY + 3, width: 14, height: 14)); let q = CGRect(x: g.maxX + 24, y: r.minY, width: r.maxX - g.maxX - 24, height: r.height), wide = CGFloat(spec.uid == "stereofield" ? p("Width") / 300 : p("Spread") / 100), rot = spec.uid == "stereofield" ? CGFloat(p("Rotation")) : 0, o = CGPoint(x: q.midX, y: q.maxY - 50), R = min(q.width / 2 - 10, q.height - 64), a = -90 + rot, h = max(1.5, wide * 90)
        let full = NSBezierPath(); full.appendArc(withCenter: o, radius: R, startAngle: 180, endAngle: 360); full.close(); Theme.line.setFill(); full.fill(); let f = NSBezierPath(); f.move(to: o); f.appendArc(withCenter: o, radius: R, startAngle: a - h, endAngle: a + h); f.close(); tint.withAlphaComponent(0.55).setFill(); clip(CGRect(x: q.minX, y: q.minY, width: q.width, height: o.y - q.minY)) { f.fill() }; Theme.slate.setStroke(); full.stroke(); label("Left", CGRect(x: o.x - R, y: o.y + 3, width: 40, height: 14)); label("Right", CGRect(x: o.x + R - 40, y: o.y + 3, width: 40, height: 14), Theme.dim, .right)
        var xy: Float = 0, xx: Float = 1e-9, yy: Float = 1e-9; for i in 2048..<4096 { xy += tapL[i] * tapR[i]; xx += tapL[i] * tapL[i]; yy += tapR[i] * tapR[i] }; let v = CGFloat(xy / (xx * yy).squareRoot()), b = CGRect(x: q.minX + 46, y: q.maxY - 14, width: q.width - 92, height: 8); label("Phase", CGRect(x: q.minX, y: b.minY - 3, width: 44, height: 14)); Draw.fill(b, Theme.line, 3); Draw.fill(CGRect(x: b.midX + b.width / 2 * v - 4, y: b.minY - 3, width: 8, height: 14), v < 0 ? Theme.rec : Theme.green, 2); Draw.text(String(format: "%+.2f", v), CGRect(x: b.maxX + 6, y: b.minY - 3, width: 40, height: 14), Theme.mono(10), Theme.text)
    }
    private func tune(_ r: CGRect) {
        Draw.fill(r, Theme.line, 3); let heard = notes.filter { $0.0 > 0 }.map(\.0).sorted(), c = heard.isEmpty ? 60 : heard[heard.count / 2].rounded(), lo = c - 6.5, y = { (n: Float) in r.maxY - r.height * CGFloat((n - lo) / 13) }, key = Int(p("Key") + 0.5), mask = [0xFFF, 0xAB5, 0x5AD, 0x295, 0x4A9][Int(p("Scale") + 0.5)]
        clip(r) { for n in Int(c) - 6...Int(c) + 6 { let inKey = mask >> (((n - key) % 12 + 12) % 12) & 1 == 1, b = CGRect(x: r.minX, y: y(Float(n) + 0.5), width: r.width, height: r.height / 13); Draw.fill(b.insetBy(dx: 0, dy: 0.5), inKey ? Theme.panel : Theme.line); Draw.text(note(Float(n)), CGRect(x: b.minX + 5, y: b.minY, width: 30, height: b.height), Theme.mono(9), inKey ? Theme.dim : Theme.faint.withAlphaComponent(0.5)) }
            for (k, col, w) in [(0, Theme.faint, CGFloat(1.5)), (1, Theme.green, 2.5)] { let q = NSBezierPath(); q.lineWidth = w; var pen = false; for (i, n) in notes.enumerated() { let v = k == 0 ? n.0 : n.1; if n.0 <= 0 { pen = false; continue }; if i > 0, abs(n.0 - notes[i - 1].0) > 3 { pen = false }; let z = CGPoint(x: r.minX + 36 + (r.width - 36) * CGFloat(i) / CGFloat(notes.count - 1), y: y(v)); pen ? q.line(to: z) : q.move(to: z); pen = true }; col.setStroke(); q.stroke() } }; Draw.stroke(r, Theme.slate, 3)
        label("Sung", CGRect(x: r.maxX - 90, y: r.minY + 5, width: 34, height: 14), Theme.dim); label("Tuned", CGRect(x: r.maxX - 50, y: r.minY + 5, width: 44, height: 14), Theme.green); let on = (notes.last?.0 ?? 0) > 0; Draw.text(on ? String(format: "%@   correcting %+.0f cents", note(meter(2)), meter(4)) : heard.isEmpty ? "Waiting for a single note" : "", CGRect(x: r.minX + 42, y: r.minY + 5, width: 260, height: 16), Theme.mono(11, .medium), Theme.text)
    }
}
