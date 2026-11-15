import AppKit
import DoesntSleepCore

enum Icons {
    /// Template image for the menu bar (macOS tints it). `scale` is points per art pixel.
    static func menuBar(_ kind: IconKind, scale: Double) -> NSImage {
        render(kind, scale: scale, template: true)
    }

    /// Coloured image for the open menu.
    static func color(_ kind: IconKind, scale: Double) -> NSImage {
        render(kind, scale: scale, template: false)
    }

    private static func render(_ kind: IconKind, scale s: Double, template: Bool) -> NSImage {
        let pixels = PixelArt.pixels(kind)
        let side = Double(PixelArt.gridSize) * s
        let image = NSImage(size: NSSize(width: side, height: side), flipped: true) { _ in
            for (p, ink) in pixels {
                if template && ink.isHole { continue }
                (template ? NSColor.black : color(ink)).setFill()
                NSRect(x: Double(p.x) * s, y: Double(p.y) * s, width: s, height: s).fill()
            }
            return true
        }
        image.isTemplate = template
        return image
    }

    private static func color(_ ink: PixelArt.Ink) -> NSColor {
        let c = ink.rgb
        return NSColor(srgbRed: c.red, green: c.green, blue: c.blue, alpha: 1)
    }
}
