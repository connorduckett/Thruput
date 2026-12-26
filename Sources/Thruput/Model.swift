import AppKit
import TPEngine

/// Everything saved in a session. Plain values: undo is a stack of these, and the engine is synced by comparing two.
struct Project: Codable, Equatable {
    var version = 1
    var name = "Untitled"
    var rate: Double = 48000
    var bits = 24
    var strips: [Strip] = []
    var markers: [Marker] = []
    var loopOn = false
    var loopStart: Int64 = 0
    var loopEnd: Int64 = 0
    var tempo: [TempoMark]?      // tempo changes; none means 120 all the way
    var click: ClickSetup?
    var bin: [Clip]?             // clips in the clip list that aren't on a track
    var tinted: Bool?            // colors follow the grouping; missing in older sessions

    func index(_ id: UUID) -> Int? { strips.firstIndex { $0.id == id } }
    subscript(id: UUID) -> Strip? {
        get { strips.first { $0.id == id } }
        set { if let i = index(id), let v = newValue { strips[i] = v } }
    }
    var trackCount: Int { strips.reduce(0) { $0 + ($1.kind == .track ? 1 : 0) } }
    var masters: [Strip] { strips.filter { $0.kind == .master } }
    var end: Int64 { strips.flatMap(\.clips).map { $0.start + $0.length }.max() ?? 0 }

    func depth(_ s: Strip) -> Int { var d = 0, p = s.parent; while let q = p, d < 16, let f = self[q] { d += 1; p = f.parent }; return d }
    /// Strips in display order, leaving out members of collapsed folders.
    var visible: [Strip] {
        let collapsed = Set(strips.filter { $0.kind.isFolder && $0.collapsed }.map(\.id))
        guard !collapsed.isEmpty else { return strips }
        let parents = Dictionary(uniqueKeysWithValues: strips.map { ($0.id, $0.parent) })
        return strips.filter { s in var p = s.parent, n = 0; while let q = p, n < 16 { if collapsed.contains(q) { return false }; p = parents[q] ?? nil; n += 1 }; return true }
    }
    func descendants(of id: UUID) -> Set<UUID> {
        var out: Set<UUID> = [], grew = true
        while grew { grew = false; for s in strips where !out.contains(s.id) { if let p = s.parent, p == id || out.contains(p) { out.insert(s.id); grew = true } } }
        return out
    }
    /// Folder members always sit directly after their folder.
    mutating func normaliseOrder() {
        var out: [Strip] = []; let ids = Set(strips.map(\.id))
        for i in strips.indices { if let p = strips[i].parent, !ids.contains(p) || self[p]?.kind.isFolder != true { strips[i].parent = nil } }
        let kids = Dictionary(grouping: strips) { $0.parent }
        func add(_ p: UUID?, _ d: Int) { for s in kids[p] ?? [] { out.append(s); if d < 16 { add(s.id, d + 1) } } }
        add(nil, 0); if out.count == strips.count { strips = out }
    }
}

enum Kind: Int, Codable {
    case track, aux, group, dca, master
    var isFolder: Bool { self == .group || self == .dca }
    var hasAudio: Bool { self != .dca }
    var label: String { ["Track", "Aux", "Group", "DCA", "LR"][rawValue] }
}

enum Output: Codable, Equatable, Hashable {
    case follow, none, hardware(Int), strip(UUID)
}

struct Strip: Codable, Equatable, Identifiable {
    var id = UUID()
    var kind: Kind
    var name: String
    var color = 0
    var stereo = false
    var fader: Float = 0, pan: Float = 0, trim: Float = 0
    var mute = false, solo = false, arm = false, monitor = false, phase = false
    var input = [-1, -1], playback = [-1, -1]
    var parent: UUID?
    var output = Output.follow
    var inserts = [Insert?](repeating: nil, count: Int(TP_MAX_INSERTS))
    var sends = [SendSlot?](repeating: nil, count: Int(TP_MAX_SENDS))
    var clips: [Clip] = []
    var collapsed = false
    // Optional so sessions from before automation still open
    var autos: [AutoLane]?
    var autoMode: AutoMode?
    var autoView: AutoTarget?
    var click: Bool?             // plays the click instead of clips
    var ownColor: Bool?          // picked by hand, so automatic colors leave it alone
}

struct Insert: Codable, Equatable {
    var uid: String
    var params: [Float]
    var bypass = false
    var key: UUID?
    var impulse: [String]?
}
struct SendSlot: Codable, Equatable { var dest: UUID; var level: Float = 0; var pre = false; var on = true }
struct Marker: Codable, Equatable, Identifiable { var id = UUID(); var name: String; var at: Int64 }
struct Clip: Codable, Equatable, Identifiable {
    var id = UUID()
    var name: String
    var files: [String]          // one or two mono files, relative to the session's Audio folder
    var start: Int64, offset: Int64 = 0, length: Int64
    var fadeIn: Int64 = 0, fadeOut: Int64 = 0
    var gain: Float = 0          // dB
    var lead: Int64?             // how much of a crossfade at the start lies before the cut
    var end: Int64 { start + length }
}

// MARK: - Plugin catalogue

struct ParamSpec {
    let name, unit, group: String, choices: [String], min, max, def: Float, type: Int32
    var isLog: Bool { type == Int32(TP_P_LOG) }; var isToggle: Bool { type == Int32(TP_P_TOGGLE) }; var isChoice: Bool { type == Int32(TP_P_CHOICE) }
    func norm(_ v: Float) -> CGFloat { CGFloat(isLog ? log(v / min) / log(max / min) : (v - min) / (max - min)) }
    func value(_ n: CGFloat) -> Float { let x = Float(Swift.min(1, Swift.max(0, n))); return isLog ? min * pow(max / min, x) : min + (max - min) * x }
    func text(_ v: Float) -> String {
        if isToggle { return v > 0.5 ? "On" : "Off" }; if isChoice { return choices[Swift.min(choices.count - 1, Int(v + 0.5))] }
        if unit == "Hz" { return v >= 1000 ? String(format: v >= 10000 ? "%.1f kHz" : "%.2f kHz", v / 1000) : String(format: v < 10 ? "%.2f Hz" : "%.0f Hz", v) }
        if unit == "ms" && v >= 1000 { return String(format: "%.2f s", v / 1000) }
        let a = abs(v), f = unit == "%" ? "%.0f" : a < 10 ? "%.1f" : a < 100 ? "%.1f" : "%.0f"
        return String(format: f, abs(v) < 0.05 ? 0 : v) + (unit.isEmpty ? "" : unit.hasPrefix(":") ? unit : " " + unit)
    }
    func parse(_ s: String) -> Float? {
        let t = s.lowercased().trimmingCharacters(in: .whitespaces); guard let n = Float(t.prefix { "0123456789.-+".contains($0) }) else { return nil }
        let rest = t.drop { "0123456789.-+ ".contains($0) }; let k: Float = unit == "Hz" && rest.hasPrefix("k") ? 1000 : unit == "ms" && rest.hasPrefix("s") ? 1000 : 1
        return Swift.min(max, Swift.max(min, n * k))
    }
}
struct PluginSpec: Identifiable {
    let index: Int32, uid, name, category, inspired, info: String, params: [ParamSpec], ui: Int32, sidechain: Bool, stereoOut: Bool
    let bandBase, bandStride, bandCount, bandOn, bandType, bandFreq, bandGain, bandQ: Int
    var id: String { uid }
    static let all: [PluginSpec] = (0..<tp_plugin_count()).map { i in
        var p = TPPluginInfo(); tp_plugin_info(i, &p); let s = { (c: UnsafePointer<CChar>?) in c.map { String(cString: $0) } ?? "" }
        let ps = (0..<p.paramCount).map { k -> ParamSpec in var q = TPParamInfo(); tp_plugin_param(i, k, &q); return ParamSpec(name: s(q.name), unit: s(q.unit), group: s(q.group), choices: s(q.choices).split(separator: "|").map(String.init), min: q.min, max: q.max, def: q.def, type: q.type) }
        return PluginSpec(index: i, uid: s(p.uid), name: s(p.name), category: s(p.category), inspired: s(p.inspired), info: s(p.info), params: ps, ui: p.ui, sidechain: p.sidechain, stereoOut: p.stereoOut, bandBase: Int(p.bandBase), bandStride: Int(p.bandStride), bandCount: Int(p.bandCount), bandOn: Int(p.bandOn), bandType: Int(p.bandType), bandFreq: Int(p.bandFreq), bandGain: Int(p.bandGain), bandQ: Int(p.bandQ))
    }
    static let byID = Dictionary(uniqueKeysWithValues: all.map { ($0.uid, $0) })
    var fresh: Insert { Insert(uid: uid, params: params.map(\.def)) }
}

// MARK: - Fader law

enum Fader {
    private static let pts: [(CGFloat, Float)] = [(0, -100), (0.04, -60), (0.14, -40), (0.32, -20), (0.52, -10), (0.76, 0), (1, 12)]
    static func position(_ db: Float) -> CGFloat { for i in 1..<pts.count where db <= pts[i].1 { let a = pts[i - 1], b = pts[i]; return a.0 + (b.0 - a.0) * CGFloat(max(0, (db - a.1) / (b.1 - a.1))) }; return 1 }
    static func db(_ p: CGFloat) -> Float { if p <= 0.004 { return -100 }; for i in 1..<pts.count where p <= pts[i].0 { let a = pts[i - 1], b = pts[i]; return a.1 + (b.1 - a.1) * Float((p - a.0) / (b.0 - a.0)) }; return 12 }
    static func text(_ db: Float) -> String { db <= -99 ? "-∞" : String(format: "%+.1f", abs(db) < 0.05 ? 0 : db).replacingOccurrences(of: "+0.0", with: "0.0") }
}
