import AppKit
import SwiftUI
import TPEngine

/// How to tighten a drum performance.
struct DrumSettings: Equatable {
    enum Tempo: Hashable { case steady, follow, click(UUID) }
    static let grids: [(name: String, perBeat: Int)] = [("1/4", 1), ("1/8", 2), ("1/8 triplet", 3), ("1/16", 4), ("1/16 triplet", 6), ("1/32", 8)]
    var grid = 3, tempo = Tempo.steady, bpm = 0.0        // bpm 0 = work it out
    var strength = 80.0, swing = 0.0, leave = 8.0        // %, %, ms
    var sensitivity = 35.0, pocket = true
}

/// Everything learned about a stretch of drums, and the cuts that would fix it.
struct DrumPlan {
    var tracks: [UUID], from: Int64, to: Int64, settings: DrumSettings, rate: Double
    var hits: [TPHit] = [], beats: [Int64] = [], targets: [Int64] = [], slices: [TPSlice] = [], bpm = 0.0, spread: Float = 0, pocket = 0.0
    var perBeat: Int { DrumSettings.grids[settings.grid].perBeat }
    func shift(_ i: Int) -> Int64 { let at = hits[i].at; var a = 0, b = slices.count; while a < b { let m = (a + b) / 2; if slices[m].at - slices[m].shift <= at + 48 { a = m + 1 } else { b = m } }; return a == 0 ? 0 : slices[a - 1].shift }
    /// Milliseconds each on-grid hit is off, before and after.
    var before: [Double] { hits.indices.compactMap { targets[$0] < 0 ? nil : abs(Double(targets[$0] - hits[$0].at)) / rate * 1000 } }
    var after: [Double] { hits.indices.compactMap { targets[$0] < 0 ? nil : abs(Double(targets[$0] - hits[$0].at - shift($0))) / rate * 1000 } }
    var moved: Int { hits.indices.reduce(0) { $0 + (shift($1) != 0 ? 1 : 0) } }
    var loose: Int { targets.reduce(0) { $0 + ($1 < 0 ? 1 : 0) } }

    /// Cuts one track's clips to the plan. Later pieces crossfade in over earlier ones.
    func apply(_ clips: [Clip]) -> [Clip] {
        guard slices.count > 1 else { return clips }; var out: [Clip] = []; let ordered = clips
        for (i, s) in slices.enumerated() {
            let a = i == 0 ? Int64.min / 4 : s.at - s.fade / 2, b = i + 1 < slices.count ? slices[i + 1].at + slices[i + 1].fade / 2 : Int64.max / 4
            for c in ordered {
                var lo = max(c.start, a - s.shift); let hi = min(c.end, b - s.shift); if lo + s.shift < 0 { lo = -s.shift }; guard hi > lo else { continue }
                var n = c; n.id = UUID(); n.start = lo + s.shift; n.offset = c.offset + lo - c.start; n.length = hi - lo; n.fadeIn = lo == c.start ? min(c.fadeIn, n.length) : i > 0 && lo == a - s.shift ? min(s.fade, n.length) : 0; n.fadeOut = hi == c.end ? min(c.fadeOut, n.length) : 0; out.append(n)
            }
        }
        return out
    }
    func position(_ sub: Int) -> Double? { let k = sub / perBeat, j = sub % perBeat; guard k + 1 < beats.count else { return nil }; var p = Double(j) / Double(perBeat); if perBeat % 2 == 0, j % 2 == 1 { p += settings.swing / 300 / Double(perBeat) }; return Double(beats[k]) + p * Double(beats[k + 1] - beats[k]) }
}

/// Finds and fixes loose drum timing. The panel and Claude both use it.
final class DrumFix: ObservableObject {
    static let shared = DrumFix()
    struct Problem: LocalizedError { let errorDescription: String?; init(_ s: String) { errorDescription = s } }
    enum Range: Int { case all, loop, clips }
    @Published var settings = DrumSettings() { didSet { if oldValue != settings { refresh() } } }
    @Published var range = Range.all { didSet { if oldValue != range { refresh() } } }
    @Published private(set) var tracks: [UUID] = []
    @Published private(set) var plan: DrumPlan?
    @Published private(set) var problem: String?
    @Published private(set) var working = false
    @Published private(set) var applied = false
    private var stamp = 0, timer: Timer?; private var s: Session { .shared }

    // MARK: Analysis

    private final class Reader { let h: UnsafeMutableRawPointer; init(_ t: [[TPClip]], _ rate: Double) { let flat = t.flatMap { $0 }; h = tp_beat_open(flat, t.map { Int32($0.count) }, Int32(t.count), rate) }; deinit { tp_beat_close(h) } }
    private struct Key: Equatable { var clips: [[Clip]], from, to: Int64, sensitivity: Double }
    private static let queue = DispatchQueue(label: "drums", qos: .userInitiated); private static var cache: (key: Key, reader: Reader, hits: [TPHit])?, clickCache: (key: Key, hits: [TPHit])?
    /// The clips as they were before the last fix, so running it again starts from the original playing.
    private var fixed: [UUID: (before: [Clip], after: [Clip])] = [:]
    func original(_ t: Strip) -> [Clip] { if let f = fixed[t.id], f.after == t.clips { return f.before }; return t.clips }

    private static func hits(_ r: Reader, _ from: Int64, _ to: Int64, _ sens: Double) -> [TPHit] { let room = Int(Double(to - from) / 1500) + 16; var o = [TPHit](repeating: TPHit(), count: room); let n = tp_beat_hits(r.h, from, to, Float(sens / 100), &o, Int32(room), nil, nil); return Array(o.prefix(Int(n))) }
    /// Works off the main thread; `done` arrives on it.
    func analyze(_ ids: [UUID], from: Int64, to: Int64, _ set: DrumSettings, done: @escaping (Result<DrumPlan, Error>) -> Void) {
        let p = s.project, ts = ids.compactMap { p[$0] }.filter { $0.kind == .track && !$0.clips.isEmpty }; guard !ts.isEmpty else { return done(.failure(Problem("Pick the drum tracks first. They need audio on them."))) }
        guard to - from > Int64(p.rate) else { return done(.failure(Problem("Pick at least a second of audio."))) }
        let base = ts.map(original), key = Key(clips: base, from: from, to: to, sensitivity: set.sensitivity), rate = p.rate; let open = { (c: [[Clip]]) in Reader(c.map(self.s.engineClips), rate) }
        let reader = Self.cache?.key.clips == base ? nil : open(base); var click: (Reader, Key)?
        if case .click(let u) = set.tempo { guard let c = p[u], !c.clips.isEmpty else { return done(.failure(Problem("The click track has no audio."))) }; click = (open([c.clips]), Key(clips: [c.clips], from: from, to: to, sensitivity: 0)) }
        Self.queue.async {
            var q = DrumPlan(tracks: ts.map(\.id), from: from, to: to, settings: set, rate: rate); let r = Self.cache?.key.clips == base ? Self.cache!.reader : reader ?? DispatchQueue.main.sync { open(base) }
            if let c = Self.cache, c.key == key { q.hits = c.hits } else { q.hits = Self.hits(r, from, to, set.sensitivity); Self.cache = (key, r, q.hits) }
            let end = { (x: Result<DrumPlan, Error>) in DispatchQueue.main.async { done(x) } }; guard q.hits.count >= 8 else { return end(.failure(Problem("Only \(q.hits.count) hits were found. Raise the sensitivity, or check the tracks and range."))) }
            var guide = q.hits, mode = set.tempo == .follow ? TP_BEAT_FOLLOW : TP_BEAT_STEADY; if let (cr, ck) = click { mode = TP_BEAT_CLICK; if Self.clickCache?.key != ck { Self.clickCache = (ck, Self.hits(cr, from, to, 50)) }; guide = Self.clickCache!.hits; guard guide.count >= 8 else { return end(.failure(Problem("No steady click was found on that track in this range."))) } }
            let room = Int(Double(to - from) / rate * 6) + 64; var b = [Int64](repeating: 0, count: room); let n = tp_beat_grid(guide, Int32(guide.count), from, to, rate, set.bpm, Int32(mode), &b, Int32(room), &q.bpm, &q.spread); guard n > 2 else { return end(.failure(Problem("No steady beat was found. Type the tempo, or use a click track."))) }
            q.beats = Array(b.prefix(Int(n))); if click != nil { let d = tp_beat_pocket(q.hits, Int32(q.hits.count), q.beats, n, Int32(q.perBeat)); q.pocket = Double(d) / rate * 1000; if set.pocket { q.beats = q.beats.map { $0 + d } } }
            var tz = TPQuantize(perBeat: Int32(q.perBeat), strength: Float(set.strength / 100), swing: Float(set.swing / 100), leaveMs: Float(set.leave), fadeMs: 10); q.targets = [Int64](repeating: -1, count: q.hits.count); var sl = [TPSlice](repeating: TPSlice(), count: q.hits.count + 2)
            let m = tp_beat_plan(r.h, q.hits, Int32(q.hits.count), q.beats, n, from, to, &tz, &q.targets, &sl, Int32(sl.count)); q.slices = Array(sl.prefix(Int(m))); end(.success(q))
        }
    }
    /// Cuts and moves the clips as one undoable step.
    func apply(_ q: DrumPlan) {
        var f: [UUID: (before: [Clip], after: [Clip])] = [:]; for id in q.tracks { if let t = s.project[id] { let b = original(t); f[id] = (b, q.apply(b)) } }
        s.edit("Fix Drum Timing") { p in for (id, v) in f { p[id]?.clips = v.after } }; for (k, v) in f { fixed[k] = v }; s.selectedClips = []
    }
    func forget() { fixed = [:]; plan = nil; tracks = []; Self.queue.async { Self.cache = nil; Self.clickCache = nil } }

    // MARK: Panel

    /// Tracks whose names look like drums, or that sit in a folder called Drums.
    static func guess(_ p: Project) -> [UUID] {
        let folders = Set(p.strips.filter { $0.kind.isFolder && $0.name.localizedCaseInsensitiveContains("drum") }.flatMap { p.descendants(of: $0.id) }), v = p.strips.filter { $0.kind == .track && !$0.clips.isEmpty }; let inside = v.filter { folders.contains($0.id) }; if !inside.isEmpty { return inside.map(\.id) }
        let words = ["kick", "snare", "hat", "tom", "overhead", "ride", "crash", "cymbal", "drum", "rim"], short: Set = ["oh", "hh", "sn", "kik", "bd", "sd", "ohl", "ohr"]; return v.filter { t in let n = t.name.lowercased(); return words.contains { n.contains($0) } || n.split { !$0.isLetter }.contains { short.contains(String($0)) && !(($0 == "hh") && !n.contains("hat") && n.split { !$0.isLetter }.count > 1) } }.map(\.id)
    }
    static func click(_ p: Project) -> UUID? { p.strips.first { $0.kind == .track && !$0.clips.isEmpty && $0.name.localizedCaseInsensitiveContains("click") }?.id }
    private var panel: NSPanel?; var showing: Bool { panel?.isVisible == true }
    func open() {
        let picked = s.selectedStrips.filter { s.project[$0]?.kind == .track }; use(picked.isEmpty ? Self.guess(s.project) : s.project.strips.map(\.id).filter(picked.contains)); if !s.selectedClips.isEmpty { range = .clips } else if s.project.loopOn { range = .loop }
        if panel == nil { let p = NSPanel(contentRect: .zero, styleMask: [.titled, .closable, .utilityWindow], backing: .buffered, defer: true); p.title = "Fix Drum Timing"; p.isFloatingPanel = true; p.hidesOnDeactivate = true; p.isReleasedWhenClosed = false; p.contentViewController = NSHostingController(rootView: DrumPanel()); p.center(); panel = p; NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: p, queue: nil) { _ in DispatchQueue.main.async { NotificationCenter.default.post(name: .selection, object: nil) } } }
        panel!.makeKeyAndOrderFront(nil); refresh()
    }
    func close() { panel?.close() }
    func use(_ ids: [UUID]) { tracks = ids; if case .click(let u) = settings.tempo, s.project[u] == nil { settings.tempo = .steady }; refresh() }
    func span() -> (Int64, Int64) { let p = s.project; switch range { case .loop where p.loopEnd > p.loopStart: return (p.loopStart, p.loopEnd); case .clips: let c = p.strips.flatMap(\.clips).filter { s.selectedClips.contains($0.id) }; if let a = c.map(\.start).min(), let b = c.map(\.end).max() { return (a, b) }; default: break }; let c = tracks.compactMap { p[$0] }.flatMap(\.clips); return (c.map(\.start).min() ?? 0, c.map(\.end).max() ?? 0) }
    func refresh() {
        guard showing else { return }; timer?.invalidate(); timer = .scheduledTimer(withTimeInterval: 0.15, repeats: false) { [unowned self] _ in
            stamp += 1; let k = stamp, (a, b) = span(); working = true; analyze(tracks, from: a, to: b, settings) { [unowned self] r in guard k == stamp else { return }; working = false; applied = false; switch r { case .success(let q): plan = q; problem = nil; case .failure(let e): plan = nil; problem = e.localizedDescription }; NotificationCenter.default.post(name: .selection, object: nil) } }
    }
    func applyShown() { guard let q = plan, !s.recording, !s.busy else { return NSSound.beep() }; apply(q); applied = true }
}

struct DrumPanel: View {
    @ObservedObject private var d = DrumFix.shared
    @Local private var bpm = ""
    private var s: Session { .shared }
    private func slider(_ t: String, _ v: Binding<Double>, _ r: ClosedRange<Double>, _ unit: String, _ help: String) -> some View { LabeledContent(t) { HStack { Slider(value: v, in: r).frame(width: 190); Text("\(Int(v.wrappedValue.rounded())) \(unit)").monospacedDigit().frame(width: 48, alignment: .trailing) } }.help(help) }
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Form {
                LabeledContent("Drum tracks") { VStack(alignment: .trailing, spacing: 4) { Text(d.tracks.isEmpty ? "None" : d.tracks.compactMap { s.project[$0]?.name }.joined(separator: ", ")).lineLimit(2).multilineTextAlignment(.trailing); HStack { Button("Use Selected") { d.use(s.project.strips.filter { s.selectedStrips.contains($0.id) && $0.kind == .track }.map(\.id)) }; Button("Find Drums") { d.use(DrumFix.guess(s.project)) } }.controlSize(.small) } }
                Picker("Range", selection: $d.range) { Text("Everything").tag(DrumFix.Range.all); Text("Loop range").tag(DrumFix.Range.loop); Text("Selected clips").tag(DrumFix.Range.clips) }
                Picker("Snap to", selection: $d.settings.grid) { ForEach(DrumSettings.grids.indices, id: \.self) { Text(DrumSettings.grids[$0].name + " notes").tag($0) } }
                Picker("Beat comes from", selection: $d.settings.tempo) { Text("Drums, steady tempo").tag(DrumSettings.Tempo.steady); Text("Drums, tempo drifts").tag(DrumSettings.Tempo.follow); ForEach(s.project.strips.filter { $0.kind == .track && !$0.clips.isEmpty && ($0.name.localizedCaseInsensitiveContains("click") || d.settings.tempo == .click($0.id)) }) { Text("Click track: \($0.name)").tag(DrumSettings.Tempo.click($0.id)) } }
                LabeledContent("Tempo") { HStack { TextField("", text: $bpm, prompt: Text(d.plan.map { String(format: "%.1f found", $0.bpm) } ?? "Automatic")).frame(width: 90).multilineTextAlignment(.trailing).onSubmit { d.settings.bpm = max(0, min(300, Double(bpm) ?? 0)); if d.settings.bpm < 30 { d.settings.bpm = 0; bpm = "" } }; Text("BPM"); Button("÷2") { scale(0.5) }; Button("×2") { scale(2) } }.controlSize(.small) }
                slider("Strength", $d.settings.strength, 0...100, "%", "How far each hit moves toward the grid. Below 100% keeps some of the feel.")
                slider("Leave alone", $d.settings.leave, 0...30, "ms", "Hits already this close aren't touched.")
                slider("Swing", $d.settings.swing, 0...100, "%", "Delays every other note. 100% is a full triplet feel.")
                slider("Sensitivity", $d.settings.sensitivity, 0...100, "%", "Raise it if quiet hits are missed. Lower it if bleed is picked up.")
                if case .click = d.settings.tempo { Toggle("Keep the drummer's place around the click", isOn: $d.settings.pocket).help("If the drums sit a little ahead or behind the click all the way through, leave that and fix only the uneven hits.") }
            }.formStyle(.grouped).scrollDisabled(true)
            VStack(alignment: .leading, spacing: 8) {
                if let e = d.problem { Text(e).foregroundStyle(Color(Theme.mute)) } else if let q = d.plan { Text(summary(q)).foregroundStyle(d.applied ? Color(Theme.green) : .primary) } else { Text("Listening to the drums…").foregroundStyle(.secondary) }
                HStack { if d.working { ProgressView().controlSize(.small) }; Spacer(); if d.applied { Button("Undo") { s.undo(); d.refresh() } }; Button(d.applied ? "Apply Again" : "Fix Timing") { d.applyShown() }.keyboardShortcut(.defaultAction).disabled(d.plan == nil || d.working || d.plan?.moved == 0) }
            }.font(.callout).padding(.horizontal, 20).padding(.bottom, 16)
        }.frame(width: 440).fixedSize(horizontal: false, vertical: true)
    }
    private func scale(_ k: Double) { let v = (d.settings.bpm > 0 ? d.settings.bpm : d.plan?.bpm ?? 0) * k; guard v >= 30, v <= 300 else { return }; d.settings.bpm = v; bpm = String(format: "%.1f", v) }
    private func summary(_ q: DrumPlan) -> String { let a = { (x: [Double]) in x.isEmpty ? 0 : x.reduce(0, +) / Double(x.count) }; return d.applied ? "Fixed \(q.moved) of \(q.hits.count) hits. They are now \(String(format: "%.0f", a(q.after))) ms off on average." : "\(q.hits.count) hits, \(String(format: "%.0f", a(q.before))) ms off on average. Fixing moves \(q.moved) and leaves them \(String(format: "%.0f", a(q.after))) ms off." + (abs(q.pocket) > 3 ? " The drums sit \(Int(abs(q.pocket).rounded())) ms \(q.pocket < 0 ? "ahead of" : "behind") the click\(q.settings.pocket ? ", which is kept" : "")." : "") }
}
