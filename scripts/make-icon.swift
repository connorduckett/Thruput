// Draws the Thruput mark: a fader seen as a letter T, with signal passing through on both sides.
// usage: swift scripts/make-icon.swift out.png [size] [mark]   ("mark" leaves out the background tile)
import AppKit
let a = CommandLine.arguments, size = a.count > 2 ? Int(a[2])! : 1024, bare = a.count > 3
func c(_ h: UInt32, _ o: CGFloat = 1) -> CGColor { CGColor(srgbRed: CGFloat(h >> 16 & 255) / 255, green: CGFloat(h >> 8 & 255) / 255, blue: CGFloat(h & 255) / 255, alpha: o) }
let g = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
g.scaleBy(x: CGFloat(size) / 1024, y: CGFloat(size) / 1024); g.translateBy(x: 0, y: 1024); g.scaleBy(x: 1, y: -1)
func rr(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ r: CGFloat, _ f: CGColor) { g.setFillColor(f); g.addPath(CGPath(roundedRect: CGRect(x: x, y: y, width: w, height: h), cornerWidth: r, cornerHeight: r, transform: nil)); g.fillPath() }
if !bare {
    g.saveGState(); g.addPath(CGPath(roundedRect: CGRect(x: 100, y: 100, width: 824, height: 824), cornerWidth: 186, cornerHeight: 186, transform: nil)); g.clip()
    g.drawLinearGradient(CGGradient(colorsSpace: nil, colors: [c(0x455561), c(0x313E50), c(0x3A435E)] as CFArray, locations: [0, 0.45, 1])!, start: CGPoint(x: 180, y: 100), end: CGPoint(x: 844, y: 924), options: []); g.restoreGState()
}
// signal bars either side of the fader
for (x, h) in [(180.0, 110.0), (262, 230), (344, 150)] { let k = c(0x9DB4D3); rr(x, 610 - h / 2, 46, h, 23, k); rr(1024 - x - 46, 610 - h / 2, 46, h, 23, k) }
rr(490, 196, 44, 120, 22, c(0x6C6F7F))                // the fader's track, showing above the cap
rr(464, 330, 96, 498, 48, c(0xEEF1F5))                // stem
rr(280, 262, 464, 150, 46, c(0xEEF1F5))               // bar: the fader's cap
rr(504, 262, 16, 150, 0, c(0x313E50))                 // the cap's centre line
let r = NSBitmapImageRep(cgImage: g.makeImage()!); try! r.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: a[1]))
