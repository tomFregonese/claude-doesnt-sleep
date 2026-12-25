import Foundation

/// The menu bar character, drawn on a 16×16 grid. This file is the only place the artwork lives,
/// so it can be swapped without touching anything else.
public enum PixelArt {
    public static let gridSize = 16

    public enum Ink: Sendable {
        case body, eye, cup, coffee, steam, zzz, bang, update
        /// Holes are left transparent in the monochrome (template) image.
        public var isHole: Bool { self == .eye }

        /// Colour (sRGB, 0...1) for the coloured renderings: the open menu and the app icon.
        public var rgb: (red: Double, green: Double, blue: Double) {
            switch self {
            case .body: return (0.80, 0.48, 0.35)      // #cc7a5a
            case .eye: return (0, 0, 0)
            case .cup: return (0.96, 0.95, 0.92)
            case .coffee: return (0.42, 0.24, 0.15)
            case .steam: return (0.60, 0.63, 0.65)
            case .zzz: return (0.49, 0.54, 0.65)
            case .bang: return (0.82, 0.27, 0.23)
            case .update: return (0.20, 0.48, 0.92)
            }
        }
    }

    public struct Pixel: Hashable, Sendable {
        public let x: Int, y: Int
    }

    /// `updateBadge`: a small up arrow in the top-left corner, the only corner free in every state,
    /// shown on top of any state while a new version is available (Q32).
    public static func pixels(_ kind: IconKind, updateBadge: Bool = false) -> [Pixel: Ink] {
        var g: [Pixel: Ink] = [:]
        func rect(_ x: Int, _ y: Int, _ w: Int, _ h: Int, _ ink: Ink) {
            for i in x..<(x + w) { for j in y..<(y + h) { g[Pixel(x: i, y: j)] = ink } }
        }
        func px(_ x: Int, _ y: Int, _ ink: Ink) { g[Pixel(x: x, y: y)] = ink }

        // Body, arms, four legs.
        rect(2, 5, 8, 6, .body)
        rect(0, 7, 2, 2, .body)
        rect(10, 7, 2, 2, .body)
        for x in [2, 4, 7, 9] { rect(x, 11, 1, 2, .body) }

        switch kind {
        case .cupSteaming:
            px(3, 6, .eye); px(8, 6, .eye)
            rect(12, 6, 3, 4, .cup)                                   // mug in hand, steaming
            rect(12, 6, 3, 1, .coffee)
            px(13, 4, .steam); px(14, 3, .steam); px(13, 2, .steam)
        case .cupStill:
            px(4, 7, .eye); px(9, 7, .eye)                            // looking down at the mug
            rect(12, 10, 3, 3, .cup)                                  // mug put down on the floor
            rect(12, 10, 3, 1, .coffee)
        case .sleeping:
            rect(3, 7, 2, 1, .eye); rect(7, 7, 2, 1, .eye)          // closed eyes
            rect(11, 0, 4, 1, .zzz); px(13, 1, .zzz); px(12, 2, .zzz); rect(11, 3, 4, 1, .zzz)
        case .dead:
            for x0 in [2, 7] {                                        // X eyes
                for (dx, dy) in [(0, 0), (2, 0), (1, 1), (0, 2), (2, 2)] { px(x0 + dx, 6 + dy, .eye) }
            }
            rect(13, 1, 2, 4, .bang); rect(13, 6, 2, 2, .bang)      // "!"
        }
        if updateBadge {
            px(1, 0, .update); rect(0, 1, 3, 1, .update); rect(1, 2, 1, 2, .update)   // ↑
        }
        return g
    }

    // MARK: - Large menu bar size

    /// The Large menu bar icon is 24 pt. Scaling the 16×16 art to it gives 1.5 pt per art pixel, which
    /// blurs every edge on a standard 1x screen. This is the same character redrawn on a 24×24 grid,
    /// 1 pt per cell. Any change to the artwork above has to be made here too.
    public static let largeGridSize = 24

    public static func largePixels(_ kind: IconKind, updateBadge: Bool = false) -> [Pixel: Ink] {
        var g: [Pixel: Ink] = [:]
        func rect(_ x: Int, _ y: Int, _ w: Int, _ h: Int, _ ink: Ink) {
            for i in x..<(x + w) { for j in y..<(y + h) { g[Pixel(x: i, y: j)] = ink } }
        }

        // Body, arms, four legs.
        rect(3, 7, 12, 9, .body)
        rect(0, 10, 3, 3, .body)
        rect(15, 10, 3, 3, .body)
        for x in [3, 6, 10, 13] { rect(x, 16, 2, 3, .body) }

        switch kind {
        case .cupSteaming:
            rect(5, 9, 2, 2, .eye); rect(11, 9, 2, 2, .eye)
            rect(18, 9, 5, 6, .cup)
            rect(18, 9, 5, 2, .coffee)
            rect(19, 6, 2, 2, .steam); rect(21, 4, 2, 2, .steam); rect(19, 2, 2, 2, .steam)
        case .cupStill:
            rect(6, 11, 2, 2, .eye); rect(12, 11, 2, 2, .eye)
            rect(18, 15, 5, 4, .cup)
            rect(18, 15, 5, 1, .coffee)
        case .sleeping:
            rect(4, 11, 3, 1, .eye); rect(11, 11, 3, 1, .eye)
            rect(17, 0, 6, 1, .zzz); rect(20, 1, 2, 1, .zzz); rect(19, 2, 2, 1, .zzz)
            rect(18, 3, 2, 1, .zzz); rect(17, 4, 2, 1, .zzz); rect(17, 5, 6, 1, .zzz)
        case .dead:
            for x0 in [3, 10] {
                for i in 0..<5 { rect(x0 + i, 9 + i, 1, 1, .eye); rect(x0 + 4 - i, 9 + i, 1, 1, .eye) }
            }
            rect(20, 1, 3, 7, .bang); rect(20, 9, 3, 3, .bang)
        }
        if updateBadge {
            rect(2, 0, 1, 1, .update); rect(1, 1, 3, 1, .update); rect(0, 2, 5, 1, .update); rect(2, 3, 1, 3, .update)
        }
        return g
    }
}
