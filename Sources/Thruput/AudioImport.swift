import AVFoundation
import TPEngine

/// Converts any audio file macOS can read into one mono WAV per channel at the session rate.
enum AudioImport {
    static func convert(_ u: URL, into dir: URL, rate: Double, bits: Int, from: Double = 0, to: Double? = nil, progress: (Float) -> Void = { _ in }) throws -> ([String], Int64) {
        let src = try AVAudioFile(forReading: u), pf = src.processingFormat, chans = Int(pf.channelCount), first = min(src.length, Int64(max(0, from) * pf.sampleRate)), last = min(src.length, to.map { Int64($0 * pf.sampleRate) } ?? src.length); src.framePosition = first
        let out = pf.channelLayout.map { AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, interleaved: false, channelLayout: $0) } ?? AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: pf.channelCount, interleaved: false)
        guard let out, let conv = AVAudioConverter(from: pf, to: out) else { throw CocoaError(.fileReadCorruptFile) }
        conv.sampleRateConverterQuality = AVAudioQuality.max.rawValue; try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let base = u.deletingPathExtension().lastPathComponent, tag = UUID().uuidString.prefix(6), files = (0..<chans).map { "\(base)_\(tag)\(chans > 1 ? "_\($0 + 1)" : "").wav" }
        let w = files.map { tp_writer_open(dir.appendingPathComponent($0).path, rate, Int32(bits)) }; defer { w.forEach { tp_writer_close($0) } }; guard w.allSatisfy({ $0 != nil }) else { throw CocoaError(.fileWriteUnknown) }
        let ib = AVAudioPCMBuffer(pcmFormat: pf, frameCapacity: 65536)!, ob = AVAudioPCMBuffer(pcmFormat: out, frameCapacity: 65536)!; var total: Int64 = 0, err: NSError?, readError: Error?
        while true {
            let st = conv.convert(to: ob, error: &err) { _, s in
                if src.framePosition >= last { s.pointee = .endOfStream; return nil }
                do { try src.read(into: ib, frameCount: AVAudioFrameCount(min(65536, last - src.framePosition))) } catch { readError = error; s.pointee = .endOfStream; return nil }
                s.pointee = ib.frameLength > 0 ? .haveData : .endOfStream; return ib.frameLength > 0 ? ib : nil
            }
            if let e = readError ?? err { throw e }
            for c in 0..<chans { tp_writer_write(w[c], ob.floatChannelData![c], Int32(ob.frameLength)) }
            total += Int64(ob.frameLength); progress(Float(src.framePosition - first) / Float(max(1, last - first))); if st == .endOfStream || st == .error || ob.frameLength == 0 { break }
        }
        return (files, total)
    }
}
enum IRImport { static func run(_ u: URL, into d: URL, rate: Double) throws -> [String] { Array(try AudioImport.convert(u, into: d, rate: rate, bits: 32).0.prefix(2)) } }
