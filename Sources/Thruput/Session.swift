import AppKit
import AVFoundation
import TPEngine

extension Notification.Name { static let session = Notification.Name("session"), transport = Notification.Name("transport"), selection = Notification.Name("selection") }

struct Prefs {
    static let d = SelfCheck.isCheck ? UserDefaults(suiteName: "thruput.check.\(getpid())")! : .standard
    static func s(_ k: String) -> String { d.string(forKey: k) ?? "" }
    static var inputUID: String { get { s("in") } set { d.set(newValue, forKey: "in") } }
    static var outputUID: String { get { s("out") } set { d.set(newValue, forKey: "out") } }
    static var buffer: Int { get { d.object(forKey: "buffer") as? Int ?? 256 } set { d.set(newValue, forKey: "buffer") } }
    static var vpProcessed: Bool { get { d.bool(forKey: "vpProc") } set { d.set(newValue, forKey: "vpProc") } }
    static var vpMaster: Bool { get { d.bool(forKey: "vpMaster") } set { d.set(newValue, forKey: "vpMaster") } }
    static var insertRows: Int { get { d.object(forKey: "insRows") as? Int ?? 5 } set { d.set(newValue, forKey: "insRows") } }
    static var sendRows: Int { get { d.object(forKey: "sendRows") as? Int ?? 4 } set { d.set(newValue, forKey: "sendRows") } }
    static var fadersOnly: Bool { get { d.bool(forKey: "fadersOnly") } set { d.set(newValue, forKey: "fadersOnly") } }
    static var linkClips: Bool { get { d.object(forKey: "link") as? Bool ?? true } set { d.set(newValue, forKey: "link") } }
    static var follow: Bool { get { d.object(forKey: "follow") as? Bool ?? true } set { d.set(newValue, forKey: "follow") } }
    static var autoUpdate: Bool { get { d.object(forKey: "autoUpdate") as? Bool ?? true } set { d.set(newValue, forKey: "autoUpdate") } }
    static var folder: URL { get { d.string(forKey: "folder").map { URL(fileURLWithPath: $0) } ?? FileManager.default.urls(for: .musicDirectory, in: .userDomainMask)[0].appendingPathComponent("Thruput Sessions") } set { d.set(newValue.path, forKey: "folder") } }
    static var last: String { get { s("last") } set { d.set(newValue, forKey: "last") } }
    static var recents: [String] { get { d.stringArray(forKey: "recents") ?? [] } set { d.set(Array(newValue.prefix(8)), forKey: "recents") } }
}

/// The open session: owns the project value, mirrors it into the engine, and handles files, transport and takes.
final class Session {
    static let shared = Session()
    private(set) var project = Project()
    private(set) var folder: URL?
    private(set) var engineID: [UUID: Int32] = [:]
    private var synced: [UUID: Strip] = [:]
    private var undoStack: [(String, Project)] = [], redoStack: [(String, Project)] = [], pending: (String, Project)?
    private var saveTimer: Timer?, activity: NSObjectProtocol?
    var selectedStrips: Set<UUID> = [] { didSet { if oldValue != selectedStrips { NotificationCenter.default.post(name: .selection, object: nil) } } }
    var selectedClips: Set<UUID> = [] { didSet { if oldValue != selectedClips { NotificationCenter.default.post(name: .selection, object: nil) } } }
    private(set) var virtualMode = false
    private(set) var audioError: String?
    private(set) var busy = false
    var audioFolder: URL? { folder?.appendingPathComponent("Audio") }

    var playing: Bool { tp_is_playing() }
    var recording: Bool { tp_is_recording() }
    var position: Int64 { tp_position() }

    // MARK: Editing

    /// One undoable change.
    func edit(_ name: String, _ f: (inout Project) -> Void) { begin(name); update(f); end() }
    /// A gesture: begin, any number of updates, end. Undo returns to the state at begin.
    func begin(_ name: String) { if pending == nil { pending = (name, project) } }
    func update(_ f: (inout Project) -> Void) { var p = project; f(&p); apply(p) }
    func end() { guard let p = pending else { return }; pending = nil; if p.1 != project { undoStack.append(p); if undoStack.count > 200 { undoStack.removeFirst() }; redoStack = []; scheduleSave() } }
    var undoName: String? { undoStack.last?.0 }; var redoName: String? { redoStack.last?.0 }
    func undo() { guard !recording, let u = undoStack.popLast() else { return NSSound.beep() }; redoStack.append((u.0, project)); apply(u.1); scheduleSave() }
    func redo() { guard !recording, let u = redoStack.popLast() else { return NSSound.beep() }; undoStack.append((u.0, project)); apply(u.1); scheduleSave() }

    private func apply(_ p: Project) { guard p != project else { return }; let old = project; project = p; sync(old, p); NotificationCenter.default.post(name: .session, object: nil) }
    private func eid(_ u: UUID?) -> Int32 { u.flatMap { engineID[$0] } ?? -1 }
    func engine(_ u: UUID) -> Int32 { engineID[u] ?? -1 }

    private func sync(_ old: Project, _ new: Project) {
        if old.loopOn != new.loopOn || old.loopStart != new.loopStart || old.loopEnd != new.loopEnd { tp_set_loop(new.loopOn, new.loopStart, new.loopEnd) }
        guard old.strips != new.strips else { return }
        tp_begin(); let ids = Set(new.strips.map(\.id)); var clipsChanged = false, structure = false
        for (id, _) in synced where !ids.contains(id) { tp_strip_remove(engine(id)); engineID[id] = nil; synced[id] = nil; structure = true }
        for s in new.strips where engineID[s.id] == nil { engineID[s.id] = tp_strip_add(Int32(s.kind.rawValue), s.stereo); structure = true }
        for s in new.strips {
            let e = engine(s.id), o = synced[s.id]; if o == s && !structure { continue }; guard e >= 0 else { continue }
            if o?.stereo != s.stereo { tp_strip_set_stereo(e, s.stereo) }
            if o?.fader != s.fader { tp_strip_set_fader(e, s.fader) }
            if o?.trim != s.trim { tp_strip_set_trim(e, s.trim) }
            if o?.pan != s.pan { tp_strip_set_pan(e, s.pan) }
            if o?.mute != s.mute { tp_strip_set_mute(e, s.mute) }
            if o?.solo != s.solo { tp_strip_set_solo(e, s.solo) }
            if o?.arm != s.arm { tp_strip_set_arm(e, s.arm) }
            if o?.monitor != s.monitor { tp_strip_set_monitor(e, s.monitor) }
            if o?.phase != s.phase { tp_strip_set_phase(e, s.phase) }
            if o?.input != s.input { tp_strip_set_input(e, Int32(s.input[0]), Int32(s.input[1])) }
            if o?.playback != s.playback { tp_strip_set_playback_out(e, Int32(s.playback[0]), Int32(s.playback[1])) }
            if structure || o?.parent != s.parent { tp_strip_set_parent(e, eid(s.parent)) }
            if structure || o?.output != s.output { tp_strip_set_output(e, code(s.output)) }
            for k in s.sends.indices where structure || o?.sends[k] != s.sends[k] { let x = s.sends[k]; tp_send_set(e, Int32(k), eid(x?.dest), x?.level ?? 0, x?.pre ?? false, x?.on ?? true) }
            for k in s.inserts.indices where o?.inserts[k] != s.inserts[k] { push(s.inserts[k], o?.inserts[k], e, Int32(k)) }
            if o?.clips != s.clips || o?.stereo != s.stereo { pushClips(s, e); clipsChanged = true }
            synced[s.id] = s
        }
        // Keys last, once every plugin exists. The engine refuses any that would feed back.
        for s in new.strips { for k in s.inserts.indices { if let i = s.inserts[k], let key = i.key { tp_insert_sidechain(engine(s.id), Int32(k), eid(key)) } } }
        tp_commit(); if clipsChanged { tp_refresh() }
    }
    private func code(_ o: Output) -> Int32 { switch o { case .follow: return Int32(TP_OUT_FOLLOW); case .none: return Int32(TP_OUT_NONE); case .hardware(let n): return Int32(TP_OUT_HW) - Int32(n); case .strip(let u): let e = eid(u); return e < 0 ? Int32(TP_OUT_FOLLOW) : e } }
    private func push(_ n: Insert?, _ o: Insert?, _ e: Int32, _ k: Int32) {
        guard let n, let spec = PluginSpec.byID[n.uid] else { tp_insert_set(e, k, -1); return }
        let fresh = o?.uid != n.uid; if fresh { tp_insert_set(e, k, spec.index) }
        for (i, v) in n.params.enumerated() where i < spec.params.count && (fresh ? v != spec.params[i].def : (i >= o!.params.count || o!.params[i] != v)) { tp_param_set(e, k, Int32(i), v) }
        if fresh || o?.bypass != n.bypass { tp_insert_bypass(e, k, n.bypass) }
        if n.key == nil && (fresh || o?.key != nil) { tp_insert_sidechain(e, k, -1) }
        if let ir = n.impulse, fresh || o?.impulse != ir { let f = ir.map(open(file:)); if let a = f.first, a >= 0 { tp_insert_load_ir(e, k, a, f.count > 1 ? f[1] : -1) } }
    }
    func open(file: String) -> Int32 { guard let a = audioFolder else { return -1 }; return tp_file_open(a.appendingPathComponent(file).path) }
    private func pushClips(_ s: Strip, _ e: Int32) {
        guard s.kind == .track else { return }
        let c = s.clips.compactMap { c -> TPClip? in let f = c.files.map(open(file:)); guard let a = f.first, a >= 0 else { return nil }; return TPClip(file: (a, f.count > 1 ? f[1] : -1), start: c.start, offset: c.offset, length: c.length, fadeIn: c.fadeIn, fadeOut: c.fadeOut, gain: pow(10, c.gain / 20)) }
        c.withUnsafeBufferPointer { tp_track_set_clips(e, $0.baseAddress, Int32(c.count)) }
    }

    // MARK: Strips

    @discardableResult func addTracks(_ n: Int, stereo: Bool, names: [String] = []) -> [UUID] {
        var ids: [UUID] = []; let room = Int(TP_MAX_TRACKS) - project.trackCount
        edit(n == 1 ? "Add Track" : "Add Tracks") { p in
            var ch = (p.strips.filter { $0.kind == .track }.flatMap(\.input).max() ?? -1) + 1
            for i in 0..<min(n, room) { var s = Strip(kind: .track, name: i < names.count ? names[i] : (stereo ? "Ch \(ch + 1)-\(ch + 2)" : "Ch \(ch + 1)")); s.stereo = stereo; s.input = [ch, stereo ? ch + 1 : -1]; s.playback = s.input; ch += stereo ? 2 : 1; s.color = 0; ids.append(s.id); p.strips.insert(s, at: p.strips.firstIndex { $0.kind != .track && $0.parent == nil && !$0.kind.isFolder } ?? p.strips.count) }
            p.normaliseOrder()
        }
        if room < n { warn("Thruput has room for \(TP_MAX_TRACKS) tracks", "\(max(0, room)) of \(n) were added.") }; return ids
    }
    @discardableResult func add(_ k: Kind, around members: Set<UUID> = []) -> UUID {
        let n = project.strips.filter { $0.kind == k }.count; var s = Strip(kind: k, name: k == .master ? (n == 0 ? "Main LR" : "LR \(n + 1)") : "\(k.label) \(n + 1)"); s.stereo = true; s.color = [0, 1, 2, 4, 7][k.rawValue]
        if k == .master { s.output = .hardware(n * 2) }
        guard project.strips.count < Int(TP_MAX_STRIPS) else { warn("This session is full", "It has \(TP_MAX_STRIPS) faders, which is the limit."); return s.id }
        edit("Add \(k.label)") { p in
            let top = p.strips.filter { members.contains($0.id) && !($0.parent.map(members.contains) ?? false) && $0.kind != .master }
            if k.isFolder, let f = top.first, let at = p.index(f.id) { s.parent = f.parent; p.strips.insert(s, at: at); for t in top { p[t.id]?.parent = s.id } }
            else if k == .aux || k == .master { p.strips.append(s) } else { p.strips.insert(s, at: p.strips.firstIndex { $0.kind == .aux || $0.kind == .master } ?? p.strips.count) }
            p.normaliseOrder()
        }
        selectedStrips = [s.id]; return s.id
    }
    func remove(_ ids: Set<UUID>) {
        guard !recording else { return NSSound.beep() }; let v = ids.filter { id in !(project[id]?.kind == .master && project.masters.count == 1) }
        edit("Delete") { p in for id in v { let up = p[id]?.parent; for i in p.strips.indices { if p.strips[i].parent == id { p.strips[i].parent = up }; if p.strips[i].output == .strip(id) { p.strips[i].output = .follow }; for k in p.strips[i].sends.indices where p.strips[i].sends[k]?.dest == id { p.strips[i].sends[k] = nil }; for k in p.strips[i].inserts.indices where p.strips[i].inserts[k]?.key == id { p.strips[i].inserts[k]?.key = nil } }; p.strips.removeAll { $0.id == id } }; p.normaliseOrder() }
        selectedStrips = []
    }
    /// Move strips so they sit before `anchor` (nil = end) inside `parent`.
    func move(_ ids: Set<UUID>, before anchor: UUID?, parent: UUID?) {
        if let q = parent, ids.contains(q) || ids.contains(where: { project.descendants(of: $0).contains(q) }) { return }
        edit("Move") { p in let m = p.strips.filter { ids.contains($0.id) && !($0.parent.map(ids.contains) ?? false) }; p.strips.removeAll { s in m.contains { $0.id == s.id } }; let at = anchor.flatMap { p.index($0) } ?? p.strips.count; p.strips.insert(contentsOf: m.map { var s = $0; s.parent = s.kind == .master ? nil : parent; return s }, at: at); p.normaliseOrder() }
    }
    /// Which strips a click applies to: just this one, the selection it belongs to, or (Option) every strip of its kind.
    func scope(_ id: UUID, _ m: NSEvent.ModifierFlags) -> [UUID] { if m.contains(.option), let k = project[id]?.kind { return project.strips.filter { $0.kind == k }.map(\.id) }; return selectedStrips.contains(id) && selectedStrips.count > 1 ? Array(selectedStrips) : [id] }
    func toggle(_ k: WritableKeyPath<Strip, Bool>, _ id: UUID, _ m: NSEvent.ModifierFlags, _ name: String) { guard let v = project[id]?[keyPath: k] else { return }; edit(name) { p in for i in self.scope(id, m) { p[i]?[keyPath: k] = !v } } }
    /// Can `src` feed `dst` without feedback?
    func canRoute(_ src: UUID, _ dst: UUID) -> Bool { !tp_would_cycle(engine(src), engine(dst)) }

    // MARK: Clips

    /// Clips recorded together share a start; with Link on they are edited together.
    func linked(_ c: Clip) -> Set<UUID> { Prefs.linkClips ? Set(project.strips.flatMap(\.clips).filter { $0.start == c.start && $0.length == c.length }.map(\.id)) : [c.id] }
    func editClips(_ name: String, _ f: @escaping (inout Clip) -> Void) { let ids = selectedClips; edit(name) { p in for i in p.strips.indices { for k in p.strips[i].clips.indices where ids.contains(p.strips[i].clips[k].id) { f(&p.strips[i].clips[k]) } } } }
    func deleteClips() { let ids = selectedClips; edit("Delete Clips") { p in for i in p.strips.indices { p.strips[i].clips.removeAll { ids.contains($0.id) } } }; selectedClips = [] }
    func split() {
        let at = position, ids = selectedClips; var right: Set<UUID> = []
        edit("Split") { p in for i in p.strips.indices { var out: [Clip] = []; for c in p.strips[i].clips { if at > c.start, at < c.end, ids.isEmpty || ids.contains(c.id) { var a = c, b = c; a.length = at - c.start; a.fadeOut = 0; a.fadeIn = min(a.fadeIn, a.length); b.id = UUID(); b.start = at; b.offset += a.length; b.length -= a.length; b.fadeIn = 0; b.fadeOut = min(b.fadeOut, b.length); out += [a, b]; right.insert(b.id) } else { out.append(c) } }; p.strips[i].clips = out } }
        if right.isEmpty { NSSound.beep() } else { selectedClips = right }
    }
    func duplicateClips() { let ids = selectedClips; let all = project.strips.flatMap(\.clips).filter { ids.contains($0.id) }; guard let a = all.map(\.start).min(), let b = all.map(\.end).max() else { return NSSound.beep() }; var new: Set<UUID> = []; edit("Duplicate") { p in for i in p.strips.indices { for var c in p.strips[i].clips where ids.contains(c.id) { c.id = UUID(); c.start += b - a; new.insert(c.id); p.strips[i].clips.append(c) } } }; selectedClips = new }

    // MARK: Transport

    func setVirtual(_ v: Bool) { guard v != virtualMode, !recording else { return }; if playing { tp_stop() }; virtualMode = v; tp_set_mode(Int32(v ? TP_MODE_VIRTUAL : TP_MODE_RECORD)); tp_set_virtual_options(Prefs.vpProcessed, Prefs.vpMaster); note() }
    func applyVirtualOptions() { tp_set_virtual_options(Prefs.vpProcessed, Prefs.vpMaster) }
    func playStop() { if busy { return }; if playing { stop() } else { guard audioReady() else { return }; tp_play(); note() } }
    func stop() { if recording { finishTake() }; tp_stop(); note() }
    func locate(_ f: Int64) { guard !recording else { return }; tp_locate(max(0, f)); note() }
    private func note() {
        let run = playing || recording
        if run, activity == nil { activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled, .latencyCritical], reason: "Audio is running") } else if !run, let a = activity { ProcessInfo.processInfo.endActivity(a); activity = nil }
        NotificationCenter.default.post(name: .transport, object: nil)
    }
    private func audioReady() -> Bool { var s = TPStatus(); tp_status(&s); if s.running { return true }; startAudio(); if audioError == nil { return true }; warn("Audio isn't running", audioError!); return false }

    func toggleRecord() {
        if busy { return }; if recording { finishTake(); note(); return }
        guard !virtualMode else { return warn("Recording is off in Virtual Playback", "Switch to Recording mode to capture a new take.") }
        guard let dir = audioFolder else { return }; let armed = project.strips.filter { $0.kind == .track && $0.arm }
        guard !armed.isEmpty else { return warn("No tracks are armed", "Click R on each track you want to record. Option-click arms them all.") }
        guard audioReady() else { return }
        let ch = armed.reduce(0) { $0 + ($1.stereo ? 2 : 1) }; if let left = minutesLeft(channels: ch), left < 2 { return warn("The disk is almost full", "There is room for less than two minutes of \(ch) channels.") }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true); let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH-mm-ss"
        guard tp_record_start(dir.path, f.string(from: Date()), Int32(project.bits)) else { return warn("Recording didn't start", "Thruput couldn't create files in \(dir.path). Check that the disk is writable.") }
        writeRecovery(); takeActive = true; note()
    }
    private func takes() -> [(UUID, Clip)] {
        let back = Dictionary(uniqueKeysWithValues: engineID.map { ($1, $0) }); var st = TPStatus(); tp_status(&st); let lat = Int64(st.inLatency + st.outLatency + st.mixLatency)
        return (0..<tp_record_count()).compactMap { i in var t = TPTake(); tp_record_take(i, &t); guard let u = back[t.strip], let s = project[u] else { return nil }
            let names = [t.file.0, t.file.1].filter { $0 >= 0 }.compactMap { f in tpPaths[f] ?? pathOf(f) }
            // Shift earlier by the round trip so overdubs line up with what the player heard
            let start = max(0, t.start - lat), cut = max(0, lat - t.start); return (u, Clip(name: s.name, files: names, start: start, offset: cut, length: max(0, t.length - cut))) }
    }
    private var tpPaths: [Int32: String] = [:]
    private func pathOf(_ f: Int32) -> String? { guard let dir = audioFolder, let all = try? FileManager.default.contentsOfDirectory(atPath: dir.path) else { return nil }; for n in all where n.hasSuffix(".wav") && tp_file_lookup(dir.appendingPathComponent(n).path) >= 0 { tpPaths[tp_file_lookup(dir.appendingPathComponent(n).path)] = n }; return tpPaths[f] }
    private var recoveryURL: URL? { folder?.appendingPathComponent("recording.json") }
    private struct Recovery: Codable { var strip: UUID; var clip: Clip }
    private func writeRecovery() { if let u = recoveryURL { save(); try? JSONEncoder().encode(takes().map { Recovery(strip: $0.0, clip: $0.1) }).write(to: u, options: .atomic) } }
    private var takeActive = false
    /// Called a few times a second. If the device vanished the engine has already stopped; keep the take and say so.
    func checkHealth() { if takeActive, !recording { finishTake(); note(); warn("Recording stopped", "The audio device disconnected or changed its sample rate. Everything up to that point is saved.") } }
    private func finishTake() {
        takeActive = false; tp_record_stop(); let t = takes().filter { $0.1.length > 0 }; edit("Record") { p in for (u, c) in t { p[u]?.clips.append(c) } }; save(); if let u = recoveryURL { try? FileManager.default.removeItem(at: u) }
        var s = TPStatus(); tp_status(&s); if s.writeErrors > 0 || s.recordOverflows > 0 { warn("This take may have gaps", s.writeErrors > 0 ? "The disk reported \(s.writeErrors) write errors. Check free space and the drive's connection." : "The disk couldn't keep up. Record to a faster drive."); tp_clear_errors() }
    }
    /// Live view of takes being recorded, for the Edit page.
    func liveTakes() -> [UUID: TPTake] { guard recording else { return [:] }; let back = Dictionary(uniqueKeysWithValues: engineID.map { ($1, $0) }); var o: [UUID: TPTake] = [:]; for i in 0..<tp_record_count() { var t = TPTake(); tp_record_take(i, &t); if let u = back[t.strip] { o[u] = t } }; return o }
    func minutesLeft(channels: Int) -> Double? { guard let f = folder, let v = try? f.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]), let b = v.volumeAvailableCapacityForImportantUsage, channels > 0 else { return nil }; return Double(b) / (project.rate * Double(project.bits / 8) * Double(channels)) / 60 }

    // MARK: Audio device

    func startAudio() {
        if !Prefs.inputUID.isEmpty, AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined { AVCaptureDevice.requestAccess(for: .audio) { _ in DispatchQueue.main.async { self.startAudio() } }; audioError = "Waiting for permission to use audio inputs."; return }
        let denied = !Prefs.inputUID.isEmpty && AVCaptureDevice.authorizationStatus(for: .audio) == .denied
        audioError = tp_audio_start(denied ? "" : Prefs.inputUID, Prefs.outputUID, project.rate, Int32(Prefs.buffer)).map { String(cString: $0) }
        if denied, audioError == nil { audioError = "macOS is blocking audio inputs. Allow Thruput in System Settings > Privacy & Security > Microphone." }; note()
    }

    // MARK: Files

    static func devices() -> [TPDevice] { var d = [TPDevice](repeating: TPDevice(), count: 64); let n = tp_devices(&d, 64); return Array(d.prefix(Int(n))) }
    func create(at url: URL, name: String, rate: Double, bits: Int, tracks: Int, stereo: Bool = false) throws {
        close(); try FileManager.default.createDirectory(at: url.appendingPathComponent("Audio"), withIntermediateDirectories: true); folder = url
        var p = Project(); p.name = name; p.rate = rate; p.bits = bits; tp_audio_stop(); tp_offline_rate(rate); var m = Strip(kind: .master, name: "Main LR"); m.stereo = true; m.output = .hardware(0); m.color = 7
        p.strips = (0..<tracks).map { i in var s = Strip(kind: .track, name: "Ch \(i + 1)"); s.input = [i, -1]; s.playback = [i, -1]; return s } + [m]; apply(p); opened()
    }
    func open(_ file: URL) throws {
        let p = try JSONDecoder().decode(Project.self, from: Data(contentsOf: file)); close(); folder = file.deletingLastPathComponent(); tp_audio_stop(); tp_offline_rate(p.rate); apply(p)
        let missing = Set(p.strips.flatMap(\.clips).flatMap(\.files)).filter { open(file: $0) < 0 }
        if let u = recoveryURL, let d = try? Data(contentsOf: u), let r = try? JSONDecoder().decode([Recovery].self, from: d) {   // the app went down mid-take: put the audio back
            let n = r.filter { x in x.clip.files.allSatisfy { open(file: $0) >= 0 } }; edit("Recover Recording") { p in for var x in n { x.clip.length = tp_file_frames(open(file: x.clip.files[0])) - x.clip.offset; if x.clip.length > 0 { p[x.strip]?.clips.append(x.clip) } } }; save(); try? FileManager.default.removeItem(at: u); warn("Recovered a recording", "Thruput closed during a take. The audio was saved up to that point and is back on its tracks.")
        }
        opened(); if !missing.isEmpty { warn("\(missing.count) audio files are missing", "Their clips will be silent. The session expects them in \(audioFolder?.path ?? "its Audio folder").") }
    }
    private func opened() { undoStack = []; redoStack = []; selectedClips = []; selectedStrips = []; let f = projectFile!.path; Prefs.last = f; Prefs.recents = [f] + Prefs.recents.filter { $0 != f }; save(); startAudio(); NotificationCenter.default.post(name: .session, object: nil); note() }
    private func close() { if recording { finishTake() }; if folder != nil { save() }; tp_reset(); engineID = [:]; synced = [:]; tpPaths = [:]; project = Project(); pending = nil }
    var projectFile: URL? { folder?.appendingPathComponent(project.name + ".thruput") }
    private func scheduleSave() { saveTimer?.invalidate(); saveTimer = .scheduledTimer(withTimeInterval: 2, repeats: false) { [weak self] _ in self?.save() } }
    func save() {
        saveTimer?.invalidate(); guard let u = projectFile else { return }; let e = JSONEncoder(); e.outputFormatting = [.sortedKeys]
        do { try e.encode(project).write(to: u, options: .atomic) } catch { warn("The session wasn't saved", error.localizedDescription) }
    }
    func setRate(_ r: Double) { guard r != project.rate else { return }; tp_audio_stop(); update { $0.rate = r }; tp_offline_rate(r); scheduleSave(); startAudio() }

    /// Bring in audio files as new tracks, converting to the session rate. Multichannel files split into one track per channel.
    func importAudio(_ urls: [URL]) {
        guard let dir = audioFolder, !urls.isEmpty, !recording else { return }; let rate = project.rate, bits = project.bits, at: Int64 = 0; busy = true; let sheet = ProgressSheet("Importing audio…")
        DispatchQueue.global(qos: .userInitiated).async {
            var made: [(String, [String], Int64)] = [], failed: [String] = []
            for (n, u) in urls.enumerated() {
                do {
                    let (files, total) = try AudioImport.convert(u, into: dir, rate: rate, bits: bits) { f in let v = (Float(n) + f) / Float(urls.count); DispatchQueue.main.async { sheet.value = v } }, base = u.deletingPathExtension().lastPathComponent
                    if files.count == 2 { made.append((base, files, total)) } else { for (i, f) in files.enumerated() { made.append((files.count > 1 ? "\(base) \(i + 1)" : base, [f], total)) } }
                } catch { failed.append("\(u.lastPathComponent): \(error.localizedDescription)") }
            }
            DispatchQueue.main.async { [self] in
                sheet.close(); busy = false; let room = Int(TP_MAX_TRACKS) - project.trackCount
                edit("Import Audio") { p in var ch = (p.strips.filter { $0.kind == .track }.flatMap(\.playback).max() ?? -1) + 1; for m in made.prefix(room) { var s = Strip(kind: .track, name: m.0); s.stereo = m.1.count == 2; s.playback = [ch, s.stereo ? ch + 1 : -1]; s.input = s.playback; ch += m.1.count; s.clips = [Clip(name: m.0, files: m.1, start: at, length: m.2)]; p.strips.insert(s, at: p.strips.firstIndex { $0.kind != .track && $0.parent == nil && !$0.kind.isFolder } ?? p.strips.count) }; p.normaliseOrder() }
                if made.count > room { failed.append("Only \(room) more tracks fit in this session.") }; if !failed.isEmpty { warn("Some audio wasn't imported", failed.joined(separator: "\n")) }
            }
        }
    }
    func bounce(_ strip: Strip, to url: URL, bits: Int) {
        let r = project.loopOn && project.loopEnd > project.loopStart ? (project.loopStart, project.loopEnd) : (0, project.end); guard r.1 > r.0 else { return warn("There is nothing to export", "Record or import some audio first.") }
        stop(); tp_audio_stop(); busy = true; let e = engine(strip.id), prog = UnsafeMutablePointer<Float>.allocate(capacity: 1), cancel = UnsafeMutablePointer<Bool>.allocate(capacity: 1); prog.pointee = 0; cancel.pointee = false
        let sheet = ProgressSheet("Exporting \(strip.name)…") { cancel.pointee = true }; let t = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { _ in sheet.value = prog.pointee }
        DispatchQueue.global(qos: .userInitiated).async { let ok = tp_bounce(e, url.path, r.0, r.1, Int32(bits), prog, cancel); DispatchQueue.main.async { [self] in t.invalidate(); sheet.close(); busy = false; let c = cancel.pointee; prog.deallocate(); cancel.deallocate(); startAudio(); if SelfCheck.active { return }; if ok { NSWorkspace.shared.activateFileViewerSelecting([url]) } else if !c { warn("The export failed", "Check that there is free space at the destination.") } } }
    }
}

func warn(_ title: String, _ body: String) { if SelfCheck.active { print("  WARNING \(title): \(body)"); return }; DispatchQueue.main.async { let a = NSAlert(); a.messageText = title; a.informativeText = body; if let w = NSApp.mainWindow, w.attachedSheet == nil { a.beginSheetModal(for: w) } else { a.runModal() } } }

/// Modal progress; blocks edits while the engine or files are in use on another thread.
final class ProgressSheet {
    private let w = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 360, height: 100), styleMask: .titled, backing: .buffered, defer: false), bar = NSProgressIndicator(), cancel: (() -> Void)?
    var value: Float = 0 { didSet { bar.doubleValue = Double(value) } }
    init(_ t: String, cancel: (() -> Void)? = nil) {
        self.cancel = cancel; let l = NSTextField(labelWithString: t); l.frame = CGRect(x: 20, y: 64, width: 320, height: 18); bar.frame = CGRect(x: 20, y: 40, width: 320, height: 16); bar.isIndeterminate = false; bar.maxValue = 1; w.contentView!.addSubview(l); w.contentView!.addSubview(bar)
        if cancel != nil { let b = NSButton(title: "Cancel", target: self, action: #selector(stop)); b.frame = CGRect(x: 262, y: 6, width: 82, height: 28); w.contentView!.addSubview(b) }; (NSApp.mainWindow ?? NSApp.windows.first)?.beginSheet(w)
    }
    @objc private func stop() { cancel?() }
    func close() { w.sheetParent?.endSheet(w); w.orderOut(nil) }
}
