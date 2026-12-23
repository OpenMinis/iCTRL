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
    /// auto: with several displays (iPhone Duo) records are made as XCTest's
    ///   own taps make them: they name the lit display and its orientation,
    ///   and points are turned into that panel's portrait grid. All three are
    ///   needed. Otherwise records carry SpringBoard's orientation.
    /// xctest: always XCTest's own taps: element taps for refs, coordinate
    ///   taps (press, drag) for points.
    /// display: synthesized records sent to the app window's display.
    /// screen: plain portrait records, points as given (the old behaviour).
    /// cw / ccw / half: plain records, points turned by hand that way.
    enum Mode: String { case auto, display, xctest, screen, cw, ccw, half }

    static let defaultsKey = "ictrl.touchSpace"
    static var mode: Mode = Mode(rawValue: UserDefaults.standard.string(forKey: defaultsKey) ?? "") ?? .auto {
        didSet { UserDefaults.standard.set(mode.rawValue, forKey: defaultsKey); detectedAt = -1 }
    }
    /// Extra per-axis factors on the injected point, for experiments
    /// (config touch_scale_x / touch_scale_y). Not persisted.
    static var scaleX: Double = 1
    static var scaleY: Double = 1

    /// Upright screen size in points, set once it is known.
    static var screen: CGSize = .zero
    /// What the last capture showed (diagnostics only), and when. -1 = never.
    static var detected: TouchRotation = .none
    static var detectedAt: TimeInterval = -1
    static var detail = "not detected yet"
    /// Re-reads the screen geometry (takes a capture); installed by
    /// ActionHandler. Only called on the main thread.
    static var detector: (() -> (TouchRotation, String)?)?
    /// SpringBoard's interface orientation (UIInterfaceOrientation raw value,
    /// 0 unknown) for orientation-aware records; installed by ActionHandler.
    static var orientationProvider: (() -> Int)?
    static var orientation = 0
    /// How many displays XCTest lists; set by ActionHandler.
    static var displayCount: () -> Int = { 1 }
    /// Whether the last touch went through XCTest's own taps.
    static var lastWasNative = false

    /// Whether touches go through XCTest's own taps right now.
    static func useNative() -> Bool {
        mode == .xctest
    }

    /// The lit display's ID on a device with several; nil on any other.
    static var mainDisplay: () -> UInt64? = { nil }

    /// The display records must name, or nil when they needn't.
    static func panelDisplay() -> UInt64? {
        guard mode == .auto, displayCount() > 1 else { return nil }
        return mainDisplay()
    }

    /// The panel's portrait grid against the upright screen, by
    /// UIInterfaceOrientation raw value. Measured on an iPhone Duo at 3:
    /// XCTest sends a tap at (118,42) of 951x669 as (627,118).
    static func turn(forInterfaceOrientation o: Int) -> TouchRotation {
        switch o {
        case 2: return .half
        case 3: return .cw
        case 4: return .ccw
        default: return .none
        }
    }

    static let ttl: TimeInterval = 10

    static func now() -> TimeInterval { ProcessInfo.processInfo.systemUptime }

    /// Refreshes the diagnostics and the orientation when stale (main thread
    /// only; off it the last values stand).
    static func refresh() {
        guard now() - detectedAt > ttl || detectedAt < 0, Thread.isMainThread else { return }
        detectedAt = now()
        if let o = orientationProvider?() { orientation = o }
        if let d = detector, let (r, info) = d() {
            detected = r
            detail = info
        }
    }

    /// The hand-made turn in force: only the forcing modes turn by hand.
    static func rotation() -> TouchRotation {
        switch mode {
        case .cw: return .cw
        case .ccw: return .ccw
        case .half: return .half
        case .auto: return panelDisplay() == nil ? .none : turn(forInterfaceOrientation: orientation)
        case .display, .xctest, .screen: return .none
        }
    }

    /// The interface orientation records should carry, or 0 for a plain one.
    static func recordOrientation() -> Int {
        guard mode == .auto || mode == .display else { return 0 }
        refresh()
        // A stale orientation sends a touch to the wrong place on a turned
        // panel, so there it is read for every gesture.
        if panelDisplay() != nil, Thread.isMainThread, let o = orientationProvider?(), o > 0 { orientation = o }
        return orientation
    }

    /// An upright screen point as the point to inject.
    static func point(_ p: CGPoint) -> CGPoint {
        var n = p
        let r = rotation()
        if r != .none, screen.width > 0 { n = TouchSpace.toNative(p, rotation: r, screen: screen) }
        if scaleX != 1 || scaleY != 1 { n = CGPoint(x: n.x * CGFloat(scaleX), y: n.y * CGFloat(scaleY)) }
        return n
    }

    static var spaceName: String {
        var s: String
        switch mode {
        case .xctest: s = "xctest"
        case .auto:
            s = orientation > 0 ? "orientation-\(orientation)" : "screen"
            if let d = panelDisplay() { s = "display-\(d) " + s }
        case .display: s = orientation > 0 ? "orientation-\(orientation)" : "screen"
        case .screen: s = "screen"
        default: s = "turned-" + mode.rawValue
        }
        if scaleX != 1 || scaleY != 1 { s += String(format: " scaled %.2gx%.2g", scaleX, scaleY) }
        return s
    }

    /// One line for the log: where a gesture was aimed and what was sent.
    static func describe(_ p: CGPoint, _ what: String) -> String {
        refresh()
        let n = point(p)
        return "👆 \(what) (\(Int(p.x)),\(Int(p.y))) screen → injected (\(Int(n.x)),\(Int(n.y))) "
            + "[\(spaceName), mode \(mode.rawValue), \(detail)]"
    }
}
