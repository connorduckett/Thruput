import AVFoundation
import TPEngine

/// Loudness and tone of some audio.
struct Reading {
    var peak: Float, truePeak: Float, correlation: Float, octave: [Float], weighted: [Float], plain: [Float]
    static func db(_ x: Float) -> Float { x > 0 ? max(-120, 10 * log10(x)) : -120 }
    init(_ m: UnsafeMutableRawPointer) {
        var r = TPReading(); let n = Int(tp_meter_read(m, &r, nil, nil, 0)); var a = [Float](repeating: 0, count: n), b = a; tp_meter_read(m, &r, &a, &b, Int32(n)); peak = r.peak; truePeak = r.truePeak; correlation = r.correlation; weighted = a; plain = b
        octave = withUnsafeBytes(of: r.octave) { Array($0.bindMemory(to: Float.self)) }
    }
    private func windows(_ x: [Float], _ n: Int) -> [Float] { guard x.count >= n else { return x.isEmpty ? [] : [x.reduce(0, +) / Float(x.count)] }; var s = x[0..<n].reduce(0, +), o = [s / Float(n)]; for i in n..<x.count { s += x[i] - x[i - n]; o.append(max(0, s) / Float(n)) }; return o }
    static func lufs(_ x: Float) -> Float { x > 0 ? max(-120, -0.691 + 10 * log10(x)) : -120 }
    /// Integrated loudness with both gates of BS.1770.
    var integrated: Float { let w = windows(weighted, 4).filter { Self.lufs($0) > -70 }; guard !w.isEmpty else { return -120 }; let g = Self.lufs(w.reduce(0, +) / Float(w.count)) - 10, k = w.filter { Self.lufs($0) > g }; return Self.lufs(k.reduce(0, +) / Float(max(1, k.count))) }
    var loudest: Float { windows(weighted, 30).max().map(Self.lufs) ?? -120 }
    /// Average level while the part is actually playing, and how much of the time that is.
    var active: (rms: Float, share: Float) { guard let top = plain.max(), top > 0 else { return (-120, 0) }; let p = plain.sorted()[Int(Float(plain.count - 1) * 0.95)], k = plain.filter { $0 > p * 0.01 && $0 > 1e-8 }; return (Self.db(k.reduce(0, +) / Float(max(1, k.count))), Float(k.count) / Float(plain.count)) }
    func series(_ x: [Float], every s: Double, _ f: (Float) -> Float) -> [Double] { let n = max(1, Int((s * 10).rounded())); return stride(from: 0, to: x.count, by: n).map { i in let q = x[i..<min(x.count, i + n)]; return Double((f(q.reduce(0, +) / Float(q.count)) * 10).rounded() / 10) } }

    static func file(_ u: URL, from: Double, to: Double?) throws -> Reading {
        let f = try AVAudioFile(forReading: u), sr = f.processingFormat.sampleRate, m = tp_meter_new(sr)!; defer { tp_meter_free(m) }; f.framePosition = min(f.length, Int64(from * sr)); let end = min(f.length, to.map { Int64($0 * sr) } ?? f.length); let b = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: 131072)!
        while f.framePosition < end { try f.read(into: b, frameCount: AVAudioFrameCount(min(131072, end - f.framePosition))); if b.frameLength == 0 { break }; tp_meter_add(m, b.floatChannelData![0], b.format.channelCount > 1 ? b.floatChannelData![1] : nil, Int32(b.frameLength)) }
        return Reading(m)
    }
}
