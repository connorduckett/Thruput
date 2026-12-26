import Accelerate
import AppKit
import AVFoundation
import CoreML
import SwiftUI
import TPEngine

/// Which stems to make. Whatever isn't picked goes into the last stem, so together they always add up to the song.
struct StemChoice: Equatable {
    enum Vocals: Int { case off, together, split }
    var vocals = Vocals.split, drums = true, bass = true, rest = true, mute = true, toList = false
    static let presets: [(String, StemChoice)] = [("Vocals and music", .init(vocals: .together, drums: false, bass: false)), ("Vocals, drums, bass and the rest", .init(vocals: .together)), ("Everything Thruput can pull apart", .init())]
    /// The stems in track order.
    var names: [String] {
        var v: [String] = []; if vocals == .together { v.append("Vocals") }; if vocals == .split { v += ["Lead Vocal", "BGVs"] }; if drums { v.append("Drums") }; if bass { v.append("Bass") }; guard rest, !v.isEmpty else { return v }
        var left: [String] = []; if vocals == .off { left.append("Vocals") }; if !drums { left.append("Drums") }; if !bass { left.append("Bass") }
        v.append(left.isEmpty ? "Guitars, Keys and Other" : left == ["Drums", "Bass"] ? "Music" : "Everything Else"); return v
    }
    func samePick(_ o: StemChoice) -> Bool { vocals == o.vocals && drums == o.drums && bass == o.bass && rest == o.rest }
}

/// Pulls a finished recording apart with the Demucs model, on this Mac. Works on two mono files, or one.
final class StemSplitter {
    struct Problem: LocalizedError { let text: String; init(_ t: String) { text = t }; var errorDescription: String? { text } }
    static let N = 343_980, T = 336, F = 2048, rate = 44100.0, maxMinutes = 20.0
    private static let hop = 1024, size = 4096, lead = 1536, stride = N * 3 / 4   // the model reads 7.8 s at a time; passes overlap by a quarter
    private static var loaded: MLModel?
    /// The app carries the model ready to run. Builds run from the source folder compile it on first use.
    static func model() throws -> MLModel {
        if let m = loaded { return m }; let c = MLModelConfiguration(); c.computeUnits = .cpuAndGPU
        let u: URL; if let b = Bundle.main.resourceURL?.appendingPathComponent("Stems.mlmodelc"), FileManager.default.fileExists(atPath: b.path) { u = b } else { let p = URL(fileURLWithPath: "Models/Stems.mlpackage"); guard FileManager.default.fileExists(atPath: p.path) else { throw Problem("The part of Thruput that separates stems is missing. Download Thruput again.") }; u = try MLModel.compileModel(at: p) }
        let m = try MLModel(contentsOf: u, configuration: c); loaded = m; return m
    }

    // MARK: Spectra, laid out the way the model was trained

    private let fft = vDSP_create_fftsetup(12, FFTRadix(kFFTRadix2))!, window: [Float] = (0..<4096).map { (n: Int) -> Float in let a: Double = 2 * Double.pi * Double(n) / 4096; return Float(0.5 - 0.5 * cos(a)) }
    deinit { vDSP_destroy_fftsetup(fft) }
    /// `re` and `im` hold F bins by T frames.
    func forward(_ x: UnsafePointer<Float>, _ re: UnsafeMutablePointer<Float>, _ im: UnsafeMutablePointer<Float>) {
        let N = Self.N; var b = [Float](repeating: 0, count: Self.size), r = [Float](repeating: 0, count: Self.F), i = r; var k = Float(1.0 / 128)   // half for vDSP's scaling, a 64th for the model's
        for t in 0..<Self.T {
            let at = t * Self.hop - Self.lead; for n in 0..<Self.size { var q = at + n; if q < 0 { q = -q }; if q >= N { q = 2 * (N - 1) - q }; b[n] = x[q] * window[n] }
            r.withUnsafeMutableBufferPointer { r in i.withUnsafeMutableBufferPointer { i in var z = DSPSplitComplex(realp: r.baseAddress!, imagp: i.baseAddress!); b.withUnsafeBytes { vDSP_ctoz($0.bindMemory(to: DSPComplex.self).baseAddress!, 2, &z, 1, vDSP_Length(Self.F)) }; vDSP_fft_zrip(fft, &z, 1, 12, FFTDirection(FFT_FORWARD)); i[0] = 0; vDSP_vsmul(z.realp, 1, &k, re + t, Self.T, vDSP_Length(Self.F)); vDSP_vsmul(z.imagp, 1, &k, im + t, Self.T, vDSP_Length(Self.F)) } }
        }
    }
    /// Adds the signal back up from its spectrum.
    func inverse(_ re: UnsafePointer<Float>, _ im: UnsafePointer<Float>, into out: UnsafeMutablePointer<Float>) {
        let N = Self.N; var b = [Float](repeating: 0, count: Self.size), r = [Float](repeating: 0, count: Self.F), i = r; var k = Float(1.0 / 64 / 1.5)
        for t in 0..<Self.T {
            r.withUnsafeMutableBufferPointer { r in i.withUnsafeMutableBufferPointer { i in vDSP_vsmul(re + t, Self.T, &k, r.baseAddress!, 1, vDSP_Length(Self.F)); vDSP_vsmul(im + t, Self.T, &k, i.baseAddress!, 1, vDSP_Length(Self.F)); i[0] = 0; var z = DSPSplitComplex(realp: r.baseAddress!, imagp: i.baseAddress!); vDSP_fft_zrip(fft, &z, 1, 12, FFTDirection(FFT_INVERSE)); b.withUnsafeMutableBytes { vDSP_ztoc(&z, 1, $0.bindMemory(to: DSPComplex.self).baseAddress!, 2, vDSP_Length(Self.F)) } } }
            let at = t * Self.hop - Self.lead, a = max(0, -at), e = min(Self.size, N - at); if e > a { for n in a..<e { out[at + n] += b[n] * window[n] } }
        }
    }
    /// One 7.8-second pass over a stereo signal: drums, bass, other and vocals, two channels each.
    func pass(_ x: [Float], keep: Set<Int>) throws -> [Int: [Float]] {
        let N = Self.N, bins = Self.F * Self.T; let spec = try MLMultiArray(shape: [1, 4, Self.F as NSNumber, Self.T as NSNumber], dataType: .float32), wave = try MLMultiArray(shape: [1, 2, N as NSNumber], dataType: .float32)
        x.withUnsafeBufferPointer { x in let s = spec.dataPointer.assumingMemoryBound(to: Float.self); for c in 0..<2 { forward(x.baseAddress! + c * N, s + c * 2 * bins, s + (c * 2 + 1) * bins) }; wave.dataPointer.copyMemory(from: x.baseAddress!, byteCount: N * 8) }
        let o = try Self.model().prediction(from: MLDictionaryFeatureProvider(dictionary: ["spectrum": spec, "wave": wave])); guard let z = o.featureValue(for: "spectra")?.multiArrayValue, let w = o.featureValue(for: "waves")?.multiArrayValue else { throw Problem("The stem model gave no answer.") }
        let zs = Self.flat(z, 16, Self.F, Self.T), ws = Self.flat(w, 8, 1, N); var out: [Int: [Float]] = [:]
        for q in keep { var y = [Float](repeating: 0, count: N * 2); y.withUnsafeMutableBufferPointer { y in zs.withUnsafeBufferPointer { z in ws.withUnsafeBufferPointer { w in for c in 0..<2 { let d = y.baseAddress! + c * N, k = (q * 4 + c * 2) * bins; inverse(z.baseAddress! + k, z.baseAddress! + k + bins, into: d); vDSP_vadd(d, 1, w.baseAddress! + (q * 2 + c) * N, 1, d, 1, vDSP_Length(N)) } } } }; out[q] = y }
        return out
    }
    /// Copies an answer out of whatever layout the GPU left it in.
    private static func flat(_ a: MLMultiArray, _ c: Int, _ h: Int, _ w: Int) -> [Float] {
        var o = [Float](repeating: 0, count: c * h * w); let st = a.strides.map(\.intValue), sc = st[1], sh = a.shape.count == 4 ? st[2] : 0, sw = st.last!
        o.withUnsafeMutableBufferPointer { o in a.withUnsafeBytes { raw in for i in 0..<c { for j in 0..<h { let at = i * sc + j * sh, d = o.baseAddress! + (i * h + j) * w; if a.dataType == .float16 { var s = vImage_Buffer(data: UnsafeMutableRawPointer(mutating: raw.baseAddress! + at * 2), height: 1, width: vImagePixelCount(w), rowBytes: w * 2), t = vImage_Buffer(data: d, height: 1, width: vImagePixelCount(w), rowBytes: w * 4); vImageConvert_Planar16FtoPlanarF(&s, &t, 0) } else { let p = raw.baseAddress!.assumingMemoryBound(to: Float.self) + at; if sw == 1 { memcpy(d, p, w * 4) } else { for k in 0..<w { d[k] = p[k * sw] } } } } } } }; return o
    }
    /// The part of the vocals that sits in the middle: a lead is mixed there, backing vocals are spread to the sides.
    func middle(_ v: [Float]) -> [Float] {
        let N = Self.N, n = Self.F * Self.T, T = Self.T; var s = [[Float]](repeating: [Float](repeating: 0, count: n), count: 4)
        for c in 0..<2 { var a = [Float](repeating: 0, count: n), b = a; v.withUnsafeBufferPointer { forward($0.baseAddress! + c * N, &a, &b) }; s[c * 2] = a; s[c * 2 + 1] = b }
        var pow = [Float](repeating: 0, count: n), same = pow; for i in 0..<n { let a = s[0][i], b = s[1][i], c = s[2][i], d = s[3][i]; pow[i] = a * a + b * b + c * c + d * d; same[i] = 2 * (a * c + b * d) }
        var re = [Float](repeating: 0, count: n), im = re; for f in 0..<Self.F { for t in 0..<T { let i = f * T + t, l = t > 0 ? i - 1 : i, r = t < T - 1 ? i + 1 : i, p = pow[l] + pow[i] + pow[r] + 1e-12, q = max(0, min(1, (same[l] + same[i] + same[r]) / p)), g = q / (1 + q); re[i] = (s[0][i] + s[2][i]) * g; im[i] = (s[1][i] + s[3][i]) * g } }
        var o = [Float](repeating: 0, count: N); inverse(re, im, into: &o); return o + o
    }

    // MARK: A whole clip

    /// Streams stereo audio from one sample rate to another.
    final class Resampler {
        private let conv: AVAudioConverter?, inF: AVAudioFormat, outF: AVAudioFormat
        init(_ a: Double, _ b: Double) { inF = AVAudioFormat(standardFormatWithSampleRate: a, channels: 2)!; outF = AVAudioFormat(standardFormatWithSampleRate: b, channels: 2)!; conv = a == b ? nil : AVAudioConverter(from: inF, to: outF); conv?.sampleRateConverterQuality = AVAudioQuality.max.rawValue }
        func push(_ x: [[Float]], last: Bool) throws -> [[Float]] {
            guard let conv else { return x }; let n = x[0].count, ib = AVAudioPCMBuffer(pcmFormat: inF, frameCapacity: AVAudioFrameCount(max(1, n)))!, ob = AVAudioPCMBuffer(pcmFormat: outF, frameCapacity: 65536)!; ib.frameLength = AVAudioFrameCount(n); for c in 0..<2 where n > 0 { memcpy(ib.floatChannelData![c], x[c], n * 4) }
            var out: [[Float]] = [[], []], given = n == 0
            while true { var err: NSError?; ob.frameLength = 0; let st = conv.convert(to: ob, error: &err) { _, s in if given { s.pointee = last ? .endOfStream : .noDataNow; return nil }; given = true; s.pointee = .haveData; return ib }; if let err { throw err }; for c in 0..<2 { out[c] += UnsafeBufferPointer(start: ob.floatChannelData![c], count: Int(ob.frameLength)) }; if st != .haveData || ob.frameLength == 0 { return out } }
        }
    }
    static func read(_ u: [URL], _ at: Int64, _ n: Int) throws -> [[Float]] {
        try u.map { f in let a = try AVAudioFile(forReading: f); a.framePosition = min(at, a.length); let b = AVAudioPCMBuffer(pcmFormat: a.processingFormat, frameCapacity: 1 << 18)!; var o = [Float](); o.reserveCapacity(n); while o.count < n, a.framePosition < a.length { try a.read(into: b, frameCount: AVAudioFrameCount(min(1 << 18, n - o.count))); if b.frameLength == 0 { break }; o += UnsafeBufferPointer(start: b.floatChannelData![0], count: Int(b.frameLength)) }; if o.count < n { o += [Float](repeating: 0, count: n - o.count) }; return o }
    }
    struct Stem { let name: String, files: [String], level: Float }   // level: average, dBFS
    /// Writes each stem as a pair of files, exactly as long as the clip. nil when it was cancelled.
    func run(_ files: [URL], offset: Int64, length: Int, rate: Double, _ pick: StemChoice, into dir: URL, base: String, stop: () -> Bool, progress: (Float) -> Void) throws -> [Stem]? {
        guard Double(length) / rate <= Self.maxMinutes * 60 else { throw Problem("Thruput separates up to \(Int(Self.maxMinutes)) minutes at a time. Split the clip into songs first.") }; _ = try Self.model(); progress(0.02)
        var x = try Self.read(files, offset, length); if x.count == 1 { x.append(x[0]) }; let N = Self.N; let y: [[Float]] = try Resampler(rate, Self.rate).push(x, last: true), total = y[0].count
        var mean = 0.0, sq = 0.0; for i in 0..<total { let m = Double(y[0][i] + y[1][i]) / 2; mean += m; sq += m * m }; mean /= Double(max(1, total)); let dev = (sq / Double(max(1, total)) - mean * mean).squareRoot(); guard dev > 1e-6 else { throw Problem("That clip is silent.") }
        let mu = Float(mean), sd = Float(dev), split = pick.vocals == .split && files.count > 1; var need: [(Int, String)] = []; if pick.vocals != .off { need.append((3, "Vocals")) }; if pick.drums { need.append((0, "Drums")) }; if pick.bass { need.append((1, "Bass")) }; guard !need.isEmpty else { throw Problem("Pick at least one stem.") }
        // Outgoing lanes: the model's stems, then the lead when it is wanted by itself
        let lanes = need.count + (split ? 1 : 0), res = (0..<lanes).map { _ in Resampler(Self.rate, rate) }; var acc = [[Float]](repeating: [Float](repeating: 0, count: N * 2), count: lanes), wsum = [Float](repeating: 0, count: N); let fade: [Float] = (0..<N).map { Float(min($0 + 1, N - $0)) / Float(N / 2) }
        let names = pick.names.filter { split || $0 != "BGVs" }, tag = UUID().uuidString.prefix(6), clean = base.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-"), paths = names.map { n in (1...2).map { "\(clean) \(n)_\(tag)_\($0).wav" } }; try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let w = paths.map { $0.map { tp_writer_open(dir.appendingPathComponent($0).path, rate, 32) } }; var open = true, done = false; func shut() { if open { open = false; w.joined().forEach { if let q = $0 { tp_writer_close(q) } } } }
        defer { shut(); if !done { paths.joined().forEach { try? FileManager.default.removeItem(at: dir.appendingPathComponent($0)) } } }; guard w.joined().allSatisfy({ $0 != nil }) else { throw Problem("Thruput couldn't write to the session's Audio folder.") }
        var written = 0, power = [Double](repeating: 0, count: names.count)
        func emit(_ v: [[[Float]]]) {   // lanes, channel, frames at the session's rate
            let n = min(v[0][0].count, length - written); guard n > 0 else { return }
            for (k, name) in names.enumerated() { for c in 0..<2 {
                var o: [Float]; let voc = need.firstIndex { $0.0 == 3 }
                if name == "Lead Vocal" { o = Array(v[split ? lanes - 1 : voc!][c][0..<n]) } else if name == "BGVs" { o = [Float](repeating: 0, count: n); for i in 0..<n { o[i] = v[voc!][c][i] - v[lanes - 1][c][i] } } else if let q = need.firstIndex(where: { $0.1 == name }) { o = Array(v[q][c][0..<n]) }
                else { o = Array(x[c][written..<written + n]); for q in 0..<need.count { for i in 0..<n { o[i] -= v[q][c][i] } } }
                tp_writer_write(w[k][c], o, Int32(n)); var p: Float = 0; vDSP_svesq(o, 1, &p, vDSP_Length(n)); power[k] += Double(p) } }; written += n
        }
        var at = 0; while at < total {
            if stop() { return nil }
            try autoreleasepool {
                var b = [Float](repeating: 0, count: N * 2); let n = min(N, total - at); for c in 0..<2 { for i in 0..<n { b[c * N + i] = (y[c][at + i] - mu) / sd } }; let r = try pass(b, keep: Set(need.map(\.0)))
                for q in 0..<lanes { let s = q < need.count ? r[need[q].0]! : middle(r[3]!); for c in 0..<2 { for i in 0..<N { acc[q][c * N + i] += s[c * N + i] * fade[i] * sd } } }; for i in 0..<N { wsum[i] += fade[i] }
                let last = at + Self.stride >= total, m = last ? min(N, total - at) : Self.stride   // finished: no later pass reaches these
                emit(try (0..<lanes).map { q in try res[q].push((0..<2).map { c in (0..<m).map { acc[q][c * N + $0] / wsum[$0] } }, last: last) })
                for q in 0..<lanes { for c in 0..<2 { let k = c * N; for i in 0..<(N - m) { acc[q][k + i] = acc[q][k + m + i] }; for i in (N - m)..<N { acc[q][k + i] = 0 } } }; for i in 0..<(N - m) { wsum[i] = wsum[m + i] }; for i in (N - m)..<N { wsum[i] = 0 }
            }
            at += Self.stride; progress(0.02 + 0.98 * min(1, Float(at) / Float(total)))
        }
        if written < length { let z = [[Float]](repeating: [Float](repeating: 0, count: length - written), count: 2); emit([[[Float]]](repeating: z, count: lanes)) }
        shut(); done = true; return names.indices.map { Stem(name: names[$0], files: paths[$0], level: Float(10 * log10(max(1e-12, power[$0] / Double(2 * max(1, length)))))) }
    }
}

extension Session {
    /// Separates clips into stems on new tracks in a folder, lined up with the original. One undo step.
    func separate(_ clips: [Clip], _ pick: StemChoice, done: @escaping (Result<[String], Error>) -> Void) {
        func no(_ t: String) { done(.failure(StemSplitter.Problem(t))) }
        guard let dir = audioFolder, !clips.isEmpty else { return no("There is nothing to separate.") }; guard !recording, !busy else { return no("Thruput is busy with something else.") }; let count = pick.names.count, rate = project.rate; guard !pick.names.isEmpty else { return no("Pick at least one stem.") }
        guard pick.toList || project.trackCount + count <= Int(TP_MAX_TRACKS) else { return no("The stems need \(count) more tracks, and a session holds \(TP_MAX_TRACKS).") }
        let owner = project.strips.first { t in t.clips.contains { $0.id == clips[0].id } }, title = owner?.name ?? clips[0].name; busy = true; var cancel = false; let sheet = ProgressSheet("Separating “\(title)” into stems…") { cancel = true }, whole = clips.reduce(0) { $0 + Double($1.length) }
        DispatchQueue.global(qos: .userInitiated).async {
            func all() throws -> [[StemSplitter.Stem]]? {
                let sp = StemSplitter(); var out: [[StemSplitter.Stem]] = [], before = 0.0
                for c in clips {
                    let files = c.files.map { dir.appendingPathComponent($0) }, len = Double(c.length), b = before
                    let show = { (f: Float) in let p = Float((b + Double(f) * len) / whole); DispatchQueue.main.async { sheet.value = p } }
                    guard let v = try sp.run(files, offset: c.offset, length: Int(c.length), rate: rate, pick, into: dir, base: c.name, stop: { cancel }, progress: show) else { return nil }; out.append(v); before += len
                }
                return out
            }
            let r = Result { try all() }
            DispatchQueue.main.async { [self] in sheet.close(); busy = false
                switch r { case .failure(let e): done(.failure(e)); case .success(nil): done(.success([])); case .success(let v?): addStems(clips, v, pick, owner?.id, title); done(.success(v[0].map(\.name))) } }
        }
    }
    private func addStems(_ clips: [Clip], _ made: [[StemSplitter.Stem]], _ pick: StemChoice, _ owner: UUID?, _ title: String) {
        let names = made.flatMap { $0.map(\.name) }.reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
        let lanes = names.map { n in (n, zip(clips, made).compactMap { c, v -> Clip? in guard let s = v.first(where: { $0.name == n }) else { return nil }; var q = c; q.id = UUID(); q.name = "\(c.name) \(n)"; q.files = s.files; q.offset = 0; return q }) }
        edit("Separate into Stems") { p in
            if pick.toList { p.bin = (p.bin ?? []) + lanes.flatMap(\.1) } else {
                var f = Strip(kind: .group, name: "\(title) Stems"); f.stereo = true; let o = owner.flatMap { p[$0] }; if let o { f.parent = o.parent; f.output = o.output; f.fader = o.fader; f.trim = o.trim }
                p.strips.insert(f, at: owner.flatMap { p.index($0) }.map { $0 + 1 } ?? p.strips.firstIndex { $0.kind == .aux || $0.kind == .master } ?? p.strips.count); for (n, c) in lanes { p.addTrack(n, c, stereo: true, parent: f.id) }; p.normaliseOrder()
            }
            guard pick.mute, let owner, let o = p[owner] else { return }; let ids = Set(clips.map(\.id)), all = o.clips.allSatisfy { ids.contains($0.id) }
            if all { p[owner]?.mute = true } else { let gone = o.clips.filter { ids.contains($0.id) }; p[owner]?.clips.removeAll { ids.contains($0.id) }; p.shelve(gone) }   // other audio on the track still plays
        }
        if let b = made.first?.first(where: { $0.name == "BGVs" }), let l = made.first?.first(where: { $0.name == "Lead Vocal" }), b.level < l.level - 25 { warn("There is almost nothing on the BGVs stem", "The vocals in this recording all sit in the middle, so Thruput couldn't tell the backing vocals from the lead. They are together on Lead Vocal.") }
    }
}

/// Asks how far to separate a song.
enum StemsWindow {
    static func open(_ clips: [Clip]) {
        let s = Session.shared; guard !clips.isEmpty, !s.recording, !s.busy, let w = NSApp.mainWindow ?? NSApp.windows.first(where: { $0.contentView is RootView }), w.attachedSheet == nil else { return NSSound.beep() }; let placed = s.clip(clips[0].id) != nil
        let v = StemsPanel(title: clips.count == 1 ? clips[0].name : "\(clips.count) clips", mono: clips.contains { $0.files.count < 2 }, placed: placed) { pick in if let x = w.attachedSheet { w.endSheet(x) }; guard let pick else { return }
            DispatchQueue.main.async { s.separate(clips, pick) { if case .failure(let e) = $0 { warn("The stems weren't made", e.localizedDescription) } } } }
        w.beginSheet(NSWindow(contentViewController: NSHostingController(rootView: v)))
    }
}

struct StemsPanel: View {
    let title: String, mono: Bool, placed: Bool, done: (StemChoice?) -> Void
    @Local private var c = StemChoice()
    private var preset: Int { StemChoice.presets.firstIndex { c.samePick($0.1) } ?? -1 }
    init(title: String, mono: Bool, placed: Bool, done: @escaping (StemChoice?) -> Void) { self.title = title; self.mono = mono; self.placed = placed; self.done = done; var x = StemChoice(); if mono { x.vocals = .together }; if !placed { x.toList = false }; _c = Local(wrappedValue: x) }
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Separate into Stems").font(.title2.bold()); Text(title).foregroundStyle(.secondary).lineLimit(1)
            Picker("", selection: Binding(get: { preset }, set: { i in guard i >= 0 else { return }; let q = StemChoice.presets[i].1; c.vocals = mono && q.vocals == .split ? .together : q.vocals; c.drums = q.drums; c.bass = q.bass; c.rest = q.rest })) { ForEach(StemChoice.presets.indices, id: \.self) { i in if !(mono && i == 2) { Text(StemChoice.presets[i].0).tag(i) } } }.pickerStyle(.radioGroup).labelsHidden()
            Divider(); Text("Or pick the stems yourself").font(.headline)
            VStack(alignment: .leading, spacing: 7) {
                Toggle("Vocals", isOn: Binding(get: { c.vocals != .off }, set: { c.vocals = $0 ? (mono ? .together : .split) : .off }))
                Toggle("Lead vocal and BGVs on separate tracks", isOn: Binding(get: { c.vocals == .split }, set: { c.vocals = $0 ? .split : .together })).disabled(c.vocals == .off || mono).padding(.leading, 20)
                Text(mono ? "This needs a stereo recording." : "Works when the lead is in the middle and the BGVs are spread left and right. Some of each will be left in the other.").font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).padding(.leading, 40)
                Toggle("Drums, as one stem", isOn: $c.drums); Toggle("Bass", isOn: $c.bass); Toggle("Everything else: guitars, keys, strings and the rest", isOn: $c.rest)
            }
            Divider(); Picker("Put the stems", selection: $c.toList) { Text("On new tracks, in a folder").tag(false); Text("In the clip list only").tag(true) }.fixedSize(); if placed { Toggle("Mute the original", isOn: $c.mute) }
            Text("You'll get: \(c.names.filter { !mono || $0 != "BGVs" }.joined(separator: ", ")). The original recording isn't changed.").font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack { Spacer(); Button("Cancel") { done(nil) }.keyboardShortcut(.cancelAction); Button("Separate") { done(c) }.keyboardShortcut(.defaultAction).disabled(c.names.isEmpty) }
        }.padding(22).frame(width: 430)
    }
}
