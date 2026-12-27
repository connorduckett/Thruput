import SwiftUI
import Combine
import TPEngine

struct SettingsPage: View {
    @ObservedObject private var up = Updater.shared
    @Local private var devices = Session.devices()
    @Local private var input = Prefs.inputUID
    @Local private var output = Prefs.outputUID
    @Local private var buffer = Prefs.buffer
    @Local private var rate = Session.shared.project.rate
    @Local private var bits = Session.shared.project.bits
    @Local private var st = TPStatus()
    @Local private var processed = Prefs.vpProcessed
    @Local private var keep = Prefs.vpMaster
    @Local private var allBanks = Prefs.allBanks
    @Local private var sendRows = Prefs.sendRows
    @Local private var follow = Prefs.follow
    @Local private var auto = Prefs.autoUpdate
    @Local private var folder = Prefs.folder
    @Local private var control = Prefs.control
    @Local private var error = Session.shared.audioError
    private let clock = Timer.publish(every: 0.5, on: .main, in: .common).autoconnect(); private var s: Session { .shared }
    private func name(_ d: TPDevice) -> String { withUnsafeBytes(of: d.name) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) } }; private func uid(_ d: TPDevice) -> String { withUnsafeBytes(of: d.uid) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) } }
    private var rates: [Double] { let ids = [input, output].filter { !$0.isEmpty }; let sets = ids.map { u -> Set<Double> in var r = [Double](repeating: 0, count: 8); let n = tp_device_rates(u, &r, 8); return Set(r.prefix(Int(n))) }; let c = sets.dropFirst().reduce(sets.first ?? [44100, 48000, 96000]) { $0.intersection($1) }; return Array(c.union([rate])).sorted() }
    private var hasAudio: Bool { s.project.end > 0 }

    var body: some View {
        Form {
            Section("Updates") {
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Thruput \(Updater.version)")
                        switch up.state {
                        case .idle: Text(up.lastCheck == nil ? "Not checked yet" : "Up to date").foregroundStyle(.secondary); case .checking: Text("Checking…").foregroundStyle(.secondary); case .current: Text("This is the latest version.").foregroundStyle(.secondary)
                        case .available(let r): Text("Version \(r.version) is available.").foregroundStyle(Color(Theme.green)); if !r.notes.isEmpty { Text(r.notes).font(.callout).foregroundStyle(.secondary).lineLimit(8).textSelection(.enabled) }
                        case .installing(_, let m): HStack { ProgressView().controlSize(.small); Text(m).foregroundStyle(.secondary) }; case .failed(let m): Text(m).foregroundStyle(Color(Theme.mute)) }
                    }
                    Spacer()
                    if case .available(let r) = up.state { Button("Update") { Task { await up.install(r) } }.buttonStyle(.borderedProminent) } else { Button("Check for Updates") { Task { await up.check() } }.disabled(busy) }
                }
                Toggle("Check automatically when Thruput opens", isOn: $auto).onChange(of: auto) { Prefs.autoUpdate = auto }
            }
            Section("Claude") {
                Toggle("Let Claude work in Thruput", isOn: $control).onChange(of: control) { Prefs.control = control; Control.shared.update() }
                Text("Claude Code on this Mac can then build sessions, import audio, mix, fix drum timing and export. Edits to a session can be undone. It can't start a recording. Other programs you run on this Mac could use it too, so turn it off if you don't need it.").font(.callout).foregroundStyle(.secondary)
            }
            Section("Audio device") {
                Picker("Input", selection: $input) { Text("None").tag(""); ForEach(devices.indices, id: \.self) { i in if devices[i].inputs > 0 { Text("\(name(devices[i])) (\(devices[i].inputs) in)").tag(uid(devices[i])) } } }.onChange(of: input) { Prefs.inputUID = input; restart() }
                Picker("Output", selection: $output) { Text("None").tag(""); ForEach(devices.indices, id: \.self) { i in if devices[i].outputs > 0 { Text("\(name(devices[i])) (\(devices[i].outputs) out)").tag(uid(devices[i])) } } }.onChange(of: output) { Prefs.outputUID = output; restart() }
                Picker("Sample rate", selection: $rate) { ForEach(rates, id: \.self) { Text("\($0 / 1000, specifier: "%g") kHz").tag($0) } }.disabled(hasAudio).onChange(of: rate) { s.setRate(rate); error = s.audioError }
                if hasAudio { Text("The sample rate is fixed once a session has audio.").font(.callout).foregroundStyle(.secondary) }
                Picker("Buffer", selection: $buffer) { ForEach([32, 64, 128, 256, 512, 1024, 2048], id: \.self) { Text("\($0) samples (\(Double($0) / rate * 1000, specifier: "%.1f") ms)").tag($0) } }.onChange(of: buffer) { Prefs.buffer = buffer; restart() }
                HStack { if let error { Text(error).foregroundStyle(Color(Theme.mute)) } else if st.running { Text("Running: \(st.inputs) in, \(st.outputs) out. Round trip \(Double(st.inLatency + st.outLatency) / st.rate * 1000, specifier: "%.1f") ms.").foregroundStyle(.secondary) } else { Text("Audio is stopped.").foregroundStyle(.secondary) }; Spacer(); Button("Rescan and Restart") { devices = Session.devices(); restart() } }
            }
            Section("Recording") {
                Picker("File format", selection: $bits) { Text("24-bit WAV").tag(24); Text("32-bit float WAV").tag(32); Text("16-bit WAV").tag(16) }.onChange(of: bits) { s.edit("Bit Depth") { $0.bits = bits } }
                LabeledContent("New sessions go in") { HStack { Text(folder.path).lineLimit(1).truncationMode(.head); Button("Choose…") { let o = NSOpenPanel(); o.canChooseDirectories = true; o.canChooseFiles = false; o.canCreateDirectories = true; if o.runModal() == .OK, let u = o.url { folder = u; Prefs.folder = u } } } }
                if let m = s.minutesLeft(channels: max(1, s.project.trackCount)) { LabeledContent("Room for", value: "\(Int(m) / 60) h \(Int(m) % 60) min on \(max(1, s.project.trackCount)) channels") }
            }
            Section("Virtual Playback") {
                Picker("Send to the console", selection: $processed) { Text("Recorded signal, untouched").tag(false); Text("After trim and plugins").tag(true) }.onChange(of: processed) { Prefs.vpProcessed = processed; s.applyVirtualOptions() }
                Toggle("Keep the LR, aux and group outputs running", isOn: $keep).onChange(of: keep) { Prefs.vpMaster = keep; s.applyVirtualOptions() }
                Text("Leave this off if the mix shares outputs with channels going to the console.").font(.callout).foregroundStyle(.secondary)
            }
            Section("Display") {
                Picker("Plugin banks", selection: $allBanks) { Text("One at a time, A or B").tag(false); Text("A and B together").tag(true) }.onChange(of: allBanks) { Prefs.allBanks = allBanks }
                Stepper("Send slots shown: \(sendRows)", value: $sendRows, in: 1...10).onChange(of: sendRows) { Prefs.sendRows = sendRows }
                Toggle("Scroll the Edit page with the playhead", isOn: $follow).onChange(of: follow) { Prefs.follow = follow }
            }
        }.formStyle(.grouped).frame(maxWidth: 760).frame(maxWidth: .infinity).scrollContentBackground(.hidden).background(Color(Theme.back)).disabled(s.recording)
            .onReceive(NotificationCenter.default.publisher(for: .settingsShown)) { _ in devices = Session.devices(); input = Prefs.inputUID; output = Prefs.outputUID; follow = Prefs.follow }.onReceive(clock) { _ in tp_status(&st); error = s.audioError }.onReceive(NotificationCenter.default.publisher(for: .session)) { _ in rate = s.project.rate; bits = s.project.bits }
    }
    private var busy: Bool { switch up.state { case .checking, .installing: return true; default: return false } }
    private func restart() { s.startAudio(); error = s.audioError }
}

struct NewSession: View {
    let done: (Bool) -> Void
    @Local private var name = { let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; return "Session " + f.string(from: Date()) }()
    @Local private var rate = 48000.0
    @Local private var bits = 24
    @Local private var folder = Prefs.folder
    @Local private var problem: String? = nil
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("New session").font(.title2.bold())
            Form { TextField("Name", text: $name); Picker("Sample rate", selection: $rate) { Text("44.1 kHz").tag(44100.0); Text("48 kHz").tag(48000.0); Text("96 kHz").tag(96000.0) }; Picker("Format", selection: $bits) { Text("24-bit").tag(24); Text("32-bit float").tag(32) }; LabeledContent("Location") { Button(folder.lastPathComponent) { let o = NSOpenPanel(); o.canChooseDirectories = true; o.canChooseFiles = false; o.canCreateDirectories = true; if o.runModal() == .OK, let u = o.url { folder = u } } } }
            if let problem { Text(problem).foregroundStyle(Color(Theme.mute)).font(.callout) }
            HStack { Button("Open Existing…") { if AppDelegate.shared.openPanel() { done(true) } }; Spacer(); if Session.shared.folder != nil { Button("Cancel") { done(false) }.keyboardShortcut(.cancelAction) }; Button("Create") { create() }.keyboardShortcut(.defaultAction).disabled(name.trimmingCharacters(in: .whitespaces).isEmpty) }
        }.padding(22).frame(width: 440)
    }
    private func create() {
        let n = name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-").trimmingCharacters(in: .whitespaces), u = folder.appendingPathComponent(n); if FileManager.default.fileExists(atPath: u.path) { problem = "There is already a folder called “\(n)” there."; return }
        do { try Session.shared.create(at: u, name: n, rate: rate, bits: bits); done(true) } catch { problem = error.localizedDescription }
    }
}

/// How many of each kind of strip to add.
struct AddChannels: View {
    let done: () -> Void
    @Local private var n = [0, 0, 0, 0, 0, 0]
    @FocusState private var focus: Int?
    static let kinds: [(String, String)] = [("Mono tracks", "waveform"), ("Stereo tracks", "waveform.path"), ("Auxes", "arrow.turn.down.right"), ("Group folders", "folder.fill"), ("DCA folders", "slider.vertical.3"), ("LR faders", "speaker.wave.2.fill")]
    private var s: Session { .shared }; private var tracks: Int { n[0] + n[1] }; private var room: Int { Int(TP_MAX_TRACKS) - s.project.trackCount }; private var total: Int { n.reduce(0, +) }; private var fits: Bool { tracks <= room && s.project.strips.count + total <= Int(TP_MAX_STRIPS) }
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Add channels").font(.title2.bold())
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 8) { ForEach(Self.kinds.indices, id: \.self) { i in GridRow {
                Label(Self.kinds[i].0, systemImage: Self.kinds[i].1).frame(width: 200, alignment: .leading); TextField("", value: Binding(get: { n[i] }, set: { n[i] = max(0, min(256, $0)) }), format: .number).multilineTextAlignment(.trailing).frame(width: 56).focused($focus, equals: i); Stepper("", value: Binding(get: { n[i] }, set: { n[i] = $0 }), in: 0...256).labelsHidden() } } }
            Text(fits ? "This session has \(s.project.trackCount) of \(TP_MAX_TRACKS) tracks." : tracks > room ? "There is room for \(max(0, room)) more tracks." : "A session holds \(TP_MAX_STRIPS) strips in all.").font(.callout).foregroundStyle(fits ? .secondary : Color(Theme.mute))
            HStack { Button("Import Audio Files…") { done(); DispatchQueue.main.async { AppDelegate.shared.importAudio() } }; Spacer(); Button("Cancel") { done() }.keyboardShortcut(.cancelAction); Button("Add") { focus = nil; s.addMany(mono: n[0], stereo: n[1], auxes: n[2], groups: n[3], dcas: n[4], masters: n[5]); done() }.keyboardShortcut(.defaultAction).disabled(total == 0 || !fits) }
        }.padding(22).frame(width: 400).onAppear { focus = 0 }
    }
}

extension Notification.Name { static let settingsShown = Notification.Name("settingsShown") }
