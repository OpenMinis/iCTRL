import CoreGraphics
import Foundation

/// How the panel's own pixel grid sits relative to the upright screen.
///
/// Screenshots, frames and every coordinate a caller sends are upright screen
/// points. The panel need not be: an iPhone Duo's inner display is landscape
/// underneath, and XCUIScreen hands its buffer back that way with a flag to
/// turn it upright. Touch injection (XCPointerEventPath) can take points in
/// that same native grid, so an upright point has to be turned the same way
/// before it is sent, or the finger lands rotated 90° — in the other app.
enum TouchRotation: String, Equatable {
    /// The native grid is upright.
    case none
    /// Native grid = the upright screen turned 90° clockwise.
    case cw
    /// Native grid = the upright screen turned 90° counter-clockwise.
    case ccw
    /// Native grid = the upright screen turned 180°.
    case half
}

enum TouchSpace {
    /// An upright screen point (screen `size`, points) in the native grid.
    static func toNative(_ p: CGPoint, rotation: TouchRotation, screen size: CGSize) -> CGPoint {
        switch rotation {
        case .none: return p
        case .cw: return CGPoint(x: size.height - p.y, y: p.x)
        case .ccw: return CGPoint(x: p.y, y: size.width - p.x)
        case .half: return CGPoint(x: size.width - p.x, y: size.height - p.y)
        }
    }

    /// A native-grid point back upright (the inverse of `toNative`).
    static func toUpright(_ p: CGPoint, rotation: TouchRotation, screen size: CGSize) -> CGPoint {
        switch rotation {
        case .none: return p
        case .cw: return CGPoint(x: p.y, y: size.height - p.x)
        case .ccw: return CGPoint(x: size.width - p.y, y: p.x)
        case .half: return CGPoint(x: size.width - p.x, y: size.height - p.y)
        }
    }

    /// An upright luma image (`w`×`h`, row-major) turned as the native grid
    /// is: the result is `h`×`w` for a quarter turn.
    static func rotate(_ px: [UInt8], w: Int, h: Int, _ r: TouchRotation) -> (px: [UInt8], w: Int, h: Int) {
        guard px.count >= w * h else { return (px, w, h) }
        switch r {
        case .none:
            return (px, w, h)
        case .half:
            return (Array(px.prefix(w * h).reversed()), w, h)
        case .cw, .ccw:
            var out = [UInt8](repeating: 0, count: w * h)
            let size = CGSize(width: w, height: h)
            // Native image is h wide, w tall. Fill it by looking up each
            // native pixel's upright source (pixel centres, then floored).
            for ny in 0..<w {
                for nx in 0..<h {
                    let u = toUpright(CGPoint(x: Double(nx) + 0.5, y: Double(ny) + 0.5), rotation: r, screen: size)
                    let ux = min(w - 1, max(0, Int(u.x))), uy = min(h - 1, max(0, Int(u.y)))
                    out[ny * h + nx] = px[uy * w + ux]
                }
            }
            return (out, h, w)
        }
    }

    /// Which turn makes the upright capture look like the raw buffer: the one
    /// with the smallest mean difference. Read off the pixels rather than the
    /// image's orientation flag, whose naming of left and right is easy to
    /// get backwards. nil when the sizes fit no turn.
    static func detect(upright: [UInt8], uw: Int, uh: Int, raw: [UInt8], rw: Int, rh: Int)
        -> (rotation: TouchRotation, difference: Double)? {
        var best: (TouchRotation, Double)?
        for r in [TouchRotation.none, .half, .cw, .ccw] {
            let t = rotate(upright, w: uw, h: uh, r)
            guard t.w == rw, t.h == rh, raw.count >= rw * rh else { continue }
            var sum = 0
            for i in 0..<(rw * rh) { sum += abs(Int(t.px[i]) - Int(raw[i])) }
            let d = Double(sum) / Double(rw * rh)
            if best == nil || d < best!.1 { best = (r, d) }
        }
        return best
    }
}

/// The touch-space setting and what was detected, shared by every place that
/// injects touches.
final class TouchInjection {
    /// auto: turn points the way the screen capture shows the panel is turned.
    /// screen: never turn (the behaviour before this existed).
    /// cw / ccw / half: always turn that way — to test on a device without a
    /// rebuild when auto guesses wrong.
    enum Mode: String { case auto, screen, cw, ccw, half }

    static let defaultsKey = "ictrl.touchSpace"
    static var mode: Mode = Mode(rawValue: UserDefaults.standard.string(forKey: defaultsKey) ?? "") ?? .auto {
        didSet { UserDefaults.standard.set(mode.rawValue, forKey: defaultsKey); detectedAt = -1 }
    }

    /// Upright screen size in points, set once it is known.
    static var screen: CGSize = .zero
    /// Last detection, and when (monotonic seconds). -1 = never.
    static var detected: TouchRotation = .none
    static var detectedAt: TimeInterval = -1
    static var detail = "not detected yet"
    /// Re-detects (takes a screen capture); installed by ActionHandler. Only
    /// called on the main thread.
    static var detector: (() -> (TouchRotation, String)?)?

    static let ttl: TimeInterval = 10

    static func now() -> TimeInterval { ProcessInfo.processInfo.systemUptime }

    /// The rotation in force, re-detected when stale (main thread only; off
    /// it the last answer stands).
    static func rotation() -> TouchRotation {
        switch mode {
        case .screen: return .none
        case .cw: return .cw
        case .ccw: return .ccw
        case .half: return .half
        case .auto: break
        }
        if now() - detectedAt > ttl || detectedAt < 0, Thread.isMainThread, let d = detector, let (r, info) = d() {
            detected = r
            detail = info
            detectedAt = now()
        }
        return detected
    }

    /// An upright screen point as the point to inject.
    static func point(_ p: CGPoint) -> CGPoint {
        let r = rotation()
        guard r != .none, screen.width > 0 else { return p }
        return TouchSpace.toNative(p, rotation: r, screen: screen)
    }

    /// One line for the log: where a gesture was aimed and where it was sent.
    static func describe(_ p: CGPoint, _ what: String) -> String {
        let n = point(p)
        let r = rotation()
        return "👆 \(what) (\(Int(p.x)),\(Int(p.y))) screen → injected (\(Int(n.x)),\(Int(n.y))) "
            + "[\(r == .none ? "screen" : "panel-" + r.rawValue), mode \(mode.rawValue), \(detail)]"
    }
}
