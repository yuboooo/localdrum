// Generates the app icon: swift Resources/make-icon.swift Resources/icon-1024.png, then iconutil (see scripts/build.sh).
// The mark: a drum head seen from above, a thin beat line through it, and an orange hit landing just beside the
// line — timing, which is what the app is about. Flat, on the same dark ink tile as localcut.
import AppKit

func c(_ hex: UInt32, _ a: CGFloat = 1) -> NSColor {
    NSColor(red: CGFloat((hex >> 16) & 255) / 255, green: CGFloat((hex >> 8) & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: a)
}
let size: CGFloat = 1024
let body = CGRect(x: 100, y: 100, width: 824, height: 824)           // Apple icon grid
let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!

let img = NSImage(size: NSSize(width: size, height: size))
img.lockFocus()
let ctx = NSGraphicsContext.current!.cgContext

// tile
let tile = NSBezierPath(roundedRect: body, xRadius: 185, yRadius: 185)
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -16), blur: 34, color: NSColor.black.withAlphaComponent(0.35).cgColor)
NSColor.black.setFill(); tile.fill()
ctx.restoreGState()
ctx.saveGState()
tile.addClip()
let bg = CGGradient(colorsSpace: sRGB, colors: [c(0x2C2E37).cgColor, c(0x121318).cgColor] as CFArray, locations: nil)!
ctx.drawLinearGradient(bg, start: CGPoint(x: 200, y: 924), end: CGPoint(x: 824, y: 100), options: [])

let center = CGPoint(x: size / 2, y: size / 2)
// drum: shell rim + head
let rimR: CGFloat = 300, headR: CGFloat = 262
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: NSColor.black.withAlphaComponent(0.35).cgColor)
c(0x3B3E4A).setFill()
NSBezierPath(ovalIn: CGRect(x: center.x - rimR, y: center.y - rimR, width: 2 * rimR, height: 2 * rimR)).fill()
ctx.restoreGState()
c(0xFBF1E6).setFill()
NSBezierPath(ovalIn: CGRect(x: center.x - headR, y: center.y - headR, width: 2 * headR, height: 2 * headR)).fill()
// tension lugs on the rim
for k in 0..<8 {
    let a = CGFloat(k) / 8 * 2 * .pi + .pi / 8
    let p = CGPoint(x: center.x + cos(a) * (rimR + headR) / 2, y: center.y + sin(a) * (rimR + headR) / 2)
    c(0x8A8E9C).setFill()
    NSBezierPath(ovalIn: CGRect(x: p.x - 9, y: p.y - 9, width: 18, height: 18)).fill()
}
// beat line
let line = NSBezierPath()
line.move(to: CGPoint(x: center.x - 30, y: center.y - 190)); line.line(to: CGPoint(x: center.x - 30, y: center.y + 190))
line.lineWidth = 12; line.lineCapStyle = .round
c(0x2C2E37, 0.85).setStroke(); line.stroke()
// the hit, a touch late, with a soft ring
let hit = CGPoint(x: center.x + 34, y: center.y + 6)
c(0xFF8A4A, 0.25).setFill()
NSBezierPath(ovalIn: CGRect(x: hit.x - 92, y: hit.y - 92, width: 184, height: 184)).fill()
c(0xFF8A4A).setFill()
NSBezierPath(ovalIn: CGRect(x: hit.x - 56, y: hit.y - 56, width: 112, height: 112)).fill()
ctx.restoreGState()

// rim light
let rimLight = NSBezierPath(roundedRect: body.insetBy(dx: 1.5, dy: 1.5), xRadius: 184, yRadius: 184)
rimLight.lineWidth = 3; c(0xFFFFFF, 0.14).setStroke(); rimLight.stroke()
img.unlockFocus()

let rep = NSBitmapImageRep(data: img.tiffRepresentation!)!
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
