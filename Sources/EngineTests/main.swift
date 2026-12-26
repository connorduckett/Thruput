// Offline tests for the engine and every plugin.
// All of it:      scripts/test.sh          (sections run side by side)
// One section:    EngineTests routing      (beat automation routing record rate44 rate48 rate96 behaviour visuals load)
import Foundation
import TPEngine

var failures = 0
let wanted = Set(CommandLine.arguments.dropFirst())
func want(_ s: String) -> Bool { wanted.isEmpty || wanted.contains(s) }
func check(_ ok: Bool, _ what: String) { if !ok { failures += 1; print("  FAIL  \(what)") } else { print("  ok    \(what)") } }
func db(_ x: Float) -> Float { 20 * log10(max(x, 1e-9)) }
let sr = 48000.0
tp_init(); tp_offline_rate(sr)

/// Runs `blocks` of 256 frames; `gen(channel, frame)` supplies inputs. Returns all outputs.
@discardableResult func run(_ frames: Int, ins: Int, outs: Int, block: Int = 256, _ gen: (Int, Int) -> Float = { _, _ in 0 }) -> [[Float]] {
    var out = [[Float]](repeating: [], count: outs)
    let ib = (0..<max(ins, 1)).map { _ in UnsafeMutablePointer<Float>.allocate(capacity: block) }
    let ob = (0..<max(outs, 1)).map { _ in UnsafeMutablePointer<Float>.allocate(capacity: block) }
    defer { ib.forEach { $0.deallocate() }; ob.forEach { $0.deallocate() } }
    var at = 0
    let ip: [UnsafePointer<Float>?] = ib.map { UnsafePointer($0) }
    let op: [UnsafeMutablePointer<Float>?] = ob.map { $0 }
    while at < frames {
        for c in 0..<ins { for i in 0..<block { ib[c][i] = gen(c, at + i) } }
        tp_offline_process(ip, Int32(ins), op, Int32(outs), Int32(block))
        for c in 0..<outs { out[c].append(contentsOf: UnsafeBufferPointer(start: ob[c], count: block)) }
        at += block
    }
    return out
}
func peak(_ x: ArraySlice<Float>) -> Float { x.reduce(0) { max($0, abs($1)) } }
func rms(_ x: ArraySlice<Float>) -> Float { sqrt(x.reduce(0) { $0 + $1 * $1 } / Float(max(x.count, 1))) }
func sine(_ hz: Double, _ amp: Float) -> (Int, Int) -> Float { { _, i in amp * Float(sin(2 * .pi * hz * Double(i) / sr)) } }
/// Spins until the transport's prefill is ready (offline tests have no device clock).
func roll() { usleep(120_000) }
let live = { (id: Int32) in tp_strip_set_monitor(id, true) }
struct Seeded: RandomNumberGenerator { var s: UInt64 = 0x9E3779B97F4A7C15; mutating func next() -> UInt64 { s ^= s << 13; s ^= s >> 7; s ^= s << 17; return s } }
var rng = Seeded()
let tail = 24000

if want("beat") {
    print("Drum timing")
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("tpbeat-\(getpid())"); try! FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true); defer { try? FileManager.default.removeItem(at: dir) }
    func save(_ x: [Float], _ n: String) -> Int32 { let p = dir.appendingPathComponent(n).path, w = tp_writer_open(p, sr, 32); tp_writer_write(w, x, Int32(x.count)); tp_writer_close(w); return tp_file_open(p) }
    /// Kick, snare, hat and a ringing overhead with bleed between them. `when(eighth)` is each hit's time in seconds.
    func kit(_ eighths: Int, _ secs: Double, _ when: (Int) -> Double) -> ([[Float]], [Int]) {
        let n = Int(secs * sr); var out = [[Float]](repeating: [Float](repeating: 0, count: n), count: 4), at: [Int] = []
        for k in 0..<eighths { let t = Int(when(k) * sr); at.append(t); let v = Float.random(in: 0.7...1, using: &rng)
            func add(_ d: Double, _ ch: [Float], _ f: (Double) -> Float) { for i in 0..<min(n - t, Int(d * 6 * sr)) { let x = v * f(Double(i) / sr) * Float(exp(-Double(i) / sr / d)); for c in 0..<4 { out[c][t + i] += x * ch[c] } } }
            if k % 4 == 0 { add(0.09, [0.8, 0.04, 0.02, 0.15]) { Float(sin(2 * .pi * 55 * $0 * (1 + 0.5 * exp(-$0 * 80)))) + 0.3 * Float.random(in: -1...1, using: &rng) * Float(exp(-$0 * 400)) } }
            if k % 4 == 2 { add(0.07, [0.03, 0.7, 0.06, 0.25]) { 0.5 * Float(sin(2 * .pi * 190 * $0)) + 0.5 * Float.random(in: -1...1, using: &rng) } }
            add(0.02, [0.005, 0.02, 0.4, 0.1]) { _ in Float.random(in: -1...1, using: &rng) }; if k % 16 == 0 { add(0.9, [0, 0.01, 0.05, 0.4]) { x in Float(sin(2 * .pi * 3100 * x) + sin(2 * .pi * 4570 * x) + sin(2 * .pi * 6230 * x)) / 3 } } }
        for c in 0..<4 { for i in 0..<n { out[c][i] += Float.random(in: -1...1, using: &rng) * 0.0005 } }; return (out, at)
    }
    struct Take { var clips: [TPClip]; let h: UnsafeMutableRawPointer; let n: Int }
    func open(_ ids: [Int32], _ n: Int) -> Take { var c = ids.map { TPClip(file: ($0, -1), start: 0, offset: 0, length: Int64(n), fadeIn: 0, fadeOut: 0, gain: 1) }; let k = [Int32](repeating: 1, count: ids.count); return Take(clips: c, h: tp_beat_open(&c, k, Int32(ids.count), sr), n: n) }
    func hits(_ t: Take, _ sens: Float = 0.5) -> [TPHit] { var o = [TPHit](repeating: TPHit(), count: 20000); let m = tp_beat_hits(t.h, 0, Int64(t.n), sens, &o, 20000, nil, nil); return Array(o.prefix(Int(m))) }
    func grid(_ x: [TPHit], _ n: Int, _ bpm: Double, _ mode: Int) -> ([Int64], Double) { var b = [Int64](repeating: 0, count: 20000), q = 0.0, s: Float = 0; let m = tp_beat_grid(x, Int32(x.count), 0, Int64(n), sr, bpm, Int32(mode), &b, 20000, &q, &s); return (Array(b.prefix(Int(m))), q) }
    /// Renders the plan the way the app does: later pieces fade in over earlier ones.
    func render(_ x: [[Float]], _ s: [TPSlice]) -> [[Float]] { x.map { a in var o = [Float](repeating: 0, count: a.count); for (i, p) in s.enumerated() { let f = Int(p.fade), from = Int(p.at) - (i == 0 ? 0 : f / 2), to = i + 1 < s.count ? Int(s[i + 1].at) + Int(s[i + 1].fade) / 2 : a.count; for t in max(0, from)..<min(a.count, to) { let q = t - Int(p.shift), v = q >= 0 && q < a.count ? a[q] : 0, g = i > 0 && t - from < f ? Float(t - from) / Float(f) : 1; o[t] = o[t] * (1 - g) + v * g } }; return o } }
    func plan(_ t: Take, _ x: [TPHit], _ b: [Int64], _ q: TPQuantize) -> ([TPSlice], [Int64]) { var o = [TPSlice](repeating: TPSlice(), count: x.count + 2), g = [Int64](repeating: 0, count: x.count), q = q; let m = tp_beat_plan(t.h, x, Int32(x.count), b, Int32(b.count), 0, Int64(t.n), &q, &g, &o, Int32(o.count)); return (Array(o.prefix(Int(m))), g) }
    func off(_ at: [Int64], _ f: (Double) -> Double) -> (Double, Double) { let d = at.map { abs(Double($0) - f(Double($0))) / sr * 1000 }.sorted(); return (d.reduce(0, +) / Double(max(1, d.count)), d.last ?? 0) }

    let bpm = 93.7, e8 = 60 / bpm / 2, slop = (0..<220).map { _ in Double.random(in: -0.028...0.028, using: &rng) }, secs = 220 * e8 + 1.5, near8 = { (t: Double) -> Double in ((t / sr - 0.7) / e8).rounded() * e8 * sr + 0.7 * sr }
    let (x, at) = kit(220, secs) { 0.7 + Double($0) * e8 + slop[$0] }; let t = open(x.enumerated().map { save($1, "a\($0).wav") }, x[0].count), h = hits(t)
    let miss = at.filter { a in !h.contains { abs(Int($0.at) - a) < 96 } }.count; check(h.count == at.count && miss == 0, "finds every hit within 2 ms (\(h.count) of \(at.count), \(miss) missed)")
    let (g, q) = grid(h, t.n, 0, 0); check(abs(q - bpm) < 0.05, String(format: "finds the tempo: %.2f, really %.2f", q, bpm)); check(off(g, near8).1 < 6, String(format: "the beat lands within %.1f ms", off(g, near8).1))
    let full = TPQuantize(perBeat: 2, strength: 1, swing: 0, leaveMs: 0, fadeMs: 10), (s1, tg) = plan(t, h, g, full); let y = render(x, s1), t2 = open(y.enumerated().map { save($1, "b\($0).wav") }, t.n), h2 = hits(t2); let was = off(h.map(\.at), near8), now = off(h2.map(\.at), near8)
    check(tg.allSatisfy { $0 >= 0 } && h2.count == h.count, "no hit is lost, doubled or chopped (\(h2.count))"); check(was.0 > 10 && now.0 < 3 && now.1 < 8, String(format: "full strength: average %.1f ms off becomes %.1f, worst %.1f becomes %.1f", was.0, now.0, was.1, now.1))
    var jump: Float = 0; for (z, s) in s1.enumerated().dropFirst() { let a = Int(s.at), o = Int(s1[z - 1].shift); if a > 200 && a < t.n - 200 { for c in 0..<4 { for i in a - Int(s.fade) / 2 - 2..<a + Int(s.fade) / 2 + 2 { let q = i - Int(s.shift); jump = max(jump, abs(y[c][i] - y[c][i - 1]) - max(abs(x[c][q] - x[c][q - 1]), abs(x[c][i - o] - x[c][i - o - 1]))) } } } }; check(jump < 0.08, "no clicks at the joins (largest added step \(jump))")
    func dips(_ v: [Float]) -> Int { var n = 0; for s in s1.dropFirst() where Int(s.at) > 2000 && Int(s.at) < t.n - 2000 { let a = Int(s.at); if rms(v[a - 120..<a + 120]) < rms(x[3][a - Int(s.shift) - 120..<a - Int(s.shift) + 120]) * 0.4 { n += 1 } }; return n }; check(dips(y[3]) <= s1.count / 40, "ringing cymbals carry through the joins (\(dips(y[3])) dips in \(s1.count))")
    let half = render(x, plan(t, h, g, TPQuantize(perBeat: 2, strength: 0.5, swing: 0, leaveMs: 0, fadeMs: 10)).0), th = open(half.enumerated().map { save($1, "h\($0).wav") }, t.n); let hh = off(hits(th).map(\.at), near8).0; check(abs(hh - was.0 / 2) < 2, String(format: "half strength keeps half the feel (%.1f ms)", hh))
    check(plan(t, h, g, TPQuantize(perBeat: 2, strength: 1, swing: 0, leaveMs: 40, fadeMs: 10)).0.count == 1, "hits inside the leave-alone window aren't cut")

    // A drummer without a click: 88 easing up to 94 BPM. The band's tempo must survive.
    var c = 0.6, drift: [Double] = []; for k in 0..<240 { drift.append(c); c += 30 / (88 + 6 * Double(k) / 240) }; let wob = drift.map { _ in Double.random(in: -0.022...0.022, using: &rng) }; let (dx, _) = kit(240, c + 1) { drift[$0] + wob[$0] }, d = open(dx.enumerated().map { save($1, "d\($0).wav") }, dx[0].count), dh = hits(d), (dg, dq) = grid(dh, d.n, 0, 1)
    let nearD = { (t: Double) -> Double in drift.map { $0 * sr }.min { abs($0 - t) < abs($1 - t) }! }, inside = dg.filter { Double($0) > drift[0] * sr - 4000 && Double($0) < drift.last! * sr }; check(off(inside, nearD).0 < 7 && off(inside, nearD).1 < 20, String(format: "follows a drifting tempo (%.1f BPM average): beats within %.1f ms, worst %.1f", dq, off(inside, nearD).0, off(inside, nearD).1))
    let dy = render(dx, plan(d, dh, dg, full).0), d2 = open(dy.enumerated().map { save($1, "e\($0).wav") }, d.n), da = off(dh.map(\.at), nearD).0, dn = off(hits(d2).map(\.at), nearD).0; check(dn < da * 0.7, String(format: "and tightens to it: %.1f ms becomes %.1f", da, dn))

    // A click track as the guide, with a bar of it missing
    var click = [Float](repeating: 0, count: t.n); for k in 0..<110 where !(40..<44).contains(k) { let a = Int((0.7 + Double(k) * e8 * 2) * sr); for i in 0..<900 { click[a + i] = (k % 4 == 0 ? 0.8 : 0.4) * Float(sin(2 * .pi * 1500 * Double(i) / sr)) * Float(exp(-Double(i) / 200)) } }
    let ck = open([save(click, "click.wav")], t.n), (cg, _) = grid(hits(ck), t.n, 0, 2), cin = cg.filter { Double($0) > 0.5 * sr && Double($0) < (0.7 + 109 * e8 * 2) * sr }; check(cin.count >= 109 && off(cin, near8).1 < 2, String(format: "reads a click track (%d beats, worst %.2f ms)", cin.count, off(cin, near8).1))
    let lag = cg.map { $0 - 1440 }, pk = tp_beat_pocket(h, Int32(h.count), lag, Int32(lag.count), 2); check(abs(pk - 1440) < 100, "a drummer 30 ms behind the click is recognised (\(Double(pk) / 48) ms)")
    let t0 = Date(); _ = hits(t); print(String(format: "        %.0fx faster than real time on 4 mics", secs / Date().timeIntervalSince(t0))); for z in [t, t2, th, d, d2, ck] { tp_beat_close(z.h) }; tp_reset()
}
// By hand, on real recordings: EngineTests beat-files <click.wav> <drum mics...>
if CommandLine.arguments.count > 3, CommandLine.arguments[1] == "beat-files" {
    func open(_ p: [String]) -> (UnsafeMutableRawPointer, Int64) { var c = p.map { q -> TPClip in let f = tp_file_open(q); return TPClip(file: (f, -1), start: 0, offset: 0, length: tp_file_frames(f), fadeIn: 0, fadeOut: 0, gain: 1) }; return (tp_beat_open(&c, [Int32](repeating: 1, count: p.count), Int32(p.count), sr)!, c.map(\.length).max()!) }
    func hits(_ t: (UnsafeMutableRawPointer, Int64), _ s: Float) -> [TPHit] { var o = [TPHit](repeating: TPHit(), count: 50000); let m = tp_beat_hits(t.0, 0, t.1, s, &o, 50000, nil, nil); return Array(o.prefix(Int(m))) }
    func grid(_ x: [TPHit], _ n: Int64, _ bpm: Double, _ mode: Int) -> ([Int64], Double, Float) { var b = [Int64](repeating: 0, count: 50000), q = 0.0, s: Float = 0; let m = tp_beat_grid(x, Int32(x.count), 0, n, sr, bpm, Int32(mode), &b, 50000, &q, &s); return (Array(b.prefix(Int(m))), q, s) }
    let c = open([CommandLine.arguments[2]]), d = open(Array(CommandLine.arguments.dropFirst(3))), ch = hits(c, 0.5), cg = grid(ch, c.1, 0, 2); print("click: \(ch.count) hits, \(cg.0.count) beats, \(cg.1) BPM; first", ch.prefix(8).map { Double($0.at) / sr })
    for s in [Float(0.3), 0.5, 0.7] { let h = hits(d, s); for m in 0...1 { let g = grid(h, d.1, 0, m); print("  drums at \(s): \(h.count) hits, mode \(m): \(g.1) BPM, spread \(g.2) ms") } }
    do { let all = hits(d, 0.5), med = all.map(\.strength).sorted()[all.count / 2]; for (n, f) in [("strong", { (x: TPHit) in x.strength > med * 1.5 }), ("mid", { $0.strength > med && $0.strength <= med * 1.5 }), ("weak", { $0.strength <= med })] { var bin = [Int](repeating: 0, count: 24); for x in all where f(x) { if let k = cg.0.lastIndex(where: { $0 <= x.at }), k + 1 < cg.0.count { bin[min(23, Int(Double(x.at - cg.0[k]) / Double(cg.0[k + 1] - cg.0[k]) * 24))] += 1 } }; print("  phase in beat, \(n):", bin) } }
    let h = hits(d, 0.5), a = ch.first!.at, z = ch.last!.at; for per in [2, 4] { let pk = tp_beat_pocket(h, Int32(h.count), cg.0, Int32(cg.0.count), Int32(per)), gb = cg.0.map { $0 + pk }; print("  pocket \(Double(pk) / 48) ms"); var q = TPQuantize(perBeat: Int32(per), strength: 1, swing: 0, leaveMs: 0, fadeMs: 10); var o = [TPSlice](repeating: TPSlice(), count: h.count + 2), t = [Int64](repeating: 0, count: h.count); let m = tp_beat_plan(d.0, h, Int32(h.count), gb, Int32(gb.count), 0, d.1, &q, &t, &o, Int32(o.count)); let e = zip(h, t).filter { $0.1 >= 0 && $0.0.at > a && $0.0.at < z }.map { Double($0.1 - $0.0.at) / 48 }.sorted(); print("  against the click, 1/\(per * 4): \(e.count) on grid of \(h.filter { $0.at > a && $0.at < z }.count), \(m - 1) cuts, offsets ms: 10% \(e[e.count / 10]) median \(e[e.count / 2]) 90% \(e[e.count * 9 / 10])") }
    exit(0)
}
if want("automation") {
    print("Automation")
    func auto(_ id: Int32, _ lanes: [(Int, Int, Int, [(Int, Float)])]) {
        let store = lanes.map { l in l.3.map { TPAutoPoint(at: Int64($0.0), v: $0.1) } }; let ptr = store.map { p -> UnsafeMutablePointer<TPAutoPoint> in let m = UnsafeMutablePointer<TPAutoPoint>.allocate(capacity: p.count); m.initialize(from: p, count: p.count); return m }
        let c = lanes.enumerated().map { i, l in TPAutoLane(target: Int32(l.0), slot: Int32(l.1), param: Int32(l.2), points: ptr[i], count: Int32(store[i].count)) }; tp_auto_set(id, c, Int32(c.count)); ptr.forEach { $0.deallocate() }
    }
    let F = Int(TP_AUTO_FADER), PAN = Int(TP_AUTO_PAN), M = Int(TP_AUTO_MUTE), SND = Int(TP_AUTO_SEND), PRM = Int(TP_AUTO_PARAM)
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("tpauto-\(getpid())"); try! FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true); defer { try? FileManager.default.removeItem(at: dir) }
    let N = 96000, dc = [Float](repeating: 0.5, count: N), w = tp_writer_open(dir.appendingPathComponent("dc.wav").path, sr, 32); tp_writer_write(w, dc, Int32(N)); tp_writer_close(w)
    let lr = tp_strip_add(Int32(TP_MASTER), true), dca = tp_strip_add(Int32(TP_DCA), true), t = tp_strip_add(Int32(TP_TRACK), false), aux = tp_strip_add(Int32(TP_AUX), true); tp_strip_set_output(aux, Int32(TP_OUT_HW) - 2)
    var clip = TPClip(file: (tp_file_open(dir.appendingPathComponent("dc.wav").path), -1), start: 0, offset: 0, length: Int64(N), fadeIn: 0, fadeOut: 0, gain: 1); tp_track_set_clips(t, &clip, 1); tp_strip_set_parent(t, dca); tp_strip_set_output(t, lr)
    func play(_ block: Int = 256) -> [[Float]] { tp_stop(); tp_locate(0); run(4096, ins: 0, outs: 4); tp_play(); roll(); let o = run(N - 8192, ins: 0, outs: 4, block: block); tp_stop(); return o }
    let unity: Float = 0.76, pan: Float = 0.70794578, full = 0.5 * pan
    func gain(_ p: Float) -> Float { let d = tp_fader_db(p); return d <= -100 ? 0 : pow(10, d / 20) }
    auto(t, [(F, 0, 0, [(9600, 0), (57600, unity)])]); var o = play(); var worst: Float = 0; for i in stride(from: 12000, to: 80000, by: 500) { let v = min(unity, max(0, unity * Float(i - 9600) / 48000)); worst = max(worst, abs(o[0][i] - full * gain(v))) }
    check(worst < 0.004 && peak(o[0][0..<9000]) < 1e-4, "a drawn fade follows its line (worst error \(worst))")
    let ref = o[0]; for b in [64, 1024, 4096] { let q = play(b)[0]; let d = zip(q, ref).map { abs($0 - $1) }.max()!; check(d < 0.004, "same fade with \(b)-sample buffers (difference \(d))") }
    auto(t, [(M, 0, 0, [(0, 0), (24000, 1), (48000, 0)])]); o = play(); check(abs(o[0][23000] - full) < 1e-4 && abs(o[0][25000]) < 1e-5 && abs(o[0][49000] - full) < 1e-4, "mute steps on and off at the right place"); let edge = o[0].firstIndex { $0 < full * 0.5 && $0 >= 0 && o[0][0] >= 0 } ?? 0; _ = edge
    let off = (20000..<30000).first { o[0][$0] < full * 0.5 }!; check(abs(off - 24000) <= 256, "mute lands within a block (\(off - 24000) samples)")
    auto(t, [(PAN, 0, 0, [(0, 0), (48000, 1)])]); o = play(); check(abs(o[1][300]) < 0.01 && abs(o[0][60000]) < 1e-4 && o[1][60000] > 0.45, "pan sweeps left to right")
    auto(t, []); auto(dca, [(F, 0, 0, [(0, unity), (1000, unity), (48000, 0)])]); o = play(); check(abs(o[0][900] - full) < 0.003 && abs(o[0][60000]) < 1e-5, "DCA automation moves its members"); auto(dca, [])
    tp_send_set(t, 0, aux, -100, false, true); auto(t, [(SND, 0, 0, [(0, 0), (30000, 0), (30001, unity)])]); o = play(); check(peak(o[2][0..<29000]) < 1e-4 && abs(o[2][40000] - full) < 0.01, "send level automation reaches an aux")
    let trimPlug = (0..<tp_plugin_count()).first { i in var p = TPPluginInfo(); tp_plugin_info(i, &p); return String(cString: p.uid) == "para10" }!; var pi = TPPluginInfo(); tp_plugin_info(trimPlug, &pi); let gi = (0..<pi.paramCount).first { k in var q = TPParamInfo(); tp_plugin_param(trimPlug, k, &q); return String(cString: q.name) == "Output" }!; var q = TPParamInfo(); tp_plugin_param(trimPlug, gi, &q)
    tp_insert_set(t, 0, trimPlug); let zero = -q.min / (q.max - q.min), six = (6 - q.min) / (q.max - q.min); auto(t, [(PRM, 0, Int(gi), [(0, zero), (24000, zero), (48000, six)])]); o = play(); check(abs(o[0][20000] - full) < 0.003 && abs(o[0][60000] / full - 1.995) < 0.02, "plugin control automation"); tp_insert_set(t, 0, -1)
    // A look-ahead limiter on the track delays it; the group's mute must still hit the same moment in the audio.
    let lim = (0..<tp_plugin_count()).first { i in var p = TPPluginInfo(); tp_plugin_info(i, &p); return String(cString: p.uid) == "linearmulti" }!; let g = tp_strip_add(Int32(TP_GROUP), true); tp_strip_set_output(t, g); tp_strip_set_output(g, lr); tp_insert_set(t, 0, lim); let lat = Int(tp_insert_latency(t, 0)); auto(t, []); auto(g, [(M, 0, 0, [(0, 0), (24000, 1), (48000, 0)])]); o = play(); let m2 = (20000..<40000).first { abs(o[0][$0]) < full * 0.2 } ?? 0; check(lat > 500 && abs(m2 - 24000 - lat) <= 256, "group automation waits for plugin delay (\(m2 - 24000) samples for a \(lat)-sample plugin)")
    auto(g, []); tp_insert_set(t, 0, -1); tp_strip_set_output(t, lr); auto(t, [(F, 0, 0, [(0, unity), (48000, 0)])]); let wav = dir.appendingPathComponent("b.wav").path; check(tp_bounce(lr, wav, 0, 90000, 32, nil, nil), "bounce runs"); let d = try! Data(contentsOf: URL(fileURLWithPath: wav)); let base = d.count - 90000 * 8; func at(_ i: Int) -> Float { d.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: base + i * 8, as: Float.self) } }; check(abs(at(100) - full) < 0.003 && abs(at(24000) - full * gain(unity / 2)) < 0.003 && abs(at(60000)) < 1e-5, "exports include automation")
    tp_reset()
}
if want("routing") {
    print("Routing")
    let lr = tp_strip_add(Int32(TP_MASTER), true), t = tp_strip_add(Int32(TP_TRACK), false)
    tp_strip_set_input(t, 0, -1); live(t)
    var o = run(48000, ins: 1, outs: 4, sine(1000, 0.5))
    check(abs(db(peak(o[0].suffix(tail))) - (-6.02 - 3.01)) < 0.1, "mono track reaches LR at the -3 dB pan law")
    tp_strip_set_pan(t, -1); o = run(48000, ins: 1, outs: 4, sine(1000, 0.5))
    check(peak(o[1].suffix(tail)) < 1e-4 && abs(db(peak(o[0].suffix(tail))) + 6.02) < 0.1, "hard pan"); tp_strip_set_pan(t, 0)
    let dca = tp_strip_add(Int32(TP_DCA), true); tp_strip_set_parent(t, dca); tp_strip_set_fader(dca, -10)
    o = run(48000, ins: 1, outs: 4, sine(1000, 0.5)); check(abs(db(peak(o[0].suffix(tail))) + 19.03) < 0.1, "DCA folder scales its members")
    let grp = tp_strip_add(Int32(TP_GROUP), true); tp_strip_set_parent(grp, dca); tp_strip_set_parent(t, grp)
    o = run(48000, ins: 1, outs: 4, sine(1000, 0.5)); check(abs(db(peak(o[0].suffix(tail))) + 19.03) < 0.1, "group folder inside a DCA is scaled once")
    tp_insert_set(grp, 0, tp_plugin_find("peaklimit2")); tp_param_set(grp, 0, 1, -30)
    o = run(48000, ins: 1, outs: 4, sine(1000, 0.5)); check(abs(db(peak(o[0].suffix(tail))) + 40) < 0.3, "group folder processes its members"); tp_insert_set(grp, 0, -1); tp_strip_set_fader(dca, 0)
    let aux = tp_strip_add(Int32(TP_AUX), true); tp_strip_set_output(aux, Int32(TP_OUT_HW) - 2); tp_send_set(t, 0, aux, -6, true, true); tp_strip_set_fader(t, -100)
    o = run(48000, ins: 1, outs: 4, sine(1000, 0.5)); check(abs(db(peak(o[2].suffix(tail))) + 15.03) < 0.1 && peak(o[0].suffix(tail)) < 1e-5, "pre-fader send to aux on its own outputs")
    tp_send_set(t, 0, aux, -6, false, true); o = run(48000, ins: 1, outs: 4, sine(1000, 0.5)); check(peak(o[2].suffix(tail)) < 1e-5, "post-fader send follows the fader"); tp_strip_set_fader(t, 0)
    check(tp_would_cycle(grp, t) && tp_would_cycle(aux, aux) && !tp_would_cycle(t, aux), "feedback routes are detected")
    let u = tp_strip_add(Int32(TP_TRACK), false); tp_strip_set_input(u, 1, -1); live(u); tp_send_set(t, 0, -1, 0, false, true)
    let two: (Int, Int) -> Float = { c, i in c == 0 ? 0.25 * Float(sin(Double(i) * 0.13)) : 0.5 }
    tp_strip_set_solo(t, true); o = run(48000, ins: 2, outs: 4, two); check(abs(o[0].suffix(tail).reduce(0, +) / Float(tail)) < 0.001 && peak(o[0].suffix(tail)) > 0.1, "solo silences other tracks and passes through its group")
    tp_strip_set_solo(t, false); tp_strip_set_solo(grp, true); o = run(48000, ins: 2, outs: 4, two); check(abs(o[0].suffix(tail).reduce(0, +) / Float(tail)) < 0.001 && peak(o[0].suffix(tail)) > 0.1, "soloing a group keeps its members"); tp_strip_set_solo(grp, false)
    // delay compensation: the same signal through a latent path and a direct path must still cancel
    tp_strip_set_parent(t, -1); tp_strip_set_parent(u, -1); tp_strip_set_phase(u, true); tp_insert_set(t, 0, tp_plugin_find("lineareq"))
    o = run(96000, ins: 2, outs: 2) { _, i in 0.4 * Float(sin(2 * .pi * 700 * Double(i) / sr)) }
    check(db(peak(o[0].suffix(tail))) < -60, "plugin delay compensation (null \(Int(db(peak(o[0].suffix(tail))))) dB)")
    tp_reset()
}

/// Median and worst-tenth distance, in ms, from each true beat to the nearest found one, and how many found beats there are per true one.
func beatError(_ truth: [Double], _ found: [Double]) -> (mid: Double, high: Double, ratio: Double) {
    let e = truth.map { t -> Double in var a = 0, b = found.count; while a < b { let m = (a + b) / 2; if found[m] < t { a = m + 1 } else { b = m } }; return min(a < found.count ? abs(found[a] - t) : 9, a > 0 ? abs(found[a - 1] - t) : 9) * 1000 }.sorted()
    let n = found.filter { $0 >= truth.first! - 0.01 && $0 <= truth.last! + 0.01 }.count; return (e[e.count / 2], e[e.count * 9 / 10], Double(n) / Double(truth.count))
}
func mapBeats(_ hits: [TPHit], _ from: Double, _ to: Double, _ rate: Double, bpm: Double = 0) -> [Double] { var b = [Int64](repeating: 0, count: 8192); let n = tp_beat_map(hits, Int32(hits.count), Int64(from * rate), Int64(to * rate), rate, bpm, &b, 8192); 
    var ix = [Int32](repeating: 0, count: 2048), at = [Int64](repeating: 0, count: 2048); let c = Int(tp_tempo_fit(hits, Int32(hits.count), b, n, 4, 0, rate, &ix, &at, 2048)); stretches = c - 1; var o: [Double] = []
    for i in 0..<max(0, c - 1) { let k = Int(ix[i + 1] - ix[i]); for j in 0..<k { o.append((Double(at[i]) + Double(at[i + 1] - at[i]) * Double(j) / Double(k)) / rate) } }; if c > 1 { let g = o[1] - o[0]; while o[0] > from { o.insert(o[0] - g, at: 0) }; let z = Double(at[c - 1]) / rate, h = z - o.last!; var x = z; while x < to { o.append(x); x += h } }; return o }
var stretches = 0

if want("tempo") {
    print("Following tempo changes"); srand48(7)
    func song(_ name: String, _ secs: Double, _ bpm: (Double) -> Double, limit: Double = 25) {
        var t = 0.4, truth: [Double] = [], hits: [TPHit] = [], k = 0
        while t < secs { truth.append(t); let g = 60 / bpm(t); for (u, p, v) in [(0.0, 0.96, k % 2 == 0 ? 10.0 : 8.0), (0.5, 0.85, 5.0), (0.75, 0.2, 3.0), (0.25, 0.12, 3.0)] where drand48() < p { hits.append(TPHit(at: Int64((t + u * g + (drand48() - 0.5) * 0.016) * sr), strength: Float(v * (0.8 + drand48() * 0.4)))) }; t += g; k += 1 }
        let e = beatError(truth, mapBeats(hits, 0, secs, sr)); check(e.mid < 8 && e.high < limit && abs(e.ratio - 1) < 0.03, "\(name): \(String(format: "%.1f ms off, worst tenth %.1f ms, %.2f beats per beat, %d stretches", e.mid, e.high, e.ratio, stretches))")
    }
    song("steady 74", 60) { _ in 74 }; song("steady 128", 60) { _ in 128 }; song("speeding up 90 to 120", 80) { 90 + 30 * $0 / 80 }; song("slowing 110 to 76", 80) { 110 - 34 * $0 / 80 }
    song("a jump from 72 to 100", 80, { $0 < 40 ? 72 : 100 }, limit: 60); song("a jump from 140 to 92", 80, { $0 < 40 ? 140 : 92 }, limit: 60); song("a band that drifts", 120) { 98 + 5 * sin($0 / 9) }

    print("Click and count-off"); let lr = tp_strip_add(Int32(TP_MASTER), true), c = tp_strip_add(Int32(TP_TRACK), false); tp_strip_set_click(c, true); let unity = Float(0.70794578)
    for k in 0..<3 { var x = [Float](repeating: 0, count: 200); x[0] = Float(k + 1) * 0.2; tp_click_sound(Int32(k), x, 200) }
    var beats = (0..<40).map { TPClickHit(at: Int64($0) * 24_137 + 311, kind: $0 % 4 == 0 ? 0 : 1) }; tp_click_set(beats, 40)
    func clicks(_ v: [Float]) -> [(Int, Float)] { v.indices.filter { abs(v[$0]) > 0.01 }.map { ($0, v[$0] / unity) } }
    func roll() { usleep(120_000) }
    tp_play(); roll(); var o = clicks(run(96_000, ins: 0, outs: 2)[0]); check(o.map(\.0) == [311, 24_448, 48_585, 72_722] && abs(o[0].1 - 0.2) < 0.001 && abs(o[1].1 - 0.4) < 0.001, "every click lands on its exact sample"); tp_stop()
    let count = (0..<4).map { TPClickHit(at: Int64($0) * 10_000, kind: $0 == 0 ? 0 : 1) }; tp_locate(24_448); tp_count_in(count, 4, 40_000); tp_play(); roll(); check(tp_count_left() == 40_000, "the count-off waits its turn"); o = clicks(run(65_024, ins: 0, outs: 2)[0]); check(o.map(\.0) == [0, 10_000, 20_000, 30_000, 40_000, 64_137], "a count-off leads into the exact sample \(o.map(\.0))"); check(tp_position() == 24_448 + 65_024 - 40_000, "the song waits for the count-off"); tp_stop()
    tp_set_loop(true, 311, 24_448); tp_locate(311); tp_play(); roll(); o = clicks(run(60_160, ins: 0, outs: 2)[0]); check(o.map(\.0) == [0, 24_137, 48_274], "the click stays right around a loop \(o.map(\.0))"); tp_stop(); tp_set_loop(false, 0, 0)
    let dir = NSTemporaryDirectory() + "thruput-tempo-\(getpid())"; try! FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true); defer { try? FileManager.default.removeItem(atPath: dir) }
    var prog: Float = 0; var cancel = false; func top(_ s: Int32, _ f: String) -> Float { _ = tp_bounce(s, dir + f, 0, 48_000, 24, &prog, &cancel); let i = tp_file_open(dir + f); var mn = [Float](repeating: 0, count: 10), mx = mn; if i < 0 { return peakOf(dir + f) }; tp_file_peaks(i, 0, 4800, &mn, &mx, 10); return mx.max()! }
    func peakOf(_ p: String) -> Float { let d = try! Data(contentsOf: URL(fileURLWithPath: p)).dropFirst(80); var m: Int32 = 0; let b = [UInt8](d); for i in stride(from: 0, to: b.count - 2, by: 3) { let v = Int32(b[i]) << 8 | Int32(b[i + 1]) << 16 | Int32(b[i + 2]) << 24; m = max(m, abs(v >> 8)) }; return Float(m) / 8_388_608 }
    check(peakOf({ _ = tp_bounce(lr, dir + "/mix.wav", 0, 48_000, 24, &prog, &cancel); return dir + "/mix.wav" }()) == 0, "the click stays out of an exported mix"); check(peakOf({ _ = tp_bounce(c, dir + "/click.wav", 0, 48_000, 24, &prog, &cancel); return dir + "/click.wav" }()) > 0.1, "but can be exported by itself")

    print("Quick punch"); beats = []; tp_click_set(beats, 0); let t = tp_strip_add(Int32(TP_TRACK), false); tp_strip_set_input(t, 0, -1); tp_strip_set_arm(t, true); let sig: (Int, Int) -> Float = { _, i in Float(i % 30_011) / 40_000 }
    tp_locate(1000); check(tp_capture_start(dir, "punch", 24) && !tp_is_recording() && tp_is_capturing(), "captures without recording"); tp_play(); roll(); run(9600, ins: 1, outs: 2, sig); let a = tp_punch(true); check(a == 9728 && tp_is_recording(), "punches in at once (\(a))"); run(4864, ins: 1, outs: 2) { sig($0, $1 + 9728) }; let b = tp_punch(false)
    tp_locate(200_000); roll(); run(2560, ins: 1, outs: 2) { sig($0, $1 + 14_592) }; tp_set_loop(true, 200_000, 204_100); roll(); run(5120, ins: 1, outs: 2) { sig($0, $1 + 17_152) }; tp_stop(); var sp = [TPSpan](repeating: TPSpan(), count: 16); let n = Int(tp_record_spans(&sp, 16)); let v = sp.prefix(n).map { [$0.file, $0.at, $0.length] }
    check(b == 14_592 && v == [[0, 1000, 14_592], [14_592, 200_000, 4100], [18_692, 200_000, 3580]], "it knows where every part of the capture belongs \(v)"); var tk = TPTake(); tp_record_take(0, &tk); check(tk.length == 22_272, "and keeps all of it"); tp_set_loop(false, 0, 0)
    var cl = TPClip(file: tk.file, start: 0, offset: a, length: b - a, fadeIn: 0, fadeOut: 0, gain: 1); tp_track_set_clips(t, &cl, 1); tp_strip_set_arm(t, false); tp_locate(0); tp_play(); roll(); let back = run(4864, ins: 0, outs: 2)[0]; check((600..<4800).allSatisfy { abs(back[$0] / unity - sig(0, $0 + 9728)) < 1e-4 }, "the punched part plays back exactly"); tp_stop(); tp_reset()
}
/// Checks the tempo follower against a real click: TEMPO_REAL="click.wav,drum.wav,..." with optional TEMPO_RANGE="10,200".
if wanted.contains("temporeal"), let e = ProcessInfo.processInfo.environment["TEMPO_REAL"] {
    let f = e.split(separator: ",").map { tp_file_open(String($0)) }, rate = tp_file_rate(f[0]), r = (ProcessInfo.processInfo.environment["TEMPO_RANGE"] ?? "0,\(Double(tp_file_frames(f[0])) / rate)").split(separator: ",").map { Double($0)! }
    func hits(_ ids: [Int32], _ sens: Float) -> [TPHit] { let c = ids.map { TPClip(file: ($0, -1), start: 0, offset: 0, length: tp_file_frames($0), fadeIn: 0, fadeOut: 0, gain: 1) }; let h = tp_beat_open(c, ids.map { _ in Int32(1) }, Int32(ids.count), rate)!; defer { tp_beat_close(h) }; var o = [TPHit](repeating: TPHit(), count: 20000); let n = tp_beat_hits(h, Int64(r[0] * rate), Int64(r[1] * rate), sens, &o, 20000, nil, nil); return Array(o.prefix(Int(n))) }
    let click = hits([f[0]], 0.5).map { Double($0.at) / rate }, d = hits(Array(f.dropFirst()), 0.35); let gaps = zip(click.dropFirst(), click).map { $0 - $1 }.sorted(); print("click hits", click.count, "typical", String(format: "%.2f", 60 / gaps[gaps.count / 2]), "bpm; drum hits", d.count)
    for w in stride(from: 0, to: click.count - 1, by: max(1, click.count / 12)) { print(String(format: "  %.1f s  %.2f", click[w], 60 / (click[w + 1] - click[w])), terminator: "") }; print()
    if let o = ProcessInfo.processInfo.environment["TEMPO_DUMP"] { try! (click.map { "c \($0) 1" } + d.map { "d \(Double($0.at) / rate) \($0.strength)" } + mapBeats(d, r[0], r[1], rate, bpm: Double(ProcessInfo.processInfo.environment["TEMPO_HINT"] ?? "0")!).map { "m \($0) 1" }).joined(separator: "\n").write(toFile: o, atomically: true, encoding: .utf8) }
    let m = mapBeats(d, r[0], r[1], rate, bpm: Double(ProcessInfo.processInfo.environment["TEMPO_HINT"] ?? "0")!); let er = beatError(click, m), back = beatError(m.filter { $0 > click.first! && $0 < click.last! }, click); print(String(format: "map: %.1f ms from the click, worst tenth %.1f; other way %.1f / %.1f; %.2f beats per click, %d stretches", er.mid, er.high, back.mid, back.high, er.ratio, stretches))
}

if want("record") {
    print("Record and play back 128 channels")
    let dir = NSTemporaryDirectory() + "thruput-test-\(getpid())"; try! FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true); defer { try? FileManager.default.removeItem(atPath: dir) }
    tp_begin(); let lr = tp_strip_add(Int32(TP_MASTER), true); var ids: [Int32] = []
    for i in 0..<128 { let t = tp_strip_add(Int32(TP_TRACK), false); tp_strip_set_input(t, Int32(i), -1); tp_strip_set_playback_out(t, Int32(i), -1); tp_strip_set_arm(t, true); ids.append(t) }
    tp_commit(); check(ids.allSatisfy { $0 >= 0 } && tp_strip_add(Int32(TP_TRACK), false) == -1, "128 tracks, and no more")
    // every channel carries its own number so any routing mistake or dropped block shows up
    let sig: (Int, Int) -> Float = { c, i in Float((i + c * 97) % 1000) / 1000 * 0.9 - 0.45 }
    check(tp_record_start(dir, "take", 24), "record starts"); roll()
    let secs = 3; for s in 0..<(secs * 10) { run(4608, ins: 128, outs: 2, block: 256) { c, i in sig(c, s * 4608 + i) }; usleep(3000) }
    tp_stop(); check(tp_record_count() == 128, "128 takes")
    var take = TPTake(); tp_record_take(127, &take); check(take.length == Int64(secs * 46080) && take.start == 0, "take length and position")
    for i in 0..<128 { tp_record_take(Int32(i), &take); var c = TPClip(file: take.file, start: 0, offset: 0, length: take.length, fadeIn: 0, fadeOut: 0, gain: 1); tp_track_set_clips(take.strip, &c, 1); tp_strip_set_arm(ids[i], false) }
    var st = TPStatus(); tp_status(&st); check(st.recordOverflows == 0 && st.writeErrors == 0, "no overflows or write errors")
    tp_set_mode(Int32(TP_MODE_VIRTUAL)); tp_locate(4800); tp_play(); roll()
    let o = run(48128, ins: 0, outs: 128); var worst: Float = 0; for c in 0..<128 { for i in 1024..<40000 { worst = max(worst, abs(o[c][i] - sig(c, i + 4800))) } }
    check(worst < 2e-6, "virtual playback returns every channel bit-accurately (error \(worst))")
    tp_stop(); tp_set_loop(true, 0, 9600); tp_locate(0); tp_play(); roll(); let l = run(40960, ins: 0, outs: 1); check(abs(l[0][9600 * 3 + 50] - sig(0, 50)) < 2e-6, "loop wraps on the exact sample"); tp_stop(); tp_set_loop(false, 0, 0)
    tp_set_mode(Int32(TP_MODE_RECORD)); var prog: Float = 0; var cancel = false; let mix = dir + "/mix.wav"
    let t0 = Date(); check(tp_bounce(lr, mix, 0, 96000, 24, &prog, &cancel), "bounce"); print(String(format: "        128-track bounce ran at %.0fx real time", 2 / Date().timeIntervalSince(t0)))
    check((try! FileManager.default.attributesOfItem(atPath: mix)[.size] as! Int) == 80 + 96000 * 6, "bounce length")
    var mn = [Float](repeating: 0, count: 100), mx = mn; tp_file_peaks(take.file.0, 0, 1000, &mn, &mx, 100); check(abs(mx[50] - 0.449) < 0.02 && abs(mn[50] + 0.45) < 0.02, "waveform overview")
    tp_reset()
}

if want("rate44") || want("rate48") || want("rate96") {
    print("Plugins: every one, mono and stereo")
    var bad: [String] = []; var slow: [(String, Double)] = []
    for rate in [44100.0, 48000, 96000] where want("rate\(Int(rate / 1000))") {
        tp_offline_rate(rate)
        for p in 0..<tp_plugin_count() {
            var inf = TPPluginInfo(); tp_plugin_info(p, &inf); let name = String(cString: inf.name)
            for stereo in [false, true] {
                _ = tp_strip_add(Int32(TP_MASTER), true); let t = tp_strip_add(Int32(TP_TRACK), stereo); tp_strip_set_input(t, 0, 1); live(t); tp_insert_set(t, 0, p)
                var s: UInt32 = 1; let noise: (Int, Int) -> Float = { _, i in s = s &* 1664525 &+ 1013904223; return (i / 6000) % 2 == 0 ? Float(Int32(bitPattern: s)) / 4.3e9 : 0.3 * Float(sin(Double(i) * 0.03)) }
                run(Int(rate * 1.5), ins: 2, outs: 2, noise); let a = run(24576, ins: 2, outs: 2, noise)
                // Every parameter to both extremes, then random moves while audio runs. Loud is allowed (six +18 dB bands is
                // +108 dB); what must hold is that the plugin comes back to its normal level when the settings do.
                for k in 0..<(inf.paramCount * 2 + 24) { let sweep = k < inf.paramCount * 2, q = sweep ? k / 2 : Int32(rng.next() % UInt64(max(1, inf.paramCount))); var pi = TPParamInfo(); tp_plugin_param(p, q, &pi); tp_param_set(t, 0, q, sweep ? (k % 2 == 0 ? pi.min : pi.max) : Float.random(in: pi.min...pi.max, using: &rng)); run(512, ins: 2, outs: 2, noise) }
                for q in 0..<inf.paramCount { var pi = TPParamInfo(); tp_plugin_param(p, q, &pi); tp_param_set(t, 0, q, pi.def) }
                run(Int(rate * 1.5), ins: 2, outs: 2, noise); let r = run(24576, ins: 2, outs: 2, noise); let before = db(rms(a[0].suffix(12288)) + 1e-4), after = db(rms(r[0].suffix(12288)) + 1e-4)
                if !(abs(before - after) < (name == "Flyby" ? 18 : 9))   /* Flyby is wherever its 4 s path has reached */ { bad.append("\(name) (\(stereo ? "stereo" : "mono"), \(Int(rate))) doesn't recover: \(before) dB before, \(after) dB after") }
                if !(peak(a[0][...]) < 20) { bad.append("\(name) default output \(peak(a[0][...]))") }
                if rate == 48000 && stereo { tp_insert_set(t, 0, p); let t0 = Date(); run(48000, ins: 2, outs: 2, noise); slow.append((name, Date().timeIntervalSince(t0) * 100)) }
                tp_reset()
            }
        }
    }
    tp_offline_rate(sr); Set(bad).sorted().forEach { print("        \($0)") }; check(bad.isEmpty, "\(tp_plugin_count()) plugins survive every setting and recover")
    if !slow.isEmpty { print("        heaviest (% of one core): " + slow.sorted { $0.1 > $1.1 }.prefix(6).map { String(format: "%@ %.1f", $0.0, $0.1) }.joined(separator: ", ")) }
}

if want("meters") {
    print("Meters")
    func read(_ l: [Float], _ r: [Float]?) -> (TPReading, Double) { let m = tp_meter_new(48000)!; var k = 0; while k < l.count { let n = min(777, l.count - k); l.withUnsafeBufferPointer { a in if let r { r.withUnsafeBufferPointer { tp_meter_add(m, a.baseAddress! + k, $0.baseAddress! + k, Int32(n)) } } else { tp_meter_add(m, a.baseAddress! + k, nil, Int32(n)) } }; k += n }; var o = TPReading(), w = [Float](repeating: 0, count: 1000), p = w; let c = Int(tp_meter_read(m, &o, &w, &p, 1000)); tp_meter_free(m); return (o, 10 * log10(w[2..<c].map(Double.init).reduce(0, +) / Double(c - 2)) - 0.691) }
    func tone(_ hz: Double, _ a: Float, _ ph: Double = 0) -> [Float] { (0..<48000 * 5).map { a * Float(sin(2 * .pi * hz * Double($0) / 48000 + ph)) } }
    for (hz, want) in [(997.0, -23.0), (100, -24.86), (10000, -19.69)] {   // from the filter curves in BS.1770: -1.17 dB at 100 Hz, +4.0 dB at 10 kHz, less 0.69
        let x = tone(hz, 0.0708), v = read(x, x).1; check(abs(v - want) < 0.15, String(format: "%.0f Hz at -23 dBFS stereo reads %.2f LUFS", hz, v)) }
    let q = tone(12000, 0.5, .pi / 4), r = read(q, q).0; check(abs(r.peak + 9.03) < 0.1 && abs(r.truePeak + 6.02) < 0.4, String(format: "true peak finds what falls between samples: %.2f, not %.2f", r.truePeak, r.peak)); let u = tone(500, 0.2), v = read(u, u.map { -$0 }).0; check(v.correlation < -0.99, "opposite polarity shows as correlation \(v.correlation)")
}
if want("behaviour") {
    print("Plugin behaviour")
    /// Level change in dB of a steady tone through a plugin.
    func gain(_ uid: String, _ params: [String: Float], hz: Double, amp: Float = 0.25, key: Float? = nil) -> Float {
        _ = tp_strip_add(Int32(TP_MASTER), true); let t = tp_strip_add(Int32(TP_TRACK), true); tp_strip_set_input(t, 0, 0); live(t); let p = tp_plugin_find(uid); precondition(p >= 0, uid); tp_insert_set(t, 0, p); set(t, p, params)
        if key != nil { let k = tp_strip_add(Int32(TP_TRACK), true); tp_strip_set_input(k, 1, 1); live(k); tp_strip_set_output(k, Int32(TP_OUT_NONE)); precondition(tp_insert_sidechain(t, 0, k)) }
        let o = run(96000, ins: 2, outs: 2) { c, i in (c == 0 ? amp : (key ?? 0)) * Float(sin(2 * .pi * (c == 0 ? hz : 500) * Double(i) / sr)) }; tp_reset(); return db(rms(o[0].suffix(tail)) * 1.41421) - db(amp)
    }
    func set(_ t: Int32, _ p: Int32, _ v: [String: Float]) { var inf = TPPluginInfo(); tp_plugin_info(p, &inf); for (n, x) in v { var hit = false; for i in 0..<inf.paramCount { var pi = TPParamInfo(); tp_plugin_param(p, i, &pi); if String(cString: pi.group) + "/" + String(cString: pi.name) == n { tp_param_set(t, 0, i, x); hit = true } }; precondition(hit, "\(n)") } }
    func near(_ a: Float, _ b: Float, _ tol: Float, _ w: String) { check(abs(a - b) <= tol, "\(w): \(String(format: "%.2f", a)) dB (expected \(b))") }
    near(gain("para10", ["Band 5/Freq": 1000, "Band 5/Gain": 9, "Band 5/Q": 1], hz: 1000), 9, 0.1, "Para 10 bell")
    near(gain("lineareq", ["Band 4/Freq": 1000, "Band 4/Gain": -8, "Band 4/Q": 1], hz: 1000), -8, 0.3, "Linear EQ bell")
    near(gain("float6", ["Band 3/Freq": 1000, "Band 3/Threshold": -40, "Band 3/Range": -12], hz: 1000), -8.4, 1.2, "Float 6 dynamic cut")
    near(gain("float6", ["Band 3/Freq": 1000, "Band 3/Threshold": -40, "Band 3/Range": -12], hz: 1000, amp: 0.004), 0, 0.2, "Float 6 at rest below threshold")
    for u in ["multidyn4", "multidyn6", "linearmulti"] { for f in [60.0, 121, 1300, 9000] { near(gain(u, (1...(u == "linearmulti" ? 5 : 4)).reduce(into: [:]) { $0["Band \($1)/Range"] = 0 }, hz: f), 0, 0.15, "\(u) flat at \(Int(f)) Hz") } }
    near(gain("multidyn6", ["Band 3/Threshold": -40, "Band 3/Range": -10], hz: 2500), -7.5, 1.5, "Multi Dynamics 6 band compression")
    near(gain("busglue", ["Compressor/Threshold": -20, "Compressor/Ratio": 1, "Compressor/Release": 1], hz: 1000), -5.6, 1.6, "Bus Glue 4:1")
    near(gain("busglue", ["Compressor/Threshold": 10], hz: 1000), 0, 0.3, "Bus Glue unity below threshold")
    near(gain("sourceexpander", ["Expander/Threshold": -30, "Expander/Range": -12], hz: 1000, amp: 0.003), -12, 0.5, "Source Expander closes")
    near(gain("sourceexpander", ["Expander/Threshold": -30, "Expander/Range": -12], hz: 1000), 0, 0.2, "Source Expander opens")
    near(gain("sourceexpander", ["Expander/Threshold": -60, "Expander/Range": -12, "Ducking/Duck Offset": 0], hz: 1000, amp: 0.02, key: 0.9), -12, 0.6, "Source Expander ducks from key")
    near(gain("vocalrider", ["Rider/Target": -20], hz: 1000, amp: 0.0707), 6, 0.3, "Level Rider lifts, limited by range")
    near(gain("vocalrider", ["Rider/Target": -20], hz: 1000, amp: 0.2), -3.02, 0.4, "Level Rider holds target")
    near(gain("peaklimit2", ["Limiter/Threshold": -12, "Limiter/Ceiling": -1], hz: 1000, amp: 0.9), -0.08, 0.3, "Peak Limit 2 ceiling")
    near(gain("deess", ["De-Esser/Threshold": -40], hz: 12000), -9.2, 0.5, "De-Ess reduces 12 kHz"); near(gain("deess", ["De-Esser/Threshold": -40], hz: 400), 0, 0.2, "De-Ess leaves 400 Hz")
    // brick wall on noisy material
    _ = tp_strip_add(Int32(TP_MASTER), true); let t = tp_strip_add(Int32(TP_TRACK), true); tp_strip_set_input(t, 0, 1); live(t)
    for u in ["peaklimit1", "peaklimit2", "multilimit", "multilimitll"] { let p = tp_plugin_find(u); tp_insert_set(t, 0, p); set(t, p, ["Limiter/Threshold": -18, "Limiter/Ceiling": -1]); let o = run(96000, ins: 2, outs: 2) { _, _ in Float.random(in: -1...1) }; check(peak(o[0][...]) <= pow(10, -1 / 20) + 1e-4, "\(u) never passes its ceiling") }
    // pitch
    func pitch(_ uid: String, _ v: [String: Float], _ hz: Double) -> Double { let p = tp_plugin_find(uid); tp_insert_set(t, 0, p); set(t, p, v); tp_insert_set(t, 1, tp_plugin_find("tuner")); _ = run(144000, ins: 2, outs: 2) { _, i in let x = Double(i) * hz / sr; return Float(0.3 * sin(2 * .pi * x) + 0.12 * sin(4 * .pi * x)) }; let h = tp_insert_meter(t, 1, 1); tp_insert_set(t, 1, -1); return Double(h) }
    let tuned = pitch("vocaltune", ["Correction/Speed": 5], 226); check(abs(1200 * log2(tuned / 220)) < 12, "Vocal Tune pulls 226 Hz to A3 (\(tuned) Hz)")
    do {   // Vocal Tune: silent when there is nothing to fix, honest latency, no clicks, vibrato kept
        let vt = tp_plugin_find("vocaltune"), lat = Int(0.022 * sr); tp_insert_set(t, 1, -1); tp_insert_set(t, 0, vt); set(t, vt, [:])
        let noise = (0..<96000).map { _ in Float.random(in: -0.3...0.3, using: &rng) }; let o = run(96000, ins: 2, outs: 2) { _, i in noise[i] }[0]; var e: Float = 0; for i in 24000..<90000 { e = max(e, abs(o[i] - noise[i - lat])) }; check(e < 1e-4, "Vocal Tune passes breaths and consonants untouched (error \(e))")
        func voice(_ hz: @escaping (Double) -> Double) -> [Float] { var ph = 0.0; return (0..<192000).map { i in ph += hz(Double(i) / sr) / sr; return Float((1...12).reduce(0.0) { $0 + sin(2 * .pi * ph * Double($1)) / Double($1) } * 0.15) } }
        func hzOf(_ x: [Float], _ a: Int, _ n: Int, _ near: Double) -> Double { var best = (0.0, near); for c in stride(from: -80.0, through: 80, by: 1) { let f = near * pow(2, c / 1200); var re = 0.0, im = 0.0; for i in 0..<n { let w = 0.5 - 0.5 * cos(2 * .pi * Double(i) / Double(n)), q = 2 * .pi * f * Double(i) / sr; re += w * Double(x[a + i]) * cos(q); im += w * Double(x[a + i]) * sin(q) }; let m = re * re + im * im; if m > best.0 { best = (m, f) } }; return best.1 }
        for (name, f) in [("low", 113.0), ("mid", 226.0), ("high", 452.0)] {
            tp_insert_set(t, 0, -1); tp_insert_set(t, 0, vt); set(t, vt, ["Correction/Speed": 20]); let x = voice { _ in f }, y = run(192000, ins: 2, outs: 2) { _, i in x[i] }[0], got = 1200 * log2(hzOf(y, 96000, 24000, f) / (f / 226 * 220)); check(abs(got) < 6, "a \(name) voice 47 cents sharp lands on the note (\(got) cents off)")
            func jump(_ v: [Float]) -> Float { var m: Float = 0; for i in 60000..<180000 { m = max(m, abs(v[i + 1] - 2 * v[i] + v[i - 1])) }; return m }; check(jump(y) < jump(x) * 1.25, "with no clicks (\(jump(y)) against \(jump(x)))")
        }
        let wob = voice { 226 * pow(2, 0.4 * sin(2 * .pi * 5.5 * $0) / 12) }; tp_insert_set(t, 0, -1); tp_insert_set(t, 0, vt); set(t, vt, ["Correction/Speed": 60, "Correction/Keep Vibrato": 100]); let y = run(192000, ins: 2, outs: 2) { _, i in wob[i] }[0]
        let track = stride(from: 72000, to: 168000, by: 960).map { 1200 * log2(hzOf(y, $0, 3600, 222) / 220) }, mean = track.reduce(0, +) / Double(track.count), wide = track.max()! - track.min()!; check(abs(mean) < 10 && wide > 45, "vibrato survives while its centre is tuned (\(mean) cents off, \(wide) wide)")
        tp_insert_set(t, 0, -1)
    }
    let up = pitch("harmonizer", ["Global/Direct": -60, "Voice 1/Semitones": 7], 220); check(abs(1200 * log2(up / 329.6)) < 20, "Harmonizer shifts a fifth (\(up) Hz)")
    tp_reset()
}
if want("visuals") {
    print("Plugin displays: curves and test signals")
    _ = tp_strip_add(Int32(TP_MASTER), true); let t = tp_strip_add(Int32(TP_TRACK), true); tp_strip_set_input(t, 0, 0); live(t)
    func set(_ v: [String: Float], _ p: Int32) { var inf = TPPluginInfo(); tp_plugin_info(p, &inf); for (n, x) in v { var hit = false; for i in 0..<inf.paramCount { var q = TPParamInfo(); tp_plugin_param(p, i, &q); if String(cString: q.name) == n { tp_param_set(t, 0, i, x); hit = true } }; precondition(hit, n) } }
    // A steady level, held until it settles, must land where the drawn curve says.
    let cases: [(String, [String: Float])] = [("dynone", ["Threshold": -30, "Ratio": 6, "Makeup": 4, "Gate On": 1, "Open": -45]), ("busglue", ["Threshold": -24]), ("heritagecomp", ["Threshold": -30, "Gain": 5]), ("stringcomp", [:]), ("voicecomp", ["Comp": -24]), ("hybridcomp", ["Threshold": -30, "Mix": 50]), ("twolevel", ["Low Level": 8, "High Level": -20]), ("sourceexpander", ["Threshold": -20]), ("peaklimit1", ["Threshold": -12, "Ceiling": -2]), ("peaklimit2", ["Threshold": -12]), ("trackstrip", ["Makeup": 3])]
    for (u, v) in cases { let p = tp_plugin_find(u); var worst: Float = 0; for d in [-50, -34, -22, -9] as [Float] { tp_insert_set(t, 0, p); set(v, p); tp_insert_tap(t, 0, true); let a = pow(10, d / 20), tone = u == "sourceexpander", o = run(144000, ins: 1, outs: 2) { _, i in tone ? a * Float(sin(Double(i) * .pi / 24)) : a }[0], end = tone ? peak(o.suffix(4800)) : o.last!; var x = d, y: Float = 0, l: Float = 0, r: Float = 0; tp_insert_transfer(t, 0, &x, &y, 1); tp_insert_level(t, 0, &l, &r); worst = max(worst, abs(db(end) - y), abs(db(l) - d)) }; check(worst < 0.8, "\(u) sits on its curve (furthest off \(worst) dB)") }
    func probe(_ x: [Float]) -> [Float] { var l = x, r = x; tp_probe_run(tp_probe_new(t, 0), &l, &r, Int32(x.count)); return l }
    var hit = [Float](repeating: 0, count: 72000); hit[0] = 1; var p = tp_plugin_find("hybriddelay"); tp_insert_set(t, 0, p); set(["Delay": 400, "Feedback": 0], p); let e = probe(hit), at = e.indices.max { abs(e[$0]) < abs(e[$1]) }!; check(abs(at - 19200) < 60, "a 400 ms echo shows at \(Double(at) / 48) ms")
    p = tp_plugin_find("impulseverb"); tp_insert_set(t, 0, p); set(["Space": 3], p); let v = probe(hit); check(rms(v[24000..<28800]) > 1e-4, "a chosen space reaches the drawing"); tp_probe_run(tp_probe_new(t, 0), nil, nil, 0)
    p = tp_plugin_find("peaklimit2"); tp_insert_set(t, 0, p); let clean = probe((0..<4800).map { 0.3 * Float(sin(Double($0) * 0.05)) }); check(zip(clean, 0...).allSatisfy { abs($0 - 0.3 * Float(sin(Double($1) * 0.05))) < 1e-3 }, "a plugin's own delay is taken out"); tp_reset()
}
if want("load") {
    print("Load: 128 tracks, each with EQ + compressor + gate, 8 groups, 4 reverbs")
    tp_begin(); _ = tp_strip_add(Int32(TP_MASTER), true); let aux = (0..<4).map { _ in tp_strip_add(Int32(TP_AUX), true) }, g = (0..<8).map { _ in tp_strip_add(Int32(TP_GROUP), true) }
    for i in 0..<128 { let t = tp_strip_add(Int32(TP_TRACK), false); tp_strip_set_input(t, Int32(i), -1); live(t); tp_strip_set_parent(t, g[i / 16]); tp_send_set(t, 0, aux[i % 4], -10, false, true); for (k, u) in ["para10", "hybridcomp", "dynone"].enumerated() { tp_insert_set(t, Int32(k), tp_plugin_find(u)) } }
    for a in aux { tp_insert_set(a, 0, tp_plugin_find("heritageverb")) }; for x in g { tp_insert_set(x, 0, tp_plugin_find("busglue")) }; tp_commit()
    let t0 = Date(); run(48000, ins: 128, outs: 2, block: 256) { c, i in Float((i * 7919 + c) % 997) / 2000 }; let gen = Date(); var x: Float = 0; for c in 0..<128 { for i in 0..<48000 { x += Float((i * 7919 + c) % 997) / 2000 } }; let cost = Date().timeIntervalSince(gen); print(String(format: "        about %.0f%% of one core (single-threaded; the app spreads this over several) %@", (gen.timeIntervalSince(t0) - cost) * 100, x > 0 ? "" : " ")); tp_reset()
}
print(failures == 0 ? "\nAll passed." : "\n\(failures) failed."); exit(failures == 0 ? 0 : 1)
