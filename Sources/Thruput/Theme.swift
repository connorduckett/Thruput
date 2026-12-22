import AppKit

extension NSColor {
    convenience init(hex: UInt32, _ a: CGFloat = 1) { self.init(srgbRed: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: a) }
}

enum Theme {
    // The five palette colours
    static let charcoal = NSColor(hex: 0x313E50), indigo = NSColor(hex: 0x3A435E), teal = NSColor(hex: 0x455561), slate = NSColor(hex: 0x5C6672), grey = NSColor(hex: 0x6C6F7F)
    // Shades derived from them
    static let back = NSColor(hex: 0x1E2733), well = NSColor(hex: 0x18202A), panel = NSColor(hex: 0x28333F), line = NSColor(hex: 0x141B24)
    static let text = NSColor(hex: 0xEEF1F5), dim = NSColor(hex: 0xA9B2BF), faint = NSColor(hex: 0x7F8997), accent = NSColor(hex: 0x9DB4D3)
    // Signals an engineer reads by colour
    static let rec = NSColor(hex: 0xE0524F), solo = NSColor(hex: 0xE8C15A), mute = NSColor(hex: 0xE08A4A), input = NSColor(hex: 0x6FB0D8), green = NSColor(hex: 0x67B98A), yellow = NSColor(hex: 0xE3C35C)
    static let strips: [NSColor] = [0x7F9BBF, 0x8589BE, 0x6FA3A6, 0x8FAE86, 0xC2A66B, 0xC08573, 0xB07A9C, 0x8E97A3].map { NSColor(hex: $0) }

    static func font(_ s: CGFloat, _ w: NSFont.Weight = .regular) -> NSFont { .systemFont(ofSize: s, weight: w) }
    static func mono(_ s: CGFloat, _ w: NSFont.Weight = .regular) -> NSFont { .monospacedDigitSystemFont(ofSize: s, weight: w) }
}

/// Small drawing kit used by the custom views (all of them flipped).
enum Draw {
    static func fill(_ r: CGRect, _ c: NSColor, _ radius: CGFloat = 0) { c.setFill(); if radius > 0 { NSBezierPath(roundedRect: r, xRadius: radius, yRadius: radius).fill() } else { r.fill() } }
    static func stroke(_ r: CGRect, _ c: NSColor, _ radius: CGFloat = 0, _ w: CGFloat = 1) { c.setStroke(); let p = NSBezierPath(roundedRect: r.insetBy(dx: w / 2, dy: w / 2), xRadius: radius, yRadius: radius); p.lineWidth = w; p.stroke() }
    private static var cache: [String: [NSAttributedString.Key: Any]] = [:]
    static func text(_ s: String, _ r: CGRect, _ f: NSFont, _ c: NSColor, _ align: NSTextAlignment = .left) {
        let key = "\(f.fontName)\(f.pointSize)\(align.rawValue)"; var a = cache[key] ?? { let p = NSMutableParagraphStyle(); p.alignment = align; p.lineBreakMode = .byTruncatingTail; let d: [NSAttributedString.Key: Any] = [.font: f, .paragraphStyle: p]; cache[key] = d; return d }()
        a[.foregroundColor] = c; let h = ceil(f.ascender - f.descender); (s as NSString).draw(in: CGRect(x: r.minX, y: r.minY + (r.height - h) / 2, width: r.width, height: h + 1), withAttributes: a)
    }
    static func button(_ s: String, _ r: CGRect, on: Bool, _ c: NSColor, font: CGFloat = 10) { fill(r, on ? c : Theme.slate.withAlphaComponent(0.55), 3); text(s, r, Theme.font(font, .bold), on ? Theme.back : Theme.dim, .center) }
    static func symbol(_ n: String, _ r: CGRect, _ c: NSColor, _ size: CGFloat = 13, _ w: NSFont.Weight = .semibold) {
        guard let i = NSImage(systemSymbolName: n, accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: size, weight: w).applying(.init(paletteColors: [c]))) else { return }
        i.draw(in: CGRect(x: r.midX - i.size.width / 2, y: r.midY - i.size.height / 2, width: i.size.width, height: i.size.height), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }
    static func meter(_ r: CGRect, _ level: Float, hold: Float) {
        fill(r, Theme.well); func y(_ db: Float) -> CGFloat { r.maxY - r.height * CGFloat(max(0, min(1, (db + 60) / 66))) }
        for (a, b, c) in [(Float(-60), Float(-18), Theme.green), (-18, -6, Theme.yellow), (-6, 6, Theme.rec)] where level > a { let t = y(min(level, b)); fill(CGRect(x: r.minX, y: t, width: r.width, height: y(a) - t), c) }
        if hold > -58 { fill(CGRect(x: r.minX, y: y(hold), width: r.width, height: 1.5), hold > -0.1 ? Theme.rec : Theme.text) }
    }
}

/// Menu item with a closure.
final class ActionItem: NSMenuItem {
    private let run: () -> Void
    init(_ t: String, on: Bool = false, enabled: Bool = true, _ f: @escaping () -> Void) { run = f; super.init(title: t, action: #selector(fire), keyEquivalent: ""); target = self; state = on ? .on : .off; isEnabled = enabled }
    required init(coder: NSCoder) { fatalError() }
    @objc private func fire() { run() }
}
extension NSMenu {
    convenience init(items: [NSMenuItem]) { self.init(); autoenablesItems = false; items.forEach(addItem) }
    func pop(_ v: NSView, _ r: CGRect) { popUp(positioning: nil, at: CGPoint(x: r.minX, y: v.isFlipped ? r.maxY : r.minY), in: v) }
}
extension NSMenuItem {
    static func sub(_ t: String, _ items: [NSMenuItem]) -> NSMenuItem { let i = NSMenuItem(title: t, action: nil, keyEquivalent: ""); i.submenu = NSMenu(items: items); return i }
}
/// In-place text entry over a custom-drawn label.
final class InlineEditor: NSTextField, NSTextFieldDelegate {
    private var done: ((String) -> Void)?
    static func open(in v: NSView, _ r: CGRect, _ s: String, _ f: @escaping (String) -> Void) {
        let e = InlineEditor(frame: r.insetBy(dx: -2, dy: -2)); e.stringValue = s; e.font = Theme.font(11); e.delegate = e; e.done = f; e.focusRingType = .none; e.bezelStyle = .squareBezel; e.backgroundColor = Theme.well; e.textColor = Theme.text; v.addSubview(e); v.window?.makeFirstResponder(e); e.currentEditor()?.selectAll(nil)
    }
    private func finish(_ keep: Bool) { guard let d = done else { return }; done = nil; let s = stringValue, w = window, sv = superview; removeFromSuperview(); w?.makeFirstResponder(sv); if keep { d(s) } }
    func controlTextDidEndEditing(_ n: Notification) { finish(true) }
    override func cancelOperation(_ sender: Any?) { finish(false) }
    func control(_ c: NSControl, textView: NSTextView, doCommandBy s: Selector) -> Bool { if s == #selector(cancelOperation(_:)) { finish(false); return true }; return false }
}
