import AppKit
import AVFoundation
import SwiftUI
import UniformTypeIdentifiers
import TPEngine

/// From here on, the song goes at this tempo. A beat always lands exactly on the mark.
struct TempoMark: Codable, Equatable, Identifiable {
    var id = UUID(), at: Int64 = 0, bpm = 120.0, beats = 4
    var beat: Int?               // which beat of the bar the mark is on; nil is the first
    var glide: Bool?             // move smoothly to the next mark's tempo
    static let first = TempoMark(id: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!)
    static let range = 20.0...400.0
    static func text(_ b: Double) -> String { let r = (b * 10).rounded() / 10; return r == r.rounded() ? String(format: "%.0f", r) : String(format: "%.1f", r) }
}
struct ClickSetup: Codable, Equatable {
    enum Count: Int, Codable, CaseIterable { case none, one, two, halves, four
        var title: String { ["None", "1 bar", "2 bars", "2 bars, slow then quick (1, 2, 1 2 3 4)", "4 bars"][rawValue] }; var bars: Int { [0, 1, 2, 2, 4][rawValue] } }
    var on = false, sound = ClickSound.builtIn[0], accent = true, split = 1, count = Count.none, countPlay = false
}
struct Beat: Equatable { var at: Int64, beat: Int }

extension Project {
    var marks: [TempoMark] { tempo.flatMap { $0.isEmpty ? nil : $0 } ?? [.first] }
    var clicker: ClickSetup { get { click ?? ClickSetup() } set { click = newValue } }
    var clickTrack: Strip? { strips.first { $0.click == true } }
    func markIndex(_ at: Int64) -> Int { max(0, (marks.firstIndex { $0.at > at } ?? marks.count) - 1) }
    func bpm(_ at: Int64) -> Double { let m = marks, i = markIndex(at), a = m[i]; guard a.glide == true, i + 1 < m.count else { return a.bpm }; let u = max(0, min(1, Double(at - a.at) / Double(max(1, m[i + 1].at - a.at)))); return a.bpm + (m[i + 1].bpm - a.bpm) * u }
    /// Every beat from the start of the timeline up to `end`.
    func beats(to end: Int64) -> [Beat] {
        let m = marks, limit = 200_000; var o: [Beat] = []; let p0 = 60 / m[0].bpm * rate
        var k = 1; while Double(m[0].at) - Double(k) * p0 >= -0.5, k < limit { o.append(Beat(at: max(0, Int64((Double(m[0].at) - Double(k) * p0).rounded())), beat: (((m[0].beat ?? 0) - k) % m[0].beats + m[0].beats) % m[0].beats)); k += 1 }; o.reverse()
        for (i, a) in m.enumerated() where a.at < end {
            let per = 60 / a.bpm * rate, add = { (j: Int, x: Double) in o.append(Beat(at: a.at + Int64(x.rounded()), beat: ((a.beat ?? 0) + j) % a.beats)) }
            guard i + 1 < m.count else { var j = 0; while Double(a.at) + Double(j) * per < Double(end), o.count < limit { add(j, Double(j) * per); j += 1 }; break }
            let len = Double(m[i + 1].at - a.at), b2 = m[i + 1].bpm
            if a.glide == true {   // a whole number of beats, so it arrives on the beat
                let t = len / rate, p = (a.bpm + b2) / 2 * t / 60, n = max(1, Int(p.rounded())), q = (b2 - a.bpm) / (2 * t)
                for j in 0..<n where o.count < limit { let c = 60 * Double(j) * p / Double(n), x = abs(q) < 1e-9 ? c / a.bpm : (-a.bpm + max(0, a.bpm * a.bpm + 4 * q * c).squareRoot()) / (2 * q); add(j, x * rate) }
            } else { let p = len / per, r = p.rounded(), fits = r >= 1 && abs(p - r) < 0.08, n = fits ? Int(r) : max(1, Int((p - 0.5).rounded(.up))); for j in 0..<n where o.count < limit { add(j, fits ? len * Double(j) / r : Double(j) * per) } }
        }
        return o
    }
    func clicks(to end: Int64) -> [TPClickHit] {
        let b = beats(to: end), c = clicker; var o: [TPClickHit] = []; o.reserveCapacity(b.count * c.split)
        for (i, x) in b.enumerated() { o.append(TPClickHit(at: x.at, kind: c.accent && x.beat == 0 ? 0 : 1)); if c.split > 1, i + 1 < b.count { for q in 1..<c.split { o.append(TPClickHit(at: x.at + (b[i + 1].at - x.at) * Int64(q) / Int64(c.split), kind: 2)) } } }
        return o
    }
    /// The count-off for starting at `at`, and how long it lasts.
    func countOff(_ at: Int64) -> ([TPClickHit], Int64) {
        let c = clicker, a = marks[markIndex(at)], per = 60 / bpm(at) * rate, n = c.count.bars * a.beats, half = c.count == .halves && a.beats % 2 == 0 && a.beats > 2
        return ((0..<n).filter { !half || $0 >= a.beats || $0 % (a.beats / 2) == 0 }.map { TPClickHit(at: Int64((Double($0) * per).rounded()), kind: c.accent && $0 % a.beats == 0 ? 0 : 1) }, Int64((Double(n) * per).rounded()))
    }
    func nearestBeat(_ at: Int64) -> Int64 { let b = beats(to: at + Int64(rate * 4)); return b.min { abs($0.at - at) < abs($1.at - at) }?.at ?? at }
    mutating func setMark(_ id: UUID, _ f: (inout TempoMark) -> Void) { var m = marks; guard let i = m.firstIndex(where: { $0.id == id }) else { return }; f(&m[i]); m[i].bpm = max(TempoMark.range.lowerBound, min(TempoMark.range.upperBound, m[i].bpm)); m[i].beats = max(1, min(16, m[i].beats)); m[i].at = max(0, m[i].at); if let b = m[i].beat { m[i].beat = (b % m[i].beats + m[i].beats) % m[i].beats }; m.sort { $0.at < $1.at }; tempo = m }
    /// Starts a tempo change here, on the nearest beat. Returns its id.
    @discardableResult mutating func addMark(_ at: Int64, bpm b: Double? = nil, snap: Bool = true) -> UUID {
        let p = snap ? nearestBeat(at) : at; if let e = marks.first(where: { abs($0.at - p) < Int64(rate * 0.03) }) { if let b { setMark(e.id) { $0.bpm = b } } else if tempo == nil { tempo = marks }; return e.id }
        let n = TempoMark(at: p, bpm: b ?? bpm(p), beats: marks[markIndex(p)].beats); tempo = (marks + [n]).sorted { $0.at < $1.at }; return n.id
    }
}

/// Click sounds made here, plus any the user brings in.
enum ClickSound {
    static let builtIn = ["Wood Block", "Beep", "Cowbell", "Sticks", "Clave", "Hi-Hat", "Tick"]
    static var folder: URL { (SelfCheck.isCheck ? FileManager.default.temporaryDirectory.appendingPathComponent("thruput-check-\(getpid())") : FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Thruput")).appendingPathComponent("Click Sounds") }
    static var imported: [String] { ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).filter { !$0.hasPrefix(".") }.sorted() }
    static func title(_ n: String) -> String { builtIn.contains(n) ? n : (n as NSString).deletingPathExtension }
    static func add(_ u: URL) throws -> String { _ = try read(u, 48000); try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true); let to = folder.appendingPathComponent(u.lastPathComponent); if to.standardizedFileURL != u.standardizedFileURL { if FileManager.default.fileExists(atPath: to.path) { try FileManager.default.removeItem(at: to) }; try FileManager.default.copyItem(at: u, to: to) }; return u.lastPathComponent }
    /// The first second of a file, from where its sound begins, as loud as the built-in ones.
    static func read(_ u: URL, _ rate: Double) throws -> [Float] {
        let f = try AVAudioFile(forReading: u), n = AVAudioFrameCount(min(f.length, Int64(f.processingFormat.sampleRate * 5))); guard n > 0, let b = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: n) else { throw DrumFix.Problem("There is no audio in that file.") }; try f.read(into: b, frameCount: n)
        let ch = Int(f.processingFormat.channelCount), m = (0..<Int(b.frameLength)).map { i in (0..<ch).reduce(Float(0)) { $0 + b.floatChannelData![$1][i] } / Float(ch) }, top = m.reduce(0) { max($0, abs($1)) }; guard top > 1e-4 else { throw DrumFix.Problem("That file is silent.") }
        let a = m.firstIndex { abs($0) > top * 0.02 }!, step = f.processingFormat.sampleRate / rate, len = min(Int(rate), Int(Double(m.count - a) / step)), fade = Int(rate * 0.01)
        return (0..<len).map { i in let x = Double(i) * step, k = a + Int(x), t = Float(x - x.rounded(.down)); return (m[k] * (1 - t) + (k + 1 < m.count ? m[k + 1] : 0) * t) * 0.5 / top * min(1, Float(len - i) / Float(fade)) }
    }
    static func missing(_ n: String) -> Bool { !builtIn.contains(n) && !imported.contains(n) }
    /// kind: 0 first beat of the bar, 1 other beats, 2 in between.
    static func make(_ name: String, _ kind: Int, _ rate: Double) -> [Float] {
        let amp: Float = [0.5, 0.36, 0.2][kind]; if !builtIn.contains(name), let x = try? read(folder.appendingPathComponent(name), rate) { return x.map { $0 * amp / 0.5 } }
        let up = [1.35, 1, 0.84][kind]; var seed: UInt32 = 12345, last = 0.0; func noise() -> Double { seed = seed &* 1664525 &+ 1013904223; let v = Double(seed) / Double(UInt32.max) * 2 - 1; defer { last = v }; return (v - last) * 0.5 }
        let len: Double, f: (Double) -> Double; let s = { (hz: Double, t: Double) in sin(2 * .pi * hz * t) }
        switch builtIn.contains(name) ? name : builtIn[0] {
        case "Beep": len = 0.06; f = { t in s(880 * (kind == 0 ? 2 : kind == 1 ? 1 : 0.75), t) * min(1, t / 0.001) * min(1, (0.06 - t) / 0.015) }
        case "Cowbell": len = 0.25; f = { t in let q = { (h: Double) in s(h, t) + s(h * 3, t) / 3 + s(h * 5, t) / 5 }; return (q(540 * up) + q(800 * up)) * 0.5 * exp(-t / 0.055) }
        case "Sticks": len = 0.06; f = { t in (noise() * 0.9 * exp(-t / 0.004) + s(2900 * up, t) * 0.7 * exp(-t / 0.007)) }
        case "Clave": len = 0.15; f = { t in s(2450 * up, t) * exp(-t / 0.022) }
        case "Hi-Hat": len = 0.2; f = { t in noise() * exp(-t / (kind == 0 ? 0.05 : 0.022)) }
        case "Tick": len = 0.03; f = { t in s(3600 * up, t) * exp(-t / 0.0025) }
        default: len = 0.12; f = { t in (s(1150 * up, t) * exp(-t / 0.016) + 0.5 * s(2.71 * 1150 * up, t) * exp(-t / 0.006) + noise() * 0.3 * exp(-t / 0.002)) } }
        let x = (0..<Int(len * rate)).map { f(Double($0) / rate) }, top = x.reduce(1e-6) { max($0, abs($1)) }; return x.map { Float($0 / top) * amp }
    }
}

extension Session {
    /// Turns the click on or off, making its channel the first time.
    func toggleClick() { let on = !project.clicker.on; edit(on ? "Click On" : "Click Off") { $0.clicker.on = on; if on { $0.addClickTrack() } } }
    func addClick() { if let t = project.clickTrack { selectedStrips = [t.id] } else { edit("Add Click Channel") { $0.addClickTrack(); $0.clicker.on = true }; if let t = project.clickTrack { selectedStrips = [t.id] } } }
    func setClick(_ name: String, _ f: (inout ClickSetup) -> Void) { edit(name) { p in var c = p.clicker; f(&c); p.clicker = c; if c.on || c.count != .none { p.addClickTrack() } } }
    /// Sets the tempo in force at the playhead.
    func setTempo(_ b: Double) { let i = project.markIndex(position), id = project.marks[i].id; edit("Tempo") { $0.setMark(id) { $0.bpm = b } } }

    /// Follows the beat of some tracks and writes it as tempo changes, only where the tempo really moves.
    func followTempo(_ ids: [UUID], hint: Double = 0, beats per: Int, from a: Int64? = nil, to b: Int64? = nil, done: @escaping (Result<(changes: Int, low: Double, high: Double), Error>) -> Void) {
        let ts = ids.compactMap { project[$0] }.filter { !$0.clips.isEmpty }, c = ts.flatMap(\.clips), rate = project.rate; guard !c.isEmpty else { return done(.failure(DrumFix.Problem("Pick tracks with audio on them to follow."))) }
        let from = max(0, a ?? c.map(\.start).min()!), to = b ?? c.map(\.end).max()!; guard to - from > Int64(rate * 4) else { return done(.failure(DrumFix.Problem("There are fewer than four seconds of audio to follow."))) }; let e = ts.map { engineClips($0.clips) }, click = ts.allSatisfy { $0.name.localizedCaseInsensitiveContains("click") }
        let kicks = ts.filter { $0.name.localizedCaseInsensitiveContains("kick") }.map { engineClips($0.clips) }, kh = kicks.isEmpty || kicks.count == e.count ? nil : tp_beat_open(kicks.flatMap { $0 }, kicks.map { Int32($0.count) }, Int32(kicks.count), rate)
        let h = tp_beat_open(e.flatMap { $0 }, e.map { Int32($0.count) }, Int32(e.count), rate)!, whole = a == nil && b == nil
        DispatchQueue.global(qos: .userInitiated).async {
            defer { tp_beat_close(h); if let kh { tp_beat_close(kh) } }; let room = Int(Double(to - from) / 1500) + 16; var hits = [TPHit](repeating: TPHit(), count: room); let nh = Int(tp_beat_hits(h, from, to, click ? 0.5 : 0.35, &hits, Int32(room), nil, nil)); hits = Array(hits.prefix(nh))
            var bt = [Int64](repeating: 0, count: Int(Double(to - from) / rate * 5) + 64); let n = tp_beat_map(hits, Int32(hits.count), from, to, rate, hint, &bt, Int32(bt.count))
            guard n > Int32(per * 2) else { return DispatchQueue.main.async { done(.failure(DrumFix.Problem("No steady beat was found. Try the drums or a recorded click, or tap the tempo first."))) } }; bt = Array(bt.prefix(Int(n)))
            var low = hits; if let kh { var v = [TPHit](repeating: TPHit(), count: room); let m = Int(tp_beat_hits(kh, from, to, 0.35, &v, Int32(room), nil, nil)); if m > 8 { low = Array(v.prefix(m)) } }   // the kick says where bars start; the loudest hits are usually snares
            var power = [Float](repeating: 0, count: per), k = 0; for x in low { while k + 1 < bt.count, abs(bt[k + 1] - x.at) < abs(bt[k] - x.at) { k += 1 }; if abs(bt[k] - x.at) < Int64(rate * 0.05) { power[k % per] += x.strength } }; let phase = power.indices.max { power[$0] < power[$1] }!   // a first guess at beat one
            var ix = [Int32](repeating: 0, count: 4096), at = [Int64](repeating: 0, count: 4096); let m = Int(tp_tempo_fit(hits, Int32(hits.count), bt, n, Int32(per), Int32(phase), rate, &ix, &at, 4096))
            DispatchQueue.main.async { [self] in
                guard m > 1 else { return done(.failure(DrumFix.Problem("No steady beat was found."))) }
                var v = (0..<(m - 1)).map { i in TempoMark(at: max(0, at[i]), bpm: 60 * Double(ix[i + 1] - ix[i]) / (Double(at[i + 1] - at[i]) / rate), beats: per, beat: { $0 == 0 ? nil : $0 }(Int(ix[i] - ix[0]) % per)) }.filter { TempoMark.range.contains($0.bpm) }; guard !v.isEmpty else { return done(.failure(DrumFix.Problem("No steady beat was found."))) }
                let r = (v.count, v.map(\.bpm).min()!, v.map(\.bpm).max()!)
                if !whole { var later = project.marks.filter { $0.at >= to }; if later.first?.at != to { var x = project.marks[project.markIndex(to)]; x.id = UUID(); x.at = project.beats(to: to + Int64(rate * 8)).first { $0.at >= to }?.at ?? to; x.beat = nil; if later.first.map({ $0.at > x.at }) ?? true { later.insert(x, at: 0) } }; v = (project.tempo ?? []).filter { $0.at < from } + v + later }
                edit("Follow the Song's Tempo") { $0.tempo = v }; done(.success(r))
            }
        }
    }
    /// The likeliest thing to follow: a recorded click, else the drums, else what is selected, else everything.
    var tempoGuides: [(String, [UUID])] {
        var o: [(String, [UUID])] = []; let p = project; if let c = DrumFix.click(p) { o.append(("The recorded click (\(p[c]!.name))", [c])) }; let d = DrumFix.guess(p); if !d.isEmpty { o.append(("The drums (\(d.count) tracks)", d)) }
        let sel = p.strips.filter { selectedStrips.contains($0.id) && !$0.clips.isEmpty }.map(\.id); if !sel.isEmpty { o.append(("Selected tracks (\(sel.count))", sel)) }; let all = p.strips.filter { $0.kind == .track && !$0.clips.isEmpty }.map(\.id); if !all.isEmpty { o.append(("Every track", all)) }; return o
    }
}
extension Project {
    mutating func moveMarker(_ id: UUID, _ at: Int64) { if let i = markers.firstIndex(where: { $0.id == id }) { markers[i].at = at; markers.sort { $0.at < $1.at } } }
    /// Half or double time: the same beat counted slower or faster.
    mutating func scaleTempo(_ k: Double) { let m = marks; guard m.allSatisfy({ TempoMark.range.contains($0.bpm * k) }) else { return }; tempo = m.map { var x = $0; x.bpm *= k; x.beat = x.beat.map { Int(Double($0) * k) % x.beats }; return x } }
    mutating func shiftBar() { tempo = marks.map { var x = $0; x.beat = ((x.beat ?? 0) + x.beats - 1) % x.beats; return x } }
    mutating func addClickTrack() {
        guard clickTrack == nil, trackCount < Int(TP_MAX_TRACKS), strips.count < Int(TP_MAX_STRIPS) else { return }; var t = Strip(kind: .track, name: "Click"); t.click = true; t.color = 7; t.ownColor = true; t.fader = -6; strips.insert(t, at: strips.firstIndex { $0.kind == .aux || $0.kind == .master } ?? strips.count); normaliseOrder()
    }
}

/// Works out a tempo from taps on the T key.
final class TapTempo {
    static let shared = TapTempo(); private var taps: [(time: Double, at: Int64)] = [], id: UUID?
    func tap(now: Double = ProcessInfo.processInfo.systemUptime) {
        let s = Session.shared; guard s.folder != nil, !s.recording else { return NSSound.beep() }; var st = TPStatus(); tp_status(&st); let at = max(0, s.position - Int64(st.outLatency + st.mixLatency))   // what is being heard now
        if let l = taps.last, now - l.time > 2.5 || now - l.time < 0.1 || (taps.count > 2 && abs((now - l.time) / ((l.time - taps[0].time) / Double(taps.count - 1)) - 1) > 0.4) { taps = [] }; taps.append((now, at)); if taps.count > 16 { taps.removeFirst() }
        NotificationCenter.default.post(name: .transport, object: nil); if taps.count == 1 { id = nil }; guard taps.count >= 3 else { return }
        let n = Double(taps.count), mx = (n - 1) / 2, my = taps.map(\.time).reduce(0, +) / n, slope = taps.enumerated().reduce(0) { $0 + (Double($1.offset) - mx) * ($1.element.time - my) } / taps.indices.reduce(0) { $0 + pow(Double($1) - mx, 2) }; let b = (60 / slope * 10).rounded() / 10; guard TempoMark.range.contains(b) else { return }
        let fresh = id == nil; if fresh { id = s.project.marks[s.project.markIndex(s.position)].id }
        let apply = { [self] (p: inout Project) in let alone = p.marks.count == 1, rate = p.rate; p.setMark(id!) { m in m.bpm = b; if alone, s.playing { let per = 60 / b * rate, c = Double(taps[0].at) + taps.indices.map { Double(taps[$0].at - taps[0].at) - Double($0) * per }.reduce(0, +) / n; m.at = Int64((c - (c / (per * Double(m.beats))).rounded(.down) * per * Double(m.beats)).rounded()); m.beat = nil } } }   // tapped along with the music: line the beat up too
        if fresh { s.edit("Tap Tempo", apply) } else { s.update(apply) }
    }
    var active: Bool { taps.last.map { ProcessInfo.processInfo.systemUptime - $0.time < 0.15 } ?? false }
}

/// The click and count-off window.
final class ClickWindow: ObservableObject {
    static let shared = ClickWindow(); private var panel: NSPanel?; private var s: Session { .shared }
    @Published var source = 0; @Published var hint = ""; @Published var per = 4; @Published var loopOnly = false; @Published var working = false; @Published var said: String?; @Published var failed = false
    init() { NotificationCenter.default.addObserver(forName: .session, object: nil, queue: nil) { [unowned self] _ in if panel?.isVisible == true || SelfCheck.active { objectWillChange.send() } } }
    var view: some View { ClickPanel() }
    func open() {
        guard s.folder != nil else { return NSSound.beep() }; said = nil; source = 0; per = s.project.marks[0].beats; if SelfCheck.active { return }
        if panel == nil { let p = NSPanel(contentRect: .zero, styleMask: [.titled, .closable, .utilityWindow], backing: .buffered, defer: true); p.title = "Click and Count-Off"; p.isFloatingPanel = true; p.hidesOnDeactivate = true; p.isReleasedWhenClosed = false; p.contentViewController = NSHostingController(rootView: view); p.center(); panel = p }; panel!.makeKeyAndOrderFront(nil); objectWillChange.send()
    }
    func importSound() { let o = NSOpenPanel(); o.allowedContentTypes = [.audio]; o.message = "Pick a short sound. Only its first second is used."; if o.runModal() == .OK, let u = o.url { add(u) } }
    func add(_ u: URL) { do { let n = try ClickSound.add(u); s.setClick("Click Sound") { $0.sound = n }; s.reloadClickSound(); objectWillChange.send() } catch { warn("“\(u.lastPathComponent)” can't be used as a click", error.localizedDescription) } }
    private var sounding: NSSound?
    /// Plays one bar of the sound through the Mac's own output.
    func hear() {
        let r = 48000.0, c = s.project.clicker, m = s.project.marks[s.project.markIndex(s.position)], per = Int(60 / m.bpm * r); var x = [Float](repeating: 0, count: per * m.beats + Int(r / 2)); for b in 0..<m.beats { for q in 0..<c.split { for (i, v) in ClickSound.make(c.sound, q > 0 ? 2 : b == 0 && c.accent ? 0 : 1, r).enumerated() where b * per + q * per / c.split + i < x.count { x[b * per + q * per / c.split + i] += v } } }
        let u = FileManager.default.temporaryDirectory.appendingPathComponent("thruput-click-\(getpid()).wav"); guard let w = tp_writer_open(u.path, r, 24) else { return }; tp_writer_write(w, x, Int32(x.count)); tp_writer_close(w); sounding?.stop(); sounding = NSSound(contentsOf: u, byReference: false); sounding?.play()
    }
    func follow() {
        let g = s.tempoGuides; guard g.indices.contains(source), !working, !s.recording else { return NSSound.beep() }; working = true; said = nil; let p = s.project, h = Double(hint.replacingOccurrences(of: ",", with: ".")) ?? 0
        s.followTempo(g[source].1, hint: TempoMark.range.contains(h) ? h : 0, beats: per, from: loopOnly ? p.loopStart : nil, to: loopOnly ? p.loopEnd : nil) { [unowned self] r in working = false
            switch r { case .success(let v): failed = false; said = v.changes == 1 ? "Steady at \(TempoMark.text(v.low)) BPM. Turn the click on and listen along." : "\(v.changes) tempo changes, from \(TempoMark.text(v.low)) to \(TempoMark.text(v.high)) BPM. Turn the click on and listen along."; case .failure(let e): failed = true; said = e.localizedDescription } }
    }
}

struct ClickPanel: View {
    @ObservedObject private var w = ClickWindow.shared
    private var s: Session { .shared }; private var c: ClickSetup { s.project.clicker }
    private func bind<T>(_ n: String, _ k: WritableKeyPath<ClickSetup, T>) -> Binding<T> { Binding(get: { s.project.clicker[keyPath: k] }, set: { v in s.setClick(n) { $0[keyPath: k] = v } }) }
    private func mark<T>(_ m: TempoMark, _ n: String, _ get: @escaping (TempoMark) -> T, _ set: @escaping (inout TempoMark, T) -> Void) -> Binding<T> { Binding(get: { get(s.project.marks.first { $0.id == m.id } ?? m) }, set: { v in s.edit(n) { $0.setMark(m.id) { set(&$0, v) } } }) }
    private func clock(_ at: Int64) -> String { let t = Double(at) / s.project.rate; return String(format: "%d:%05.2f", Int(t) / 60, t.truncatingRemainder(dividingBy: 60)) }
    private var click: some View {
        Section("Click") {
            Toggle("Play the click", isOn: Binding(get: { c.on }, set: { if $0 != c.on { s.toggleClick() } }))
            LabeledContent("Sound") { HStack { Picker("", selection: bind("Click Sound", \.sound)) { ForEach(ClickSound.builtIn, id: \.self) { Text($0).tag($0) }; let own = ClickSound.imported; if !own.isEmpty { Divider(); ForEach(own, id: \.self) { Text(ClickSound.title($0)).tag($0) } }; if ClickSound.missing(c.sound) { Text("\(ClickSound.title(c.sound)) (missing)").tag(c.sound) } }.labelsHidden().frame(width: 170); Button("Hear It") { w.hear() }; Button("Import…") { w.importSound() } } }
            Toggle("Accent the first beat of each bar", isOn: bind("Click Accent", \.accent))
            Picker("Between beats", selection: bind("Click Subdivision", \.split)) { Text("Nothing").tag(1); Text("Eighth notes").tag(2); Text("Triplets").tag(3); Text("Sixteenth notes").tag(4) }
        }
    }
    private var count: some View {
        Section("Count-off") {
            Picker("Before recording", selection: bind("Count-Off", \.count)) { ForEach(ClickSetup.Count.allCases, id: \.self) { Text($0.title).tag($0) } }
            Toggle("Count off when I press play too", isOn: bind("Count-Off", \.countPlay)).disabled(c.count == .none)
        }
    }
    private var tempo: some View {
        Section("Tempo") {
            ScrollView { VStack(spacing: 6) { ForEach(s.project.marks) { m in HStack(spacing: 8) {
                Button(clock(m.at)) { s.locate(m.at) }.buttonStyle(.link).monospacedDigit().frame(width: 62, alignment: .leading)
                TextField("", value: mark(m, "Tempo", { ($0.bpm * 100).rounded() / 100 }, { $0.bpm = $1 }), format: .number).labelsHidden().frame(width: 62).multilineTextAlignment(.trailing); Text("BPM")
                Stepper(value: mark(m, "Beats per Bar", \.beats, { $0.beats = $1 }), in: 1...16) { Text("\((s.project.marks.first { $0.id == m.id } ?? m).beats) / bar").monospacedDigit().fixedSize() }.fixedSize(); Spacer(minLength: 0)
                Toggle("Glide", isOn: mark(m, "Glide", { $0.glide == true }, { $0.glide = $1 ? true : nil })).toggleStyle(.checkbox).disabled(m.id == s.project.marks.last?.id).help("Speed up or slow down smoothly until the next tempo.")
                Button { s.edit("Delete Tempo Change") { p in p.tempo = p.marks.filter { $0.id != m.id } } } label: { Image(systemName: "minus.circle") }.buttonStyle(.borderless).disabled(s.project.marks.count < 2)
            } } }.textFieldStyle(.roundedBorder) }.frame(height: min(150, CGFloat(s.project.marks.count) * 30 + 2))
            HStack { Button("Add at Playhead") { s.edit("Add Tempo Change") { $0.addMark(self.s.position) } }; Button("÷2") { s.edit("Half Time") { $0.scaleTempo(0.5) } }; Button("×2") { s.edit("Double Time") { $0.scaleTempo(2) } }; Button("Move Beat 1") { s.edit("Move Beat 1") { $0.shiftBar() } }.help("If the accent falls on the wrong beat, press until it lands on one."); Spacer(); Text("Tap T for tempo").foregroundStyle(.secondary) }.controlSize(.small)
        }
    }
    private var follow: some View {
        Section("Follow the song") {
            let g = s.tempoGuides
            if g.isEmpty { Text("Record or import the song first. Thruput can then match the click to it.").foregroundStyle(.secondary) } else {
                Picker("Listen to", selection: $w.source) { ForEach(g.indices, id: \.self) { Text(g[$0].0).tag($0) } }
                LabeledContent("Roughly") { HStack { TextField("", text: $w.hint, prompt: Text("Automatic")).labelsHidden().frame(width: 84).multilineTextAlignment(.trailing); Text("BPM"); Button("Use \(TempoMark.text(s.project.bpm(s.position)))") { w.hint = TempoMark.text(s.project.bpm(s.position)) }.controlSize(.small).help("The tempo at the playhead. Tap T along with the song to set it.") } }
                Stepper("Beats per bar: \(w.per)", value: $w.per, in: 2...12)
                if s.project.loopEnd > s.project.loopStart { Toggle("Only the loop range", isOn: $w.loopOnly) }
                HStack { if let t = w.said { Text(t).font(.callout).foregroundStyle(w.failed ? Color(Theme.mute) : Color(Theme.green)) }; Spacer(); if w.working { ProgressView().controlSize(.small) }; Button("Follow the Song") { w.follow() }.disabled(w.working) }
            }
        }
    }
    var body: some View { Form { click; count; tempo; follow }.formStyle(.grouped).scrollDisabled(true).frame(width: 500).fixedSize(horizontal: false, vertical: true) }
}
