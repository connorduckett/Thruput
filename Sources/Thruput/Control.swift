import AppKit
import AVFoundation
import TPEngine

/// Lets Claude work in the open session. Off until the user turns it on in Settings.
/// The app listens on a socket only this Mac user can open; `Thruput ctl '<json>'` is the client. Recording can't be started from here.
final class Control {
    static let shared = Control(); static var catching: [String]?
    static let guide = """
    One JSON object per command. Times are seconds or "m:ss". Levels are dB. Every command that edits is one undo step.
    "on" picks strips: a name, "#3" (position), a list of those, "in:Drums" (inside a folder), "tracks", "auxes", "groups", "dcas", "masters", "selected" or "all".

    {"do":"status"}                          session, transport, device, undo step
    {"do":"session","on":"all","full":true}  every strip; full adds plugin settings and clips
    {"do":"plugins","find":"vocal"}          plugins by name or by the Waves name they resemble; an exact name lists its controls
    {"do":"find","path":"Recordings/2026/Sunday AM/12/20/26"}   locates a folder however its slashes are written, and lists its audio
    {"do":"new","name":"...","folder":"...","rate":48000,"bits":24}    {"do":"open","path":"..."}    {"do":"save"}
    {"do":"add","kind":"track|aux|group|dca|master","count":4 or "names":[...],"stereo":false,"in":"Band","around":[strips to put inside a new folder]}
    {"do":"import","paths":[files or folders],"from":0,"to":300,"at":0,"names":[...],"in":"Drums"}   from/to take part of each file; track numbers and date stamps are left off the names unless "tidy":false
    {"do":"import",...,"list":true}          into the clip list only, not onto tracks
    {"do":"stems","on":"Song" or "clip":"name in the clip list","vocals":"split|together|off","drums":true,"bass":true,"rest":true,"mute":true,"list":false}   separates a finished song; split needs BGVs panned to the sides
    {"do":"set","on":...,"fader":-6,"faderBy":1.5,"pan":-100..100,"mute":true,"solo":false,"trim":0,"phase":false,"name":"...","color":0-7 or "auto","stereo":true,"in":"folder" or null,"output":"follow|none|<strip>|<hardware pair start>","input":1,"playback":1,"collapsed":false}
    {"do":"move","on":...,"before":"strip" or null}    {"do":"remove","on":...}    {"do":"select","on":...}
    {"do":"plugin","on":...,"slot":1,"name":"Para 10","set":{"Band 1/Gain":-3},"bypass":false,"key":"strip" or null}   no slot = the one already there by that name, else the first free slot. Slots 1-4 are bank A in the mixer, 5-8 bank B, 9-10 spare: use 1-8
    {"do":"plugin","on":...,"slot":1,"remove":true}    {"do":"copy","from":"Lead","slot":1,"on":...}   no slot copies the whole chain
    {"do":"send","on":...,"to":"Verb","level":-12,"pre":false,"enabled":true} or "remove":true
    {"do":"keep","on":...,"spans":[[10,42.5]],"fadeIn":1,"fadeOut":2}     keeps those times and cuts the rest
    {"do":"clips","on":...,"from":0,"to":9999,"gain":-2,"gainBy":1,"fadeIn":0.1,"fadeOut":0.5,"moveBy":-0.25,"split":[12.5],"delete":true}
    {"do":"automation","on":...,"what":"volume|pan|mute|send:Verb|plugin:1:Band 1/Gain|bypass:1","points":[[0,-10],[4,-3]],"mode":"read"}   points [] clears; "add":true keeps points outside the range given
    {"do":"markers","add":[{"name":"Verse","at":12}],"clear":true}    {"do":"loop","from":10,"to":20,"on":true}
    {"do":"tempo"}                           the tempo map; every tempo command answers with it
    {"do":"tempo","set":[{"at":0.52,"bpm":147,"beats":4,"beat":1,"glide":false}]}   replaces the map; a beat lands exactly on each "at", and "beat" says which one of the bar (1 = downbeat)
    {"do":"tempo","bpm":72,"at":10}   changes the tempo in force there    {"do":"tempo","scale":2} or 0.5    {"do":"tempo","shift":1}   moves beat 1 later
    {"do":"tempo","follow":<strips, best a click or the drums>,"bpm":147,"beats":4,"from":..,"to":..}   maps the click to the playing; bpm is a rough tempo, 0 = work it out
    {"do":"click","on":true,"sound":"Wood Block","accent":true,"split":1-4,"count":"none|one|two|halves|four","countPlay":false}   makes the click channel if needed; its strip is a normal one
    {"do":"measure","on":...,"tap":"clip|pre|post","from":0,"to":60,"step":5}   or "paths":[audio files] instead of "on"
    {"do":"drums","on":...,"grid":"1/16","strength":80,"leave":8,"swing":0,"sensitivity":35,"tempo":"steady|follow|<click track>","bpm":0,"pocket":true,"from":..,"to":..,"apply":false}
    {"do":"export","on":"Main LR","path":"...wav","from":0,"to":300,"bits":24,"replace":false}
    {"do":"play","at":30}    {"do":"stop"}    {"do":"undo"}    {"do":"redo"}
    {"do":"batch","name":"Vocal notes","steps":[{...},{...}]}   editing commands as one undo step; if one fails none happen
    """
    typealias J = [String: Any]
    private var s: Session { .shared }; private var fd: Int32 = -1, source: DispatchSourceRead?, running = false
    static var socketPath: String { if let p = ProcessInfo.processInfo.environment["THRUPUT_SOCKET"], !p.isEmpty { return p }; return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Thruput/control.sock").path }
    private static func address(_ path: String) -> sockaddr_un? { var a = sockaddr_un(); a.sun_family = sa_family_t(AF_UNIX); let b = Array(path.utf8); guard b.count < MemoryLayout.size(ofValue: a.sun_path) else { return nil }; withUnsafeMutableBytes(of: &a.sun_path) { $0.copyBytes(from: b) }; return a }
    private static func with<T>(_ a: sockaddr_un, _ f: (UnsafePointer<sockaddr>, socklen_t) -> T) -> T { var a = a; return withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { f($0, socklen_t(MemoryLayout<sockaddr_un>.size)) } } }

    // MARK: Socket

    func update() { if Prefs.control { start() } else { stop() } }
    func start() {
        guard fd < 0, let a = Self.address(Self.socketPath) else { return }; let dir = (Self.socketPath as NSString).deletingLastPathComponent; try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let probe = socket(AF_UNIX, SOCK_STREAM, 0), taken = Self.with(a) { connect(probe, $0, $1) } == 0; close(probe); if taken { return }; unlink(Self.socketPath)   // another copy of Thruput already answers
        let f = socket(AF_UNIX, SOCK_STREAM, 0), mask = umask(0o177), ok = Self.with(a) { bind(f, $0, $1) } == 0; umask(mask); guard ok, listen(f, 4) == 0 else { close(f); return }; _ = fcntl(f, F_SETFL, O_NONBLOCK); fd = f
        let src = DispatchSource.makeReadSource(fileDescriptor: f, queue: .global(qos: .userInitiated)); src.setEventHandler { [unowned self] in let c = accept(f, nil, nil); guard c >= 0 else { return }; var u: uid_t = 0, g: gid_t = 0; guard getpeereid(c, &u, &g) == 0, u == getuid() else { close(c); return }; var one: Int32 = 1; setsockopt(c, SOL_SOCKET, SO_NOSIGPIPE, &one, 4); _ = fcntl(c, F_SETFL, 0); DispatchQueue.global(qos: .userInitiated).async { self.serve(c) } }; src.setCancelHandler { close(f) }; src.resume(); source = src
    }
    func stop() { guard fd >= 0 else { return }; source?.cancel(); source = nil; fd = -1; unlink(Self.socketPath) }
    private static func readAll(_ c: Int32) -> Data { var d = Data(), b = [UInt8](repeating: 0, count: 65536); while d.count < 32 << 20 { let n = read(c, &b, b.count); if n <= 0 { break }; d.append(contentsOf: b[0..<n]) }; return d }
    private static func writeAll(_ c: Int32, _ d: Data) { d.withUnsafeBytes { p in var o = 0; while o < p.count { let n = write(c, p.baseAddress! + o, p.count - o); if n <= 0 { return }; o += n } } }
    private func serve(_ c: Int32) {
        let d = Self.readAll(c); let reply = { (j: J) in var j = j; if j["ok"] == nil { j["ok"] = true }; Self.writeAll(c, (try? JSONSerialization.data(withJSONObject: j, options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data("{\"ok\":false,\"error\":\"unprintable reply\"}".utf8)); close(c) }
        guard let j = try? JSONSerialization.jsonObject(with: d) as? J else { return reply(["ok": false, "error": "That isn't a JSON object. Run: Thruput ctl help"]) }; DispatchQueue.main.async { self.run(j) { r in DispatchQueue.global().async { reply(r) } } }
    }
    /// `Thruput ctl <json>`: sends one command to the running app and prints the answer.
    static func client(_ a: [String]) -> Never {
        let text = a.first == "-" ? String(decoding: FileHandle.standardInput.readDataToEndOfFile(), as: UTF8.self) : a.joined(separator: " "); if text.isEmpty || text == "help" { print(guide); exit(0) }; let body = text.hasPrefix("{") ? text : "{\"do\":\"\(text)\"}"
        let f = socket(AF_UNIX, SOCK_STREAM, 0); guard let ad = address(socketPath), with(ad, { connect(f, $0, $1) }) == 0 else { print("{\"ok\":false,\"error\":\"Thruput isn't listening. Open it, then turn on Settings > Claude > Let Claude work in Thruput.\"}"); exit(2) }
        writeAll(f, Data(body.utf8)); shutdown(f, SHUT_WR); let r = readAll(f); print(String(decoding: r, as: UTF8.self)); exit((try? JSONSerialization.jsonObject(with: r) as? J)?["ok"] as? Bool == true ? 0 : 1)
    }

    // MARK: Commands

    private func fail(_ m: String) -> Error { DrumFix.Problem(m) }
    /// Runs one command on the main thread. Long jobs answer later.
    func run(_ j: J, _ reply: @escaping (J) -> Void) {
        guard !running else { return reply(["ok": false, "error": "Still working on the last command."]) }; running = true; Self.catching = []
        let done = { [self] (r: Result<J, Error>) in let w = Self.catching ?? []; Self.catching = nil; running = false; switch r { case .success(var v): if !w.isEmpty { v["warnings"] = w }; reply(v); case .failure(let e): var v: J = ["ok": false, "error": e.localizedDescription]; if !w.isEmpty { v["warnings"] = w }; reply(v) } }
        do {
            guard let verb = j["do"] as? String else { throw fail("Say what to do, like {\"do\":\"status\"}.") }; if !["help", "status", "plugins", "find", "new", "open"].contains(verb), s.folder == nil { throw fail("No session is open. Use new or open.") }
            if s.recording, !["help", "status", "session", "plugins", "find"].contains(verb) { throw fail("Thruput is recording. Nothing can change until it stops.") }; if s.busy { throw fail("Thruput is busy with another job.") }
            if NSApp.modalWindow != nil || NSApp.windows.contains(where: { $0.attachedSheet != nil }), !["help", "status", "session", "plugins", "find"].contains(verb), !(["new", "open"].contains(verb) && s.folder == nil) { throw fail("A dialog is open in Thruput. Close it first.") }
            switch verb {
            case "help": done(.success(["help": Self.guide])); case "status": done(.success(status())); case "plugins": done(.success(try plugins(j)))
            case "session": done(.success(["name": s.project.name, "strips": try (j["on"] == nil ? s.project.strips : pick(j["on"])).map { describe($0, j["full"] as? Bool ?? false) }, "markers": s.project.markers.map { ["name": $0.name, "at": sec($0.at)] as J }, "clipList": (s.project.bin ?? []).map { ["name": $0.name, "seconds": sec($0.length)] as J }, "length": sec(s.project.end)]))
            case "find": let p = try str(j, "path"); DispatchQueue.global(qos: .userInitiated).async { let r = Result { try self.find(p) }; DispatchQueue.main.async { done(r) } }
            case "new": try new(j); done(.success(status())); case "open": let u = try located(str(j, "path")); try AppDelegate.shared.openFor(u); done(.success(status())); case "save": s.save(); done(.success(["saved": s.projectFile?.path ?? ""]))
            case "import": try importFiles(j, done); case "measure": try measure(j, done); case "drums": try drums(j, done); case "stems": try stems(j, done); case "tempo" where j["follow"] != nil: try follow(j, done); case "export": try export(j, done)
            case "play": if let t = j["at"] { s.locate(try time(t)) }; if !s.playing { s.playStop() }; done(.success(["playing": s.playing])); case "stop": s.stop(); done(.success(["position": sec(s.position)]))
            case "undo": guard let n = s.undoName else { throw fail("There is nothing to undo.") }; s.undo(); done(.success(["undid": n])); case "redo": guard let n = s.redoName else { throw fail("There is nothing to redo.") }; s.redo(); done(.success(["redid": n]))
            case "select": s.selectedStrips = Set(try pick(j["on"]).map(\.id)); done(.success([:]))
            case "batch": let v = j["steps"] as? [J] ?? []; guard !v.isEmpty else { throw fail("steps is empty.") }; var out: [J] = []; try s.together("Claude: " + (j["name"] as? String ?? "Changes")) { for (i, x) in v.enumerated() { do { out.append(try edit(x)) } catch { throw fail("Step \(i + 1): \(error.localizedDescription) Nothing was changed.") } } }; done(.success(["steps": out]))
            default: var out: J = [:]; try s.together("Claude: \(verb.capitalized)") { out = try edit(j) }; done(.success(out)) }
        } catch { done(.failure(error)) }
    }
    private func edit(_ j: J) throws -> J {
        switch j["do"] as? String ?? "" {
        case "add": return try add(j); case "set": return try set(j); case "plugin": return try plugin(j); case "copy": return try copy(j); case "send": return try send(j); case "keep": return try keep(j); case "clips": return try clips(j); case "automation": return try automation(j)
        case "remove": let v = try pick(j["on"]); s.remove(Set(v.map(\.id))); return ["removed": v.map(\.name)]
        case "move": let v = Set(try pick(j["on"]).map(\.id)), a = try j["before"].flatMap { $0 is NSNull ? nil : $0 }.map { try one($0) }; s.move(v, before: a?.id, parent: a?.parent); return [:]
        case "markers": let new = try (j["add"] as? [J] ?? []).map { Marker(name: $0["name"] as? String ?? "Marker", at: try time($0["at"] ?? 0)) }; s.edit("Markers") { if j["clear"] as? Bool == true { $0.markers = [] }; $0.markers += new; $0.markers.sort { $0.at < $1.at } }; return ["markers": s.project.markers.count]
        case "loop": let a = try j["from"].map(time), b = try j["to"].map(time); if let a, let b, b <= a { throw fail("The loop has to end after it starts.") }; s.edit("Loop") { if let a { $0.loopStart = a }; if let b { $0.loopEnd = b }; $0.loopOn = j["on"] as? Bool ?? true }; return [:]
        case "tempo": return try tempo(j); case "click": return try click(j)
        case let v: throw fail("There is no command called “\(v)” that edits. Run help for the list.") }
    }

    // MARK: Click and tempo

    private func tempoMap() -> J { ["tempo": s.project.marks.map { m -> J in var o: J = ["at": sec(m.at), "bpm": (m.bpm * 1000).rounded() / 1000, "beats": m.beats, "beat": (m.beat ?? 0) + 1]; if m.glide == true { o["glide"] = true }; return o }] }
    private func bpm(_ v: Any?) throws -> Double { guard let b = num(v), TempoMark.range.contains(b) else { throw fail("bpm has to be from 20 to 400.") }; return b }
    private func perBar(_ v: Any?) throws -> Int { guard let n = num(v), n >= 1, n <= 16, n == n.rounded() else { throw fail("beats is how many in a bar, from 1 to 16.") }; return Int(n) }
    private func tempo(_ j: J) throws -> J {
        if let v = j["set"] as? [J] {
            guard !v.isEmpty, v.count <= 4000 else { throw fail("set needs at least one tempo.") }; let m = try v.map { x -> TempoMark in var t = TempoMark(at: max(0, try time(x["at"] ?? 0)), bpm: try bpm(x["bpm"])); if let b = x["beats"] { t.beats = try perBar(b) }; if let b = num(x["beat"]) { guard b >= 1, b <= Double(t.beats) else { throw fail("beat has to be from 1 to \(t.beats).") }; t.beat = b == 1 ? nil : Int(b) - 1 }; if x["glide"] as? Bool == true { t.glide = true }; return t }.sorted { $0.at < $1.at }
            guard zip(m, m.dropFirst()).allSatisfy({ $1.at > $0.at }) else { throw fail("Two tempos are at the same time.") }; s.edit("Tempo") { $0.tempo = m }
        } else if j["bpm"] != nil || j["beats"] != nil { let b = try j["bpm"].map(bpm), n = try j["beats"].map(perBar), p = s.project, id = p.marks[p.markIndex(try j["at"].map(time) ?? s.position)].id; s.edit("Tempo") { $0.setMark(id) { if let b { $0.bpm = b }; if let n { $0.beats = n } } } }
        else if let k = num(j["scale"]) { guard k > 0, s.project.marks.allSatisfy({ TempoMark.range.contains($0.bpm * k) }) else { throw fail("That would take the tempo outside 20 to 400.") }; s.edit("Scale Tempo") { $0.scaleTempo(k) } }
        else if let n = num(j["shift"]) { guard abs(n) <= 16 else { throw fail("shift is a number of beats.") }; s.edit("Move Beat 1") { p in let k = Int(n); p.tempo = p.marks.map { var x = $0; x.beat = (((x.beat ?? 0) - k) % x.beats + x.beats) % x.beats; return x } } }
        return tempoMap()
    }
    private func follow(_ j: J, _ done: @escaping (Result<J, Error>) -> Void) throws {
        let ids = try pick(j["follow"]).map(\.id), b = try j["bpm"].flatMap { num($0) == 0 ? nil : $0 }.map(bpm) ?? 0, n = try j["beats"].map(perBar) ?? s.project.marks[0].beats, a = try j["from"].map(time), z = try j["to"].map(time)
        s.followTempo(ids, hint: b, beats: n, from: a, to: z) { [self] r in done(r.map { v in var o = tempoMap(); o["changes"] = v.changes; o["slowest"] = (v.low * 100).rounded() / 100; o["fastest"] = (v.high * 100).rounded() / 100; return o }) }
    }
    private func click(_ j: J) throws -> J {
        var c = s.project.clicker; if let v = j["on"] as? Bool { c.on = v }; if let v = j["accent"] as? Bool { c.accent = v }; if let v = j["countPlay"] as? Bool { c.countPlay = v }
        if let v = j["sound"] as? String { guard let n = (ClickSound.builtIn + ClickSound.imported).first(where: { $0 == v || ClickSound.title($0).caseInsensitiveCompare(v) == .orderedSame }) else { throw fail("There is no click sound called “\(v)”. There are: " + (ClickSound.builtIn + ClickSound.imported.map(ClickSound.title)).joined(separator: ", ")) }; c.sound = n }
        if let v = num(j["split"]) { guard (1...4).contains(v), v == v.rounded() else { throw fail("split is 1 to 4.") }; c.split = Int(v) }; if let v = j["count"] as? String { guard let k = ClickSetup.Count.allCases.first(where: { "\($0)" == v }) else { throw fail("count is none, one, two, halves or four.") }; c.count = k }
        if j.keys.contains(where: { $0 != "do" }) { s.setClick("Click") { $0 = c } }; return ["on": c.on, "sound": ClickSound.title(c.sound), "accent": c.accent, "split": c.split, "count": "\(c.count)", "countPlay": c.countPlay, "strip": s.project.clickTrack?.name ?? NSNull()] as J
    }

    // MARK: Reading values

    private func sec(_ f: Int64) -> Double { (Double(f) / s.project.rate * 1000).rounded() / 1000 }
    private func r1(_ v: Float) -> Double { (Double(v) * 10).rounded() / 10 }
    private func num(_ v: Any?) -> Double? { if let n = v as? NSNumber { return n.doubleValue }; return (v as? String).flatMap(Double.init) }
    private func str(_ j: J, _ k: String) throws -> String { guard let v = j[k] as? String, !v.isEmpty else { throw fail("“\(k)” is missing.") }; return v }
    private func seconds(_ v: Any) throws -> Double { if let n = num(v) { return n }; if let t = v as? String { let p = t.split(separator: ":").map { Double($0) }; if !p.contains(where: { $0 == nil }), !p.isEmpty { return p.reduce(0) { $0 * 60 + $1! } } }; throw fail("“\(v)” isn't a time. Use seconds or m:ss.") }
    private func time(_ v: Any) throws -> Int64 { let t = try seconds(v); guard t.isFinite, abs(t) < 1e6 else { throw fail("That time is out of range.") }; return Int64((t * s.project.rate).rounded()) }
    private func one(_ v: Any) throws -> Strip { let a = try pick(v); guard a.count == 1 else { throw fail("“\(v)” matches \(a.count) strips. Name one.") }; return a[0] }
    private func pick(_ v: Any?) throws -> [Strip] {
        let p = s.project; if let l = v as? [Any] { var seen = Set<UUID>(); return try l.flatMap { try pick($0) }.filter { seen.insert($0.id).inserted } }; guard let t = v as? String else { throw fail("Say which strips with “on”.") }
        let kinds: [String: Kind] = ["tracks": .track, "auxes": .aux, "groups": .group, "dcas": .dca, "masters": .master]
        let named = p.strips.filter { $0.name == t }, loose = named.isEmpty ? p.strips.filter { $0.name.compare(t, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame } : named; if loose.count == 1 { return loose }; if loose.count > 1 { throw fail("There are \(loose.count) strips called “\(t)”. Use their positions: " + loose.map { "#\(p.index($0.id)! + 1)" }.joined(separator: ", ")) }
        if t == "all" { return p.strips }; if t == "selected" { return p.strips.filter { s.selectedStrips.contains($0.id) } }; if let k = kinds[t] { return p.strips.filter { $0.kind == k } }
        if t.hasPrefix("#"), let n = Int(t.dropFirst()), n > 0, n <= p.strips.count { return [p.strips[n - 1]] }; if t.hasPrefix("in:") { let f = try one(String(t.dropFirst(3))), d = p.descendants(of: f.id); return p.strips.filter { d.contains($0.id) } }
        throw fail("There is no strip called “\(t)”.")
    }

    // MARK: Describing

    private func status() -> J {
        let p = s.project; var st = TPStatus(); tp_status(&st); return ["app": Updater.version, "session": s.folder == nil ? NSNull() : ["name": p.name, "path": s.projectFile?.path ?? "", "rate": p.rate, "bits": p.bits, "length": sec(p.end), "tracks": p.trackCount, "strips": p.strips.count] as J, "mode": s.virtualMode ? "virtual playback" : "recording", "playing": s.playing, "recording": s.recording, "position": sec(s.position), "loop": ["from": sec(p.loopStart), "to": sec(p.loopEnd), "on": p.loopOn] as J, "selected": p.strips.filter { s.selectedStrips.contains($0.id) }.map(\.name), "lastEdit": s.undoName ?? NSNull(), "audio": st.running ? "\(st.inputs) in, \(st.outputs) out" : s.audioError ?? "stopped"]
    }
    private func describe(_ t: Strip, _ full: Bool) -> J {
        let p = s.project; var o: J = ["n": p.index(t.id)! + 1, "name": t.name, "kind": t.kind.label.lowercased(), "fader": t.fader <= -99 ? "off" : r1(t.fader)]; if t.click == true { o["click"] = true }; if let q = t.parent { o["in"] = p[q]?.name }; if t.kind.hasAudio { o["pan"] = Int((t.pan * 100).rounded()); o["output"] = StripMenus.outputName(t) }; if t.mute { o["mute"] = true }; if t.solo { o["solo"] = true }; if t.stereo { o["stereo"] = true }; if t.trim != 0 { o["trim"] = r1(t.trim) }; if t.phase { o["phase"] = true }
        let ins = t.inserts.enumerated().compactMap { k, x -> J? in guard let x, let sp = PluginSpec.byID[x.uid] else { return nil }; var i: J = ["slot": k + 1, "name": sp.name]; if x.bypass { i["bypass"] = true }; if let q = x.key { i["key"] = p[q]?.name }; let on = sp.params.indices.filter { $0 < x.params.count && (full || x.params[$0] != sp.params[$0].def) }; if !on.isEmpty { i["set"] = Dictionary(on.map { (label(sp, $0), sp.params[$0].text(x.params[$0])) }, uniquingKeysWith: { a, _ in a }) }; return i }; if !ins.isEmpty { o["plugins"] = ins }
        let snd = t.sends.compactMap { $0 }.map { x -> J in ["to": p[x.dest]?.name ?? "-", "level": x.level <= -99 ? "off" : r1(x.level), "pre": x.pre, "enabled": x.on] }; if !snd.isEmpty { o["sends"] = snd }; if let a = t.autos { o["automated"] = a.map { t.title($0.target) }; o["automation"] = t.mode.label.lowercased() }
        if t.kind == .track { o["clips"] = full ? t.clips.map { ["name": $0.name, "from": sec($0.start), "to": sec($0.end), "gain": r1($0.gain), "fadeIn": sec($0.fadeIn), "fadeOut": sec($0.fadeOut), "files": $0.files] as J } : t.clips.count; o["input"] = t.input[0] + 1 }; return o
    }
    private func label(_ sp: PluginSpec, _ i: Int) -> String { sp.params[i].group.isEmpty ? sp.params[i].name : sp.params[i].group + "/" + sp.params[i].name }
    private func spec(_ n: String) throws -> PluginSpec { let a = PluginSpec.all; if let x = a.first(where: { $0.uid == n || $0.name.caseInsensitiveCompare(n) == .orderedSame }) { return x }; let m = a.filter { $0.name.localizedCaseInsensitiveContains(n) || $0.inspired.localizedCaseInsensitiveContains(n) }; if m.count == 1 { return m[0] }; throw fail(m.isEmpty ? "There is no plugin like “\(n)”." : "“\(n)” could be " + m.prefix(8).map(\.name).joined(separator: ", ") + ".") }
    private func plugins(_ j: J) throws -> J {
        let q = j["find"] as? String ?? ""; let v = PluginSpec.all.filter { q.isEmpty || ($0.name + " " + $0.inspired + " " + $0.category + " " + $0.info).localizedCaseInsensitiveContains(q) }; if q.isEmpty || v.count > 1, (try? spec(q))?.name.caseInsensitiveCompare(q) != .orderedSame { return ["plugins": v.map { ["name": $0.name, "like": $0.inspired, "category": $0.category, "about": $0.info] }] }
        let sp = try spec(q); return ["name": sp.name, "like": sp.inspired, "about": sp.info, "takesKey": sp.sidechain, "controls": sp.params.indices.map { i -> J in let x = sp.params[i]; var o: J = ["name": label(sp, i), "default": x.text(x.def)]; if x.isChoice { o["choices"] = x.choices } else if x.isToggle { o["choices"] = ["On", "Off"] } else { o["min"] = Double(x.min); o["max"] = Double(x.max); o["unit"] = x.unit }; return o }]
    }

    // MARK: Files

    /// Finds a path however it was written: Finder shows ":" in names as "/", so a folder called 12/20/26 is one name, not three.
    static func locate(_ raw: String) -> [URL] {
        let fm = FileManager.default, t = (raw as NSString).expandingTildeInPath; if fm.fileExists(atPath: t) { return [URL(fileURLWithPath: t)] }; let parts = t.split(separator: "/").map(String.init).filter { !$0.isEmpty }; guard !parts.isEmpty else { return [] }
        func list(_ d: String) -> [String] { ((try? fm.contentsOfDirectory(atPath: d.isEmpty ? "/" : d)) ?? []).filter { !$0.hasPrefix(".") } }; func same(_ a: String, _ b: String) -> Bool { a.compare(b, options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]) == .orderedSame }
        func down(_ d: String, _ i: Int) -> [String] { if i == parts.count { return [d] }; let names = list(d); var o: [String] = []; for k in stride(from: parts.count, to: i, by: -1) { let want = parts[i..<k].joined(separator: ":"); for n in names where same(n, want) { o += down(d + "/" + n, k) } }; return o }
        let home = NSHomeDirectory(), vols = list("/Volumes").map { "/Volumes/" + $0 }; var roots = raw.hasPrefix("/") ? [""] : [home, "/Volumes"] + ["Desktop", "Documents", "Music", "Downloads"].map { home + "/" + $0 } + vols; var hits = roots.flatMap { down($0, 0) }
        if hits.isEmpty { roots = (vols + ["Documents", "Music", "Desktop"].map { home + "/" + $0 }).filter { $0 != "/Volumes/Macintosh HD" }.flatMap { r in list(r).map { r + "/" + $0 } }; hits = roots.flatMap { down($0, 0) } }   // one level further in
        if hits.isEmpty, parts.count > 1, let v = vols.first(where: { same(($0 as NSString).lastPathComponent, parts[0]) }) { hits = down(v, 1) }; var seen = Set<String>(); return hits.filter { seen.insert($0).inserted }.map { URL(fileURLWithPath: $0) }
    }
    private func located(_ p: String) throws -> URL { let h = Self.locate(p); guard let u = h.first else { throw fail("Nothing was found at “\(p)”. If it is on a server, check that it is connected.") }; guard h.count == 1 else { throw fail("“\(p)” could be: " + h.map(\.path).joined(separator: ", ")) }; return u }
    static let kinds: Set<String> = ["wav", "aif", "aiff", "caf", "mp3", "m4a", "flac", "w64", "rf64", "bwf"]
    private static func audio(_ u: URL, deep: Bool) -> [URL] { var d: ObjCBool = false; FileManager.default.fileExists(atPath: u.path, isDirectory: &d); if !d.boolValue { return [u] }; let e = FileManager.default.enumerator(at: u, includingPropertiesForKeys: nil, options: deep ? [.skipsHiddenFiles] : [.skipsHiddenFiles, .skipsSubdirectoryDescendants]); return (e?.compactMap { $0 as? URL } ?? []).filter { kinds.contains($0.pathExtension.lowercased()) }.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending } }
    private func find(_ p: String) throws -> J {
        let h = Self.locate(p); guard !h.isEmpty else { throw fail("Nothing was found at “\(p)”. If it is on a server, check that it is connected.") }
        return ["matches": h.map { u -> J in let a = Self.audio(u, deep: true); return ["path": u.path, "folders": ((try? FileManager.default.contentsOfDirectory(at: u, includingPropertiesForKeys: [.isDirectoryKey], options: .skipsHiddenFiles)) ?? []).filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }.map(\.lastPathComponent).sorted(), "audio": a.prefix(400).map { x -> J in var o: J = ["path": x.path]; if a.count <= 200, let f = try? AVAudioFile(forReading: x) { o["seconds"] = (Double(f.length) / f.fileFormat.sampleRate * 10).rounded() / 10; o["rate"] = f.fileFormat.sampleRate; o["channels"] = Int(f.fileFormat.channelCount) }; return o }, "count": a.count] }]
    }
    private func new(_ j: J) throws {
        let n = try str(j, "name").replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-").trimmingCharacters(in: .whitespaces); guard !n.isEmpty, !n.hasPrefix(".") else { throw fail("Pick another name.") }; let dir = try (j["folder"] as? String).map(located) ?? Prefs.folder, u = dir.appendingPathComponent(n); guard !FileManager.default.fileExists(atPath: u.path) else { throw fail("There is already something called “\(n)” in \(dir.path).") }
        let rate = num(j["rate"]) ?? 48000, bits = Int(num(j["bits"]) ?? 24); guard [44100, 48000, 88200, 96000].contains(rate), [16, 24, 32].contains(bits) else { throw fail("Use 44100, 48000, 88200 or 96000 Hz, and 16, 24 or 32 bits.") }; try AppDelegate.shared.replaceSession { try s.create(at: u, name: n, rate: rate, bits: bits) }
    }
    private func importFiles(_ j: J, _ done: @escaping (Result<J, Error>) -> Void) throws {
        guard let l = j["paths"] as? [String] ?? (j["paths"] as? String).map({ [$0] }), !l.isEmpty else { throw fail("paths is missing.") }; let from = try j["from"].map(seconds) ?? 0, to = try j["to"].map(seconds), at = try j["at"].map(time) ?? 0, parent = try j["in"].map { try one($0) }; if let q = parent, !q.kind.isFolder { throw fail("“\(q.name)” isn't a folder.") }; if let to, to <= from { throw fail("“to” has to be after “from”.") }
        let given = j["names"] as? [String] ?? [], tidy = j["tidy"] as? Bool ?? true, list = j["list"] as? Bool ?? false; DispatchQueue.global(qos: .userInitiated).async { let r = Result { try l.flatMap { Self.audio(try self.located($0), deep: false) } }
            DispatchQueue.main.async { [self] in switch r { case .failure(let e): done(.failure(e)); case .success(let u):
                guard !u.isEmpty else { return done(.failure(fail("There are no audio files there."))) }; var names = given; if names.isEmpty, tidy { let t = u.map { u -> String in let n = u.deletingPathExtension().lastPathComponent, q = n.replacingOccurrences(of: "^[0-9]{1,3}[-_ .]+(?=.*[A-Za-z])|[-_ ]+[0-9]{6}[-_][0-9]{4,6}$", with: "", options: .regularExpression).trimmingCharacters(in: .whitespaces); return q.isEmpty ? n : q }; if Set(t).count == t.count { names = t } }   // "02-Kick In-260913_0925" becomes "Kick In"
                if !names.isEmpty, names.count != u.count { return done(.failure(fail("There are \(u.count) files but \(names.count) names."))) }; if s.recording || s.busy { return done(.failure(fail("Thruput is busy."))) }
                s.importAudio(u, from: from, to: to, at: max(0, at), names: names, parent: parent?.id, toList: list) { [self] ids, bad in if list, bad.isEmpty { return done(.success(["clipList": (s.project.bin ?? []).map(\.name)])) }; if ids.isEmpty { return done(.failure(fail(bad.joined(separator: "; ")))) }; var o: J = ["added": ids.compactMap { s.project[$0]?.name }]; if !bad.isEmpty { o["problems"] = bad }; done(.success(o)) } } } }
    }

    // MARK: Editing

    private func add(_ j: J) throws -> J {
        let kinds: [String: Kind] = ["track": .track, "aux": .aux, "group": .group, "dca": .dca, "master": .master]; guard let k = kinds[j["kind"] as? String ?? "track"] else { throw fail("kind is track, aux, group, dca or master.") }; let names = j["names"] as? [String] ?? [], n = names.isEmpty ? Int(num(j["count"]) ?? 1) : names.count; guard n > 0, s.project.strips.count + n <= Int(TP_MAX_STRIPS), k != .track || s.project.trackCount + n <= Int(TP_MAX_TRACKS) else { throw fail("That doesn't fit: a session holds \(TP_MAX_TRACKS) tracks and \(TP_MAX_STRIPS) strips.") }
        let parent = try j["in"].map { try one($0) }, around = try Set((j["around"].map { try pick($0) } ?? []).map(\.id)); if let q = parent, !q.kind.isFolder || k == .master { throw fail("“\(q.name)” can't hold that.") }; if !around.isEmpty, !k.isFolder || n != 1 { throw fail("“around” is for making one folder.") }
        var ids: [UUID] = []; if k == .track { ids = s.addTracks(n, stereo: j["stereo"] as? Bool ?? false, names: names) } else { for i in 0..<n { let id = s.add(k, around: around); ids.append(id); if i < names.count { s.update { $0[id]?.name = names[i] } } } }
        if let q = parent { s.update { p in for i in ids { p[i]?.parent = q.id }; p.normaliseOrder() } }; return ["added": ids.compactMap { s.project[$0]?.name }]
    }
    private func set(_ j: J) throws -> J {
        let v = try pick(j["on"]), known: Set = ["do", "on", "fader", "faderBy", "pan", "mute", "solo", "trim", "trimBy", "phase", "name", "color", "stereo", "in", "output", "input", "playback", "collapsed"]; if let k = j.keys.first(where: { !known.contains($0) }) { throw fail("set doesn't know “\(k)”.") }; if j["name"] != nil, v.count != 1 { throw fail("Rename one strip at a time.") }
        var parent: UUID??; if let q = j["in"] { if q is NSNull { parent = .some(nil) } else { let f = try one(q); guard f.kind.isFolder else { throw fail("“\(f.name)” isn't a folder.") }; for t in v where t.id == f.id || s.project.descendants(of: t.id).contains(f.id) { throw fail("“\(t.name)” can't go inside itself.") }; parent = .some(f.id) } }
        var out: Output?; if let o = j["output"] { if let n = num(o) { guard n >= 1 else { throw fail("Hardware outputs start at 1.") }; out = .hardware(Int(n) - 1) } else if let t = o as? String { if t == "follow" { out = .follow } else if t == "none" { out = Output.none } else { let d = try one(t); guard [.master, .group, .aux].contains(d.kind) else { throw fail("“\(d.name)” can't receive audio.") }; for x in v where x.id == d.id || !s.canRoute(x.id, d.id) { throw fail("Sending “\(x.name)” to “\(d.name)” would feed back.") }; out = .strip(d.id) } } }
        let fader = j["fader"].flatMap { $0 as? String == "off" ? -100 : num($0) }; s.update { p in for t in v { guard let i = p.index(t.id) else { continue }
            if let f = fader { p.strips[i].fader = Float(max(-100, min(12, f))) }; if let d = num(j["faderBy"]) { p.strips[i].fader = max(-100, min(12, p.strips[i].fader + Float(d))) }; if let x = num(j["pan"]), t.kind.hasAudio { p.strips[i].pan = Float(max(-100, min(100, x)) / 100) }; if let b = j["mute"] as? Bool { p.strips[i].mute = b }; if let b = j["solo"] as? Bool, t.kind != .master { p.strips[i].solo = b }; if let x = num(j["trim"]) { p.strips[i].trim = Float(max(-60, min(60, x))) }; if let x = num(j["trimBy"]) { p.strips[i].trim = max(-60, min(60, p.strips[i].trim + Float(x))) }; if let b = j["phase"] as? Bool { p.strips[i].phase = b }
            if let n = j["name"] as? String, !n.isEmpty { p.strips[i].name = n }; if let c = num(j["color"]) { p.strips[i].color = max(0, min(7, Int(c))); p.strips[i].ownColor = true } else if j["color"] as? String == "auto" { p.strips[i].ownColor = nil }; if let b = j["stereo"] as? Bool, t.kind == .track { p.strips[i].stereo = b; for k in [\Strip.input, \Strip.playback] { let a = p.strips[i][keyPath: k][0]; p.strips[i][keyPath: k] = [a, b && a >= 0 ? a + 1 : -1] } }; if let b = j["collapsed"] as? Bool { p.strips[i].collapsed = b }; if let q = parent, t.kind != .master { p.strips[i].parent = q }; if let o = out, t.kind.hasAudio { p.strips[i].output = o }
            for (n, k) in [("input", \Strip.input), ("playback", \Strip.playback)] { if let c = num(j[n]), t.kind == .track { let a = Int(c) - 1; p.strips[i][keyPath: k] = a < 0 || a >= Int(TP_MAX_IO) ? [-1, -1] : [a, p.strips[i].stereo ? a + 1 : -1] } } }; p.normaliseOrder() }
        return ["strips": v.compactMap { s.project[$0.id] }.map { ["name": $0.name, "fader": r1($0.fader)] as J }]
    }
    private func value(_ sp: PluginSpec, _ i: Int, _ v: Any) throws -> Float {
        let p = sp.params[i]; if p.isToggle { if let b = v as? Bool { return b ? 1 : 0 }; if let t = v as? String { return ["on", "true", "1"].contains(t.lowercased()) ? 1 : 0 } }; if p.isChoice, let t = v as? String { guard let k = p.choices.firstIndex(where: { $0.caseInsensitiveCompare(t) == .orderedSame }) else { throw fail("\(label(sp, i)) is one of: " + p.choices.joined(separator: ", ")) }; return Float(k) }
        guard let n = num(v).map(Float.init) ?? (v as? String).flatMap(p.parse), n.isFinite else { throw fail("“\(v)” isn't a value for \(label(sp, i)).") }; guard n >= p.min - 0.001, n <= p.max + 0.001 else { throw fail("\(label(sp, i)) goes from \(p.text(p.min)) to \(p.text(p.max)).") }; return max(p.min, min(p.max, n))
    }
    private func param(_ sp: PluginSpec, _ n: String) throws -> Int { if let i = sp.params.indices.first(where: { label(sp, $0).caseInsensitiveCompare(n) == .orderedSame }) { return i }; let m = sp.params.indices.filter { sp.params[$0].name.caseInsensitiveCompare(n) == .orderedSame }; if m.count == 1 { return m[0] }; throw fail("\(sp.name) has " + (m.isEmpty ? "no control called “\(n)”. It has: " + sp.params.indices.map { label(sp, $0) }.joined(separator: ", ") : "several called “\(n)”: " + m.map { label(sp, $0) }.joined(separator: ", ")) + ".") }
    private func slot(_ j: J) throws -> Int? { guard let v = num(j["slot"]) else { return nil }; guard v >= 1, v <= Double(TP_MAX_INSERTS) else { throw fail("Slots go from 1 to \(TP_MAX_INSERTS).") }; return Int(v) - 1 }
    private func plugin(_ j: J) throws -> J {
        let v = try pick(j["on"]).filter { $0.kind.hasAudio }, given = try slot(j), sp = try (j["name"] as? String).map(spec), vals = j["set"] as? J ?? [:]; guard !v.isEmpty else { throw fail("A DCA folder has no audio, so it can't hold plugins.") }; if sp == nil, given == nil { throw fail("Name the plugin or its slot.") }; var used: [J] = []; let key = try j["key"].map { $0 is NSNull ? nil : try one($0) }
        for t in v {
            let cur = s.project[t.id]!; guard let k = given ?? cur.inserts.firstIndex(where: { $0?.uid == sp!.uid }) ?? cur.inserts.firstIndex(where: { $0 == nil }) else { throw fail("“\(t.name)” has no free plugin slot.") }
            if j["remove"] as? Bool == true { s.update { $0[t.id]?.setInsert(k, nil) }; continue }; if let sp, cur.inserts[k]?.uid != sp.uid { s.update { $0[t.id]?.setInsert(k, sp.fresh) } }; guard let x = s.project[t.id]!.inserts[k], let at = PluginSpec.byID[x.uid] else { throw fail("“\(t.name)” has nothing in slot \(k + 1).") }
            let ch = try vals.map { n, v in let i = try param(at, n); return (i, try value(at, i, v)) }; if case .some(.some(let q)) = key, !at.sidechain || q.id == t.id || !s.canRoute(q.id, t.id) { throw fail(at.sidechain ? "“\(q.name)” can't key “\(t.name)” without feeding back." : "\(at.name) doesn't take a key.") }
            s.update { p in for (i, v) in ch { p[t.id]?.inserts[k]?.params[i] = v }; if let b = j["bypass"] as? Bool { p[t.id]?.inserts[k]?.bypass = b }; if let q = key { p[t.id]?.inserts[k]?.key = q?.id } }; used.append(["strip": t.name, "slot": k + 1, "name": at.name])
        }
        return ["plugins": used]
    }
    private func copy(_ j: J) throws -> J {
        guard let f = j["from"] else { throw fail("Say which strip to copy “from”.") }; let a = try one(f), v = try pick(j["on"]).filter { $0.id != a.id && $0.kind.hasAudio }, k = try slot(j); if let k, a.inserts[k] == nil { throw fail("“\(a.name)” has nothing in slot \(k + 1).") }
        s.update { p in for t in v { for i in a.inserts.indices where k == nil || i == k { p[t.id]?.setInsert(i, a.inserts[i].map { StripMenus.fit($0, t.id) }) } } }; return ["copied": v.map(\.name)]
    }
    private func send(_ j: J) throws -> J {
        guard let to = j["to"] else { throw fail("Say where to send “to”.") }; let d = try one(to), v = try pick(j["on"]).filter { $0.kind.hasAudio && $0.kind != .master && $0.id != d.id }; guard d.kind.hasAudio, d.kind != .track else { throw fail("“\(d.name)” can't receive sends.") }
        for t in v { let k = t.sends.firstIndex { $0?.dest == d.id }; if j["remove"] as? Bool == true { if let k { s.update { $0[t.id]?.clearSend(k) } }; continue }; guard let q = k ?? t.sends.firstIndex(where: { $0 == nil }) else { throw fail("“\(t.name)” has no free send.") }; guard s.canRoute(t.id, d.id) else { throw fail("Sending “\(t.name)” to “\(d.name)” would feed back.") }
            s.update { p in if k == nil { p[t.id]?.sends[q] = SendSlot(dest: d.id) }; if let l = self.num(j["level"]) { p[t.id]?.sends[q]?.level = Float(max(-100, min(12, l))) }; if let b = j["pre"] as? Bool { p[t.id]?.sends[q]?.pre = b }; if let b = j["enabled"] as? Bool { p[t.id]?.sends[q]?.on = b } } }
        return ["to": d.name, "from": v.map(\.name)]
    }
    private func keep(_ j: J) throws -> J {
        let v = try pick(j["on"]).filter { $0.kind == .track }, fi = try time(j["fadeIn"] ?? 0.5), fo = try time(j["fadeOut"] ?? 1), sp = try (j["spans"] as? [[Any]] ?? []).map { a -> (Int64, Int64) in guard a.count == 2 else { throw fail("Each span is [from, to].") }; let x = (try time(a[0]), try time(a[1])); guard x.1 > x.0 else { throw fail("A span has to end after it starts.") }; return x }.sorted { $0.0 < $1.0 }; guard !sp.isEmpty else { throw fail("spans is empty. To silence a track, mute it.") }; var n = 0
        s.update { p in for t in v { var o: [Clip] = []; for (a, b) in sp { for c in t.clips { let lo = max(a, c.start), hi = min(b, c.end); guard hi > lo else { continue }; var q = c; q.id = UUID(); q.start = lo; q.offset += lo - c.start; q.length = hi - lo; q.fadeIn = lo > c.start ? min(fi, q.length / 2) : min(c.fadeIn, q.length); q.fadeOut = hi < c.end ? min(fo, q.length / 2) : min(c.fadeOut, q.length); o.append(q) } }; n += o.count; p[t.id]?.clips = o } }; return ["clips": n]
    }
    private func clips(_ j: J) throws -> J {
        let v = try Set(pick(j["on"]).map(\.id)), a = try j["from"].map(time) ?? 0, b = try j["to"].map(time) ?? Int64.max, cuts = try (j["split"] as? [Any] ?? []).map(time).sorted(), fi = try j["fadeIn"].map(time), fo = try j["fadeOut"].map(time), mv = try j["moveBy"].map(time) ?? 0; var n = 0
        s.update { p in var gone: [Clip] = []; defer { p.shelve(gone) }; for i in p.strips.indices where v.contains(p.strips[i].id) {
            var l = p.strips[i].clips; for at in cuts { l = l.flatMap { c -> [Clip] in guard at > c.start, at < c.end else { return [c] }; var x = c, y = c; x.length = at - c.start; x.fadeOut = 0; x.fadeIn = min(x.fadeIn, x.length); y.id = UUID(); y.start = at; y.offset += x.length; y.length -= x.length; y.fadeIn = 0; y.fadeOut = min(y.fadeOut, y.length); return [x, y] } }
            p.strips[i].clips = l.compactMap { c in guard c.start < b, c.end > a else { return c }; n += 1; if j["delete"] as? Bool == true { gone.append(c); return nil }; var c = c; if let g = self.num(j["gain"]) { c.gain = Float(max(-60, min(36, g))) }; if let g = self.num(j["gainBy"]) { c.gain = max(-60, min(36, c.gain + Float(g))) }; if let f = fi { c.fadeIn = max(0, min(f, c.length - min(c.fadeOut, c.length))) }; if let f = fo { c.fadeOut = max(0, min(f, c.length - c.fadeIn)) }; c.start = max(0, c.start + mv); return c } } }; return ["clips": n]
    }
    private func automation(_ j: J) throws -> J {
        let v = try pick(j["on"]); if let m = j["mode"] as? String { guard let x = AutoMode.allCases.first(where: { $0.label.lowercased() == m.lowercased() }) else { throw fail("mode is off, read, touch, latch or write.") }; s.update { p in for t in v { p[t.id]?.autoMode = x } } }; guard let raw = j["points"] as? [[Any]] else { return [:] }; let w = try str(j, "what"); var n = 0
        for t in v {
            let q = w.split(separator: ":", maxSplits: 2).map(String.init); var g: AutoTarget, conv: (Any) throws -> Float = { [self] x in guard let d = num(x) else { throw fail("“\(x)” isn't a number.") }; return Float(Fader.position(Float(max(-100, min(12, d))))) }
            switch q.first ?? "" { case "volume": g = .fader; case "pan": g = .pan; conv = { [self] x in Float((max(-100, min(100, num(x) ?? 0)) + 100) / 200) }; case "mute": g = .mute; conv = { [self] x in (x as? Bool ?? ((num(x) ?? 0) > 0.5)) ? 1 : 0 }
            case "send": let d = try one(q.count > 1 ? q[1] : ""); guard let k = t.sends.firstIndex(where: { $0?.dest == d.id }) else { throw fail("“\(t.name)” has no send to “\(d.name)”.") }; g = .send(k)
            case "plugin", "bypass": guard q.count > 1, let k = Int(q[1]).map({ $0 - 1 }), t.inserts.indices.contains(k), let sp = t.inserts[k].flatMap({ PluginSpec.byID[$0.uid] }) else { throw fail("“\(t.name)” has no plugin there.") }; if q[0] == "bypass" { g = .bypass(k); conv = { [self] x in (x as? Bool ?? ((num(x) ?? 0) > 0.5)) ? 1 : 0 } } else { guard q.count > 2 else { throw fail("Name the control, like plugin:1:Band 1/Gain.") }; let i = try param(sp, q[2]); g = .param(k, i); conv = { [self] x in Float(sp.params[i].norm(try value(sp, i, x))) } }
            default: throw fail("what is volume, pan, mute, send:<aux>, plugin:<slot>:<control> or bypass:<slot>.") }
            guard t.canAutomate(g) else { throw fail("“\(t.name)” can't automate that.") }; var pts = try raw.map { a -> AutoPoint in guard a.count == 2 else { throw fail("Each point is [time, value].") }; return AutoPoint(max(0, try time(a[0])), try conv(a[1])) }.sorted { $0.at < $1.at }; pts = pts.enumerated().filter { i, x in i == 0 || x.at > pts[i - 1].at }.map(\.1)
            if j["add"] as? Bool == true, let a = pts.first?.at, let b = pts.last?.at { pts = (t.lane(g) ?? []).filter { $0.at < a } + pts + (t.lane(g) ?? []).filter { $0.at > b } }; n += pts.count; s.update { $0[t.id]?.setLane(g, pts) }
        }
        return ["points": n]
    }

    // MARK: Long jobs

    private func report(_ r: Reading, _ step: Double?) -> J {
        let a = r.active, names = ["31", "63", "125", "250", "500", "1k", "2k", "4k", "8k", "16k"]; var o: J = ["lufs": r1(r.integrated), "loudest3s": r1(r.loudest), "peak": r1(r.peak), "truePeak": r1(r.truePeak), "activeRMS": r1(a.rms), "activePercent": Int((a.share * 100).rounded()), "stereoCorrelation": (Double(r.correlation) * 100).rounded() / 100, "octavesVs1k": Dictionary(uniqueKeysWithValues: zip(names, r.octave.map(r1)))]; if let step { o["levels"] = r.series(r.plain, every: max(0.1, step), Reading.db) }; return o
    }
    private func measure(_ j: J, _ done: @escaping (Result<J, Error>) -> Void) throws {
        let step = num(j["step"])
        if let l = j["paths"] as? [String] { let from = try j["from"].map(seconds) ?? 0, to = try j["to"].map(seconds); DispatchQueue.global(qos: .userInitiated).async { let r = Result { () throws -> J in let u = try l.flatMap { Self.audio(try self.located($0), deep: false) }; var o = [J](repeating: [:], count: u.count); let lock = NSLock(), q = OperationQueue(); q.maxConcurrentOperationCount = 6
            for (i, f) in u.enumerated() { q.addOperation { var x: J; do { x = self.report(try Reading.file(f, from: from, to: to), step) } catch { x = ["error": error.localizedDescription] }; x["file"] = f.lastPathComponent; lock.lock(); o[i] = x; lock.unlock() } }; q.waitUntilAllOperationsAreFinished(); return ["files": o] }; DispatchQueue.main.async { done(r) } }; return }
        let v = try pick(j["on"] ?? "Main LR").filter { $0.kind.hasAudio }, a = try j["from"].map(time) ?? 0, b = min(try j["to"].map(time) ?? s.project.end, max(s.project.end, 1)), tap = j["tap"] as? String ?? "post"; guard !v.isEmpty, b > a else { throw fail("There is nothing to measure there.") }
        if tap == "clip" {
            let t = v.filter { $0.kind == .track }, c = t.map { s.engineClips($0.clips) }, rate = s.project.rate, h = tp_beat_open(c.flatMap { $0 }, c.map { Int32($0.count) }, Int32(t.count), rate)!
            return DispatchQueue.global(qos: .userInitiated).async { var o = [J](repeating: [:], count: t.count); let lock = NSLock(); DispatchQueue.concurrentPerform(iterations: t.count) { i in let m = tp_meter_new(rate)!; tp_beat_meter(h, Int32(i), a, b, m); var x = self.report(Reading(m), step); tp_meter_free(m); x["strip"] = t[i].name; lock.lock(); o[i] = x; lock.unlock() }; tp_beat_close(h); DispatchQueue.main.async { done(.success(["strips": o])) } }
        }
        s.render(v.map { ($0.id, nil, tap == "pre") }, from: a, to: b, title: "Measuring…", meters: true) { [self] ok, r in done(ok ? .success(["strips": zip(v, r).map { t, x -> J in var o = report(x, step); o["strip"] = t.name; return o }]) : .failure(fail("Measuring was cancelled."))) }
    }
    private func drums(_ j: J, _ done: @escaping (Result<J, Error>) -> Void) throws {
        let p = s.project, ids = try j["on"].map { try pick($0).map(\.id) } ?? DrumFix.guess(p); var q = DrumSettings(); if let g = j["grid"] as? String { guard let i = DrumSettings.grids.firstIndex(where: { $0.name == g || $0.name.replacingOccurrences(of: " triplet", with: "T") == g }) else { throw fail("grid is one of: " + DrumSettings.grids.map(\.name).joined(separator: ", ")) }; q.grid = i }
        for (k, w, r) in [("strength", \DrumSettings.strength, 0.0...100.0), ("leave", \.leave, 0...50), ("swing", \.swing, 0...100), ("sensitivity", \.sensitivity, 0...100), ("bpm", \.bpm, 0...300)] as [(String, WritableKeyPath<DrumSettings, Double>, ClosedRange<Double>)] { if let v = num(j[k]) { guard r.contains(v) else { throw fail("\(k) goes from \(Int(r.lowerBound)) to \(Int(r.upperBound)).") }; q[keyPath: w] = v } }; q.pocket = j["pocket"] as? Bool ?? true
        switch j["tempo"] as? String ?? "steady" { case "steady": q.tempo = .steady; case "follow": q.tempo = .follow; case let n: q.tempo = .click(try one(n).id) }; let c = ids.compactMap { p[$0] }.flatMap(\.clips), a = try j["from"].map(time) ?? c.map(\.start).min() ?? 0, b = try j["to"].map(time) ?? c.map(\.end).max() ?? 0
        DrumFix.shared.analyze(ids, from: a, to: b, q) { [self] r in switch r { case .failure(let e): done(.failure(e)); case .success(let d):
            if j["apply"] as? Bool == true { do { try s.together("Claude: Fix Drum Timing") { DrumFix.shared.apply(d) } } catch { return done(.failure(error)) } }; let bf = d.before.sorted(), af = d.after.sorted(), avg = { (x: [Double]) in x.isEmpty ? 0 : (x.reduce(0, +) / Double(x.count) * 10).rounded() / 10 }, far = d.hits.indices.filter { d.targets[$0] >= 0 }.sorted { abs(d.targets[$0] - d.hits[$0].at) > abs(d.targets[$1] - d.hits[$1].at) }.prefix(10)
            done(.success(["tracks": d.tracks.compactMap { p[$0]?.name }, "bpm": (d.bpm * 100).rounded() / 100, "hits": d.hits.count, "moved": d.moved, "cuts": d.slices.count - 1, "offGrid": d.loose, "averageOffMs": avg(bf), "worstOffMs": ((bf.last ?? 0) * 10).rounded() / 10, "averageAfterMs": avg(af), "pocketMs": (d.pocket * 10).rounded() / 10, "applied": j["apply"] as? Bool ?? false, "loosest": far.map { ["at": sec(d.hits[$0].at), "offMs": (Double(d.hits[$0].at - d.targets[$0]) / d.rate * 10000).rounded() / 10] }])) } }
    }
    private func stems(_ j: J, _ done: @escaping (Result<J, Error>) -> Void) throws {
        var c = StemChoice(); switch j["vocals"] as? String ?? "split" { case "split": c.vocals = .split; case "together": c.vocals = .together; case "off": c.vocals = .off; default: throw fail("vocals is split, together or off.") }; c.drums = j["drums"] as? Bool ?? true; c.bass = j["bass"] as? Bool ?? true; c.rest = j["rest"] as? Bool ?? true; c.mute = j["mute"] as? Bool ?? true; c.toList = j["list"] as? Bool ?? false
        let v: [Clip]; if let n = j["clip"] as? String { guard let x = s.project.bin?.first(where: { $0.name.caseInsensitiveCompare(n) == .orderedSame }) else { throw fail("There is no clip called “\(n)” waiting in the clip list.") }; v = [x] } else { let t = try one(j["on"] ?? ""); guard !t.clips.isEmpty else { throw fail("“\(t.name)” has no clips.") }; v = t.clips }
        if v.contains(where: { $0.files.count < 2 }), c.vocals == .split { c.vocals = .together }; s.separate(v, c) { r in done(r.flatMap { $0.isEmpty ? .failure(self.fail("Separating was cancelled.")) : .success(["stems": $0]) }) }
    }
    private func export(_ j: J, _ done: @escaping (Result<J, Error>) -> Void) throws {
        let v = try pick(j["on"] ?? "Main LR").filter { $0.kind.hasAudio }, raw = (try str(j, "path") as NSString).expandingTildeInPath, bits = Int(num(j["bits"]) ?? 24), a = try j["from"].map(time) ?? 0, b = try j["to"].map(time) ?? s.project.end; guard raw.hasPrefix("/") else { throw fail("Give the full path to export to.") }; guard b > a, !v.isEmpty else { throw fail("There is nothing to export.") }; guard [16, 24, 32].contains(bits) else { throw fail("bits is 16, 24 or 32.") }
        let many = v.count > 1, base = many ? raw : raw.lowercased().hasSuffix(".wav") ? raw : raw + ".wav", clean = { (n: String) in n.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-") }, paths = many ? v.enumerated().map { "\(base)/\(String(format: "%02d", $0 + 1)) \(clean($1.name)).wav" } : [base]; guard j["replace"] as? Bool == true || !paths.contains(where: { FileManager.default.fileExists(atPath: $0) }) else { throw fail("A file is already there. Pick another name, or pass “replace”: true.") }
        try FileManager.default.createDirectory(atPath: many ? base : (base as NSString).deletingLastPathComponent, withIntermediateDirectories: true); s.render(zip(v, paths).map { ($0.id, $1, false) }, from: a, to: b, bits: bits, title: "Exporting…", meters: true) { [self] ok, r in done(ok ? .success(["files": zip(paths, r).map { p, x -> J in var o = report(x, nil); o["path"] = p; return o }]) : .failure(fail("The export was cancelled or failed. Check the free space there."))) }
    }
}
