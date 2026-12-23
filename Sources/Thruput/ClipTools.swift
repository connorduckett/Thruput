import AppKit
import SwiftUI
import TPEngine

/// The beginning or the end of a clip, highlighted on the Edit page.
struct ClipEdge: Hashable { let clip: UUID, out: Bool }

/// Two clips on one track that meet or overlap. `before` and `after` are how far their crossfade reaches each side of the cut.
struct ClipJoin { let left: Clip, right: Clip, before: Int64, after: Int64; var cut: Int64 { right.start + before } }

enum ClipTime {
    static func text(_ frames: Int64, _ rate: Double) -> String { let s = Double(frames) / rate; return s < 1 && frames > 0 ? String(format: "%.0f ms", s * 1000) : String(format: "%.2f s", s) }
    /// "250 ms", "1.5 s" or a plain number of seconds.
    static func parse(_ t: String, _ rate: Double) -> Int64? {
        let x = t.lowercased().replacingOccurrences(of: ",", with: ".").trimmingCharacters(in: .whitespaces); guard let n = Double(x.prefix { "0123456789.".contains($0) }), n.isFinite, n < 86400_000 else { return nil }
        let unit = x.drop { "0123456789.".contains($0) }.trimmingCharacters(in: .whitespaces); guard ["", "s", "sec", "seconds", "ms"].contains(unit) else { return nil }; return Int64((unit == "ms" ? n / 1000 : n) * rate)
    }
}
enum ClipGain {
    static let range: ClosedRange<Float> = -60...36
    static func clean(_ v: Float) -> Float { let r = (max(range.lowerBound, min(range.upperBound, v)) * 10).rounded() / 10; return r == 0 ? 0 : r }
    static func text(_ v: Float) -> String { v == 0 ? "0.0" : String(format: "%+.1f", v) }
    /// Where a gain sits on the clip fader, 0 at the bottom. 0 dB is at 60%.
    static func position(_ v: Float) -> CGFloat { CGFloat(v >= 0 ? 0.6 + 0.4 * min(1, v / range.upperBound) : 0.6 * (1 - min(1, v / range.lowerBound))) }
}

extension Session {
    func clip(_ id: UUID) -> Clip? { for t in project.strips { if let c = t.clips.first(where: { $0.id == id }) { return c } }; return nil }
    /// F: a one-second fade on each highlighted end, or on both ends of the selected clips.
    func addFades(_ seconds: Double = 1) {
        let e = selectedEdges, ids = selectedClips, n = Int64(project.rate * seconds); guard !recording, !ids.isEmpty || !e.isEmpty else { return NSSound.beep() }
        edit("Fade") { p in for i in p.strips.indices { for k in p.strips[i].clips.indices { var c = p.strips[i].clips[k]; let a = e.isEmpty ? ids.contains(c.id) : e.contains(ClipEdge(clip: c.id, out: false)), b = e.isEmpty ? a : e.contains(ClipEdge(clip: c.id, out: true)); guard a || b else { continue }
            if a && b { c.fadeIn = min(n, c.length / 2); c.fadeOut = c.fadeIn } else if a { c.fadeIn = min(n, c.length - c.fadeOut) } else { c.fadeOut = min(n, c.length - c.fadeIn) }; p.strips[i].clips[k] = c } } }
    }
    /// Delete, while an end is highlighted: takes off its fade and never the clip.
    func removeFades() {
        let e = selectedEdges, was = project; edit("Remove Fade") { p in for i in p.strips.indices { for k in p.strips[i].clips.indices { let id = p.strips[i].clips[k].id; if e.contains(ClipEdge(clip: id, out: false)) { p.strips[i].clips[k].fadeIn = 0 }; if e.contains(ClipEdge(clip: id, out: true)) { p.strips[i].clips[k].fadeOut = 0 } } } }
        if project == was { NSSound.beep() }
    }
    /// The join at one end of a clip, if another clip meets it there.
    func join(_ id: UUID, atEnd: Bool) -> ClipJoin? {
        guard let t = project.strips.first(where: { $0.clips.contains { $0.id == id } }), let c = t.clips.first(where: { $0.id == id }) else { return nil }
        let meets = { (l: Clip, r: Clip) in l.start < r.start && l.end < r.end && l.end >= r.start }
        guard let o = atEnd ? t.clips.filter({ meets(c, $0) }).min(by: { $0.start < $1.start }) : t.clips.filter({ meets($0, c) }).max(by: { $0.end < $1.end }) else { return nil }
        let l = atEnd ? c : o, r = atEnd ? o : c, lap = l.end - r.start, b = min(lap, max(0, r.lead ?? lap / 2)); return ClipJoin(left: l, right: r, before: b, after: lap - b)
    }
    /// Crossfades a join, reaching `before` and `after` its cut as far as the recordings go. With Link clips on, every track cut at the same places follows.
    func setJoin(_ j: ClipJoin, before: Int64, after: Int64) {
        let ls = linked(j.left), rs = linked(j.right), cut = j.cut
        update { p in for i in p.strips.indices {
            guard let a = p.strips[i].clips.firstIndex(where: { ls.contains($0.id) }), let b = p.strips[i].clips.firstIndex(where: { rs.contains($0.id) }) else { continue }; var l = p.strips[i].clips[a], r = p.strips[i].clips[b]
            let total = tp_file_frames(self.open(file: l.files[0])), x = max(0, min(before, r.offset + cut - r.start, cut - l.start - l.fadeIn - 256)), y = max(0, min(after, total - l.offset - (cut - l.start), r.end - cut - r.fadeOut - 256)), end = r.end
            r.offset += cut - x - r.start; r.start = cut - x; r.length = end - r.start; r.fadeIn = x + y; r.lead = x; l.length = cut + y - l.start; l.fadeOut = 0; p.strips[i].clips[a] = l; p.strips[i].clips[b] = r
            if b < a { p.strips[i].clips.remove(at: b); p.strips[i].clips.insert(r, at: a) }   // the engine lays later clips over earlier ones
        } }
    }
}

/// Fade lengths, crossfades and gain for a clip, opened by double-clicking it.
struct ClipPanel: View {
    final class Watch: ObservableObject { @Published var n = 0; private var o: Any?; init() { o = NotificationCenter.default.addObserver(forName: .session, object: nil, queue: nil) { [weak self] _ in self?.n += 1 } }; deinit { if let o { NotificationCenter.default.removeObserver(o) } } }
    let id: UUID; @ObservedObject var watch: Watch; @Local private var every = false
    private var s: Session { .shared }; private var rate: Double { s.project.rate }
    var body: some View {
        if let c = s.clip(id) {
            let n = s.selectedClips.contains(id) ? s.selectedClips.count : 1
            VStack(alignment: .leading, spacing: 10) {
                Text(c.name + (n > 1 ? " and \(n - 1) more" : "")).font(.headline).lineLimit(1).frame(maxWidth: 360, alignment: .leading)
                Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 8) {
                    time("Fade in", c.fadeIn, c.length - c.fadeOut) { v in fades { $0.fadeIn = max(0, min(v, $0.length - $0.fadeOut)) } }
                    time("Fade out", c.fadeOut, c.length - c.fadeIn) { v in fades { $0.fadeOut = max(0, min(v, $0.length - $0.fadeIn)) } }
                    if let j = s.join(id, atEnd: false) { cross("Crossfade with the clip before", j) }
                    if let j = s.join(id, atEnd: true) { cross("Crossfade with the clip after", j) }
                    Divider()
                    GridRow { Text("Clip gain").fixedSize(); Slider(value: Binding(get: { Double(c.gain) }, set: { setGain(Float($0)) }), in: -24...24) { hold($0, "Clip Gain") }.frame(width: 170); Entry(text: ClipGain.text(c.gain) + " dB") { t in if let v = Float(t.lowercased().replacingOccurrences(of: "db", with: "").trimmingCharacters(in: .whitespaces)), v.isFinite { once("Clip Gain") { setGain(v) } } } }
                    GridRow { Color.clear.frame(width: 1, height: 1); HStack(spacing: 4) { ForEach([-1, -0.5, -0.1, 0.1, 0.5, 1] as [Float], id: \.self) { d in Button(String(format: abs(d) == 1 ? "%+.0f" : "%+.1f", d)) { once("Clip Gain") { setGain(c.gain + d) } } } }.controlSize(.small).fixedSize(); Button("Reset") { once("Clip Gain") { setGain(0) } }.controlSize(.small) }
                }
                if n > 1 { Toggle("Change the gain of all \(n) selected clips", isOn: $every).help("Each clip goes up or down by the same amount. Fades always change on every selected clip.") }
            }.padding(16).fixedSize()
        } else { Text("That clip is gone.").foregroundStyle(.secondary).padding(16) }
    }
    private func time(_ t: String, _ v: Int64, _ most: Int64, _ set: @escaping (Int64) -> Void) -> some View {
        let top = max(Double(v) / rate, min(5, max(0.01, Double(most) / rate)))   // squared, so short fades are easy to set
        return GridRow { Text(t).fixedSize(); Slider(value: Binding(get: { (Double(v) / rate / top).squareRoot() }, set: { set(Int64($0 * $0 * top * rate)) }), in: 0...1) { hold($0, "Fade") }.frame(width: 170); Entry(text: ClipTime.text(v, rate)) { x in if let n = ClipTime.parse(x, rate) { once("Fade") { set(n) } } } }
    }
    @ViewBuilder private func cross(_ t: String, _ j: ClipJoin) -> some View {
        Divider(); GridRow { Text(t).font(.callout).foregroundStyle(.secondary).gridCellColumns(3) }
        time("Before the cut", j.before, Int64(rate * 2)) { s.setJoin(now(j), before: $0, after: now(j).after) }; time("After the cut", j.after, Int64(rate * 2)) { s.setJoin(now(j), before: now(j).before, after: $0) }
    }
    private func now(_ j: ClipJoin) -> ClipJoin { s.join(j.right.id, atEnd: false) ?? j }
    private func hold(_ down: Bool, _ n: String) { if down { s.begin(n) } else { s.end() } }
    private func once(_ n: String, _ f: () -> Void) { guard !s.recording else { return NSSound.beep() }; s.begin(n); f(); s.end() }
    private func fades(_ f: @escaping (inout Clip) -> Void) { let ids = s.selectedClips.contains(id) ? s.selectedClips : [id]; change(ids, f) }
    private func setGain(_ v: Float) { guard let was = s.clip(id)?.gain else { return }; let d = ClipGain.clean(v) - was; change(every && s.selectedClips.contains(id) ? s.selectedClips : [id]) { $0.gain = ClipGain.clean($0.gain + d) } }
    private func change(_ ids: Set<UUID>, _ f: (inout Clip) -> Void) { guard !s.recording else { return }; s.update { p in for i in p.strips.indices { for k in p.strips[i].clips.indices where ids.contains(p.strips[i].clips[k].id) { f(&p.strips[i].clips[k]) } } } }
    /// A number that can be typed over; Return or Tab sets it.
    struct Entry: View {
        let text: String, done: (String) -> Void; @Local private var typed = ""; @FocusState private var on: Bool
        var body: some View { TextField("", text: $typed).frame(width: 72).multilineTextAlignment(.trailing).monospacedDigit().focused($on).onAppear { typed = text }.onChange(of: text) { typed = text }.onSubmit { commit() }.onChange(of: on) { if !on { commit() } } }
        private func commit() { if typed != text { done(typed); typed = text } }
    }
}
