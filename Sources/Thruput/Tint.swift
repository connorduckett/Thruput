import Foundation

/// Colors that follow the grouping: a folder and everything in it share one, and tracks outside a folder go by name.
enum Tint {
    /// What each kind of strip starts with: track, aux, group, DCA, LR.
    static let plain = [0, 1, 2, 4, 7]
    private static let words: [(Int, Set<String>, [String])] = [   // color, whole words, beginnings of words; the first match wins
        (7, [], ["choir", "chorale"]),
        (6, ["bg", "bv", "harmony", "harmonies"], ["bgv", "backing", "background"]),
        (0, ["hat", "hihat", "tom", "oh", "ohl", "ohr", "sn", "bd", "sd", "ride", "rim", "spd", "cajon", "conga", "bongo", "shaker", "clap", "loop"], ["kick", "snare", "drum", "perc", "overhead", "cymbal", "crash", "tamb"]),
        (4, ["horn", "harp", "sax", "tuba", "oboe", "wind"], ["orch", "string", "violin", "viola", "cello", "brass", "trumpet", "trombone", "flute", "clarinet", "woodwind", "timpani", "saxophone"]),
        (1, ["bass", "sub"], []),
        (2, ["eg", "ag", "gtr", "uke", "acoustic", "electric"], ["guitar", "banjo", "mandolin", "ukulele", "dobro"]),
        (3, ["key", "nord", "organ", "b3", "synth", "pad", "grand", "rhodes", "wurli"], ["piano", "keyboard", "hammond"]),
        (5, ["lead", "vox", "vocal", "voice", "singer"], [])]
    static func of(_ name: String) -> Int? {
        let t = name.lowercased().split { !$0.isLetter && !$0.isNumber }.map { w -> String in let l = w.reversed().drop(while: \.isNumber).reversed(); return String(l).count > 1 ? String(l) : String(w) }
        if let w = words.first(where: { q in t.contains { x in q.1.contains(x) || (x.last == "s" && q.1.contains(String(x.dropLast()))) || q.2.contains { x.hasPrefix($0) } } }) { return w.0 }
        return t.contains("hh") ? (t.count == 1 ? 0 : 5) : nil   // HH alone is a hi-hat; "Red HH" is a handheld
    }
}

extension Project {
    /// True when something that decides colors differs: a strip, its name, its folder or a color picked by hand.
    func groupsDiffer(_ o: Project) -> Bool { strips.count != o.strips.count || zip(strips, o.strips).contains { $0.id != $1.id || $0.parent != $1.parent || $0.name != $1.name || $0.ownColor != $1.ownColor } }
    /// Colors every strip that hasn't been given a color by hand.
    mutating func tint() {
        var kids: [UUID?: [Int]] = [:]; for i in strips.indices { kids[strips[i].parent, default: []].append(i) }
        func go(_ i: Int, _ named: Int?, _ over: Int?) {   // named: the color of a folder whose name says what it holds
            let s = strips[i], mine = Tint.of(s.name); var c = Tint.plain[s.kind.rawValue]
            if s.kind == .track || s.kind.isFolder { c = named ?? mine ?? over ?? c }; if s.ownColor == true { c = s.color } else { strips[i].color = c }
            guard s.kind.isFolder else { return }; let pass = s.ownColor == true || mine != nil ? c : named; for k in kids[s.id] ?? [] { go(k, pass, c) }
        }
        for i in kids[nil] ?? [] { go(i, nil, nil) }
    }
    /// Sessions from before automatic colors: whatever isn't the plain color was picked by hand.
    mutating func adoptTints() { guard tinted != true else { return }; for i in strips.indices where strips[i].color != Tint.plain[strips[i].kind.rawValue] { strips[i].ownColor = true }; tinted = true; tint() }
}
