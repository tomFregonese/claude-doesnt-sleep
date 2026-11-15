// Renders the app icon (the menu bar character holding a steaming mug, in colour) as PNG files.
// Used by scripts/build-app.sh:  make-icon <output.png> <pixel size> [background]
import AppKit
import DoesntSleepCore

let args = CommandLine.arguments
guard args.count >= 3, let size = Int(args[2]) else {
    FileHandle.standardError.write("usage: make-icon <output.png> <size> [dark|cream|night]\n".data(using: .utf8)!)
    exit(2)
}
let background = args.count > 3 ? args[3] : "dark"

func rgb(_ hex: UInt32) -> CGColor {
    CGColor(srgbRed: Double((hex >> 16) & 0xff) / 255, green: Double((hex >> 8) & 0xff) / 255,
            blue: Double(hex & 0xff) / 255, alpha: 1)
}
let (top, bottom): (CGColor, CGColor) = switch background {
case "dark": (rgb(0x3a3836), rgb(0x1f1e1d))
case "night": (rgb(0x34466b), rgb(0x1b2438))
default: (rgb(0xfbf7f0), rgb(0xeee6d8))
}

let s = CGFloat(size)
let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                    space: CGColorSpace(name: CGColorSpace.sRGB)!,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
ctx.interpolationQuality = .none

// macOS icon grid: a rounded square of 824/1024 of the canvas, centred.
let inset = s * 100 / 1024, side = s * 824 / 1024
let plate = CGPath(roundedRect: CGRect(x: inset, y: inset, width: side, height: side),
                   cornerWidth: side * 0.225, cornerHeight: side * 0.225, transform: nil)
ctx.addPath(plate)
ctx.clip()
ctx.drawLinearGradient(CGGradient(colorsSpace: nil, colors: [top, bottom] as CFArray, locations: [0, 1])!,
                       start: CGPoint(x: 0, y: s), end: CGPoint(x: 0, y: 0), options: [])

// The character, centred on its bounding box, ~70 % of the plate wide.
let pixels = PixelArt.pixels(.cupSteaming)
let xs = pixels.keys.map(\.x), ys = pixels.keys.map(\.y)
let w = CGFloat(xs.max()! - xs.min()! + 1), h = CGFloat(ys.max()! - ys.min()! + 1)
let cell = (side * 0.70 / max(w, h)).rounded(.down)
let ox = ((s - w * cell) / 2).rounded() - CGFloat(xs.min()!) * cell
let oy = ((s - h * cell) / 2).rounded() - CGFloat(ys.min()!) * cell
ctx.setShouldAntialias(false)   // crisp pixels, no seams between cells
for (p, ink) in pixels {
    let c = ink.rgb
    ctx.setFillColor(CGColor(srgbRed: c.red, green: c.green, blue: c.blue, alpha: 1))
    // CoreGraphics has y up; the art has y down.
    ctx.fill(CGRect(x: ox + CGFloat(p.x) * cell, y: s - (oy + CGFloat(p.y + 1) * cell), width: cell, height: cell))
}

let rep = NSBitmapImageRep(cgImage: ctx.makeImage()!)
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: args[1]))
