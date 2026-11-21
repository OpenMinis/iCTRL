import CoreGraphics
import Foundation

/// Where an app is drawn on screen, and how its own coordinates map there.
///
/// Full screen, an app's accessibility frames are screen points, which is what
/// touch injection takes. In split view (iPhone Duo, iPad) an app can report
/// its tree in its OWN coordinates instead: an iPhone-only app shown scaled in
/// the right pane still says its root is {{0, 0}, {375, 667}}. A tap at such a
/// frame lands wherever those numbers fall on the whole screen — usually in the
/// other app. This type holds the mapping; `AppViewportResolver` finds it.
struct AppViewport: Equatable {
    /// The app's root frame size, in its own points.
    var appSize: CGSize
    /// Where that root is drawn, in screen points.
    var screenRect: CGRect

    var scaleX: Double { appSize.width > 0 ? Double(screenRect.width / appSize.width) : 1 }
    var scaleY: Double { appSize.height > 0 ? Double(screenRect.height / appSize.height) : 1 }

    func toScreen(_ p: CGPoint) -> CGPoint {
        CGPoint(x: screenRect.minX + p.x * CGFloat(scaleX), y: screenRect.minY + p.y * CGFloat(scaleY))
    }

    func toScreen(_ r: CGRect) -> CGRect {
        guard !r.isNull, !r.isInfinite else { return r }
        let o = toScreen(r.origin)
        return CGRect(x: o.x, y: o.y, width: r.width * CGFloat(scaleX), height: r.height * CGFloat(scaleY))
    }

    func toApp(_ p: CGPoint) -> CGPoint {
        CGPoint(x: (p.x - screenRect.minX) / CGFloat(scaleX), y: (p.y - screenRect.minY) / CGFloat(scaleY))
    }
}

/// How one app's frames relate to the screen.
enum AppPlacement: Equatable {
    /// Root covers the screen: frames are screen points.
    case fullScreen
    /// Root is smaller than the screen but already reported where it is drawn
    /// (non-zero origin, or a left pane at scale 1): frames are screen points.
    case screenSpace(CGRect)
    /// Root is in the app's own coordinates; frames must go through the viewport.
    case mapped(AppViewport, source: String)
    /// Root is in the app's own coordinates and its window wasn't found: no
    /// frame from this app can be turned into a screen point.
    case unresolved(String)

    /// The app's window on screen, when known and smaller than the screen.
    var pane: CGRect? {
        switch self {
        case .fullScreen, .unresolved: return nil
        case .screenSpace(let r): return r
        case .mapped(let v, _): return v.screenRect
        }
    }

    var viewport: AppViewport? {
        if case .mapped(let v, _) = self { return v }
        return nil
    }

    var state: String {
        switch self {
        case .fullScreen: return "full_screen"
        case .screenSpace: return "screen_space"
        case .mapped: return "mapped"
        case .unresolved: return "unresolved"
        }
    }

    /// Why a tap meant for this app at screen point `p` must not be sent, or
    /// nil when it may. Refusing beats tapping: a miss here lands in the other
    /// app, where it can press anything.
    func tapRefusal(at p: CGPoint, app: String) -> String? {
        switch self {
        case .fullScreen:
            return nil
        case .unresolved(let why):
            return "\(app) is in split view and its window couldn't be located on screen (\(why)), so its "
                + "element frames can't be turned into screen points and a tap could land in the other app. "
                + "Nothing was tapped. Read the target's position off a screenshot and tap{x,y,bundle_id}."
        case .screenSpace, .mapped:
            guard let r = pane, !r.insetBy(dx: -1, dy: -1).contains(p) else { return nil }
            return "(\(Int(p.x)),\(Int(p.y))) is outside \(app)'s window on screen "
                + "(x \(Int(r.minX))–\(Int(r.maxX)), y \(Int(r.minY))–\(Int(r.maxY))), so it would land in "
                + "another app. Nothing was tapped."
        }
    }

    /// Wire form shared with ForegroundApp, which caches it per bundle id.
    var dictionary: [String: Any] {
        var d: [String: Any] = ["state": state]
        switch self {
        case .fullScreen:
            break
        case .screenSpace(let r):
            d["x"] = Double(r.minX); d["y"] = Double(r.minY); d["w"] = Double(r.width); d["h"] = Double(r.height)
            d["source"] = "tree"
        case .mapped(let v, let source):
            let r = v.screenRect
            d["x"] = Double(r.minX); d["y"] = Double(r.minY); d["w"] = Double(r.width); d["h"] = Double(r.height)
            d["app_w"] = Double(v.appSize.width); d["app_h"] = Double(v.appSize.height)
            d["source"] = source
        case .unresolved(let why):
            d["reason"] = why
        }
        return d
    }

    init?(dictionary d: [String: Any]) {
        func num(_ k: String) -> CGFloat? { (d[k] as? NSNumber).map { CGFloat($0.doubleValue) } }
        func rect() -> CGRect? {
            guard let x = num("x"), let y = num("y"), let w = num("w"), let h = num("h"), w > 0, h > 0 else { return nil }
            return CGRect(x: x, y: y, width: w, height: h)
        }
        switch d["state"] as? String {
        case "full_screen":
            self = .fullScreen
        case "screen_space":
            guard let r = rect() else { return nil }
            self = .screenSpace(r)
        case "mapped":
            guard let r = rect(), let aw = num("app_w"), let ah = num("app_h"), aw > 0, ah > 0 else { return nil }
            self = .mapped(AppViewport(appSize: CGSize(width: aw, height: ah), screenRect: r),
                           source: d["source"] as? String ?? "")
        case "unresolved":
            self = .unresolved(d["reason"] as? String ?? "unknown")
        default:
            return nil
        }
    }
}

/// A rectangle SpringBoard's tree offers as an app window, with its label.
struct PaneCandidate: Equatable {
    var rect: CGRect
    var label: String
}

enum AppViewportResolver {
    /// Points of slack when comparing frames: trees round to whole points.
    static let slack: CGFloat = 2
    /// Largest relative aspect-ratio difference between an app's root and the
    /// window it is drawn in. Scaled apps keep their shape; more than this and
    /// the rectangle is something else.
    static let aspectTolerance = 0.06

    /// What the root frame alone says, or nil when the window must be found.
    static func classify(root: CGRect, screen: CGSize) -> AppPlacement? {
        guard screen.width > 0, screen.height > 0, root.width > 0, root.height > 0 else { return .fullScreen }
        let atOrigin = abs(root.minX) <= slack && abs(root.minY) <= slack
        let fills = abs(root.width - screen.width) <= slack && abs(root.height - screen.height) <= slack
        if atOrigin && fills { return .fullScreen }
        // Already where it is drawn: an iPad right pane reports x = 507.
        if !atOrigin { return .screenSpace(root) }
        return nil
    }

    /// Window-sized rectangles in a rendered SpringBoard tree (the
    /// `Type, label: '…', {{x, y}, {w, h}}` lines ForegroundApp writes).
    static func candidates(inTree body: String, screen: CGSize) -> [PaneCandidate] {
        var out: [PaneCandidate] = []
        for line in body.split(separator: "\n") {
            guard let r = line.range(of: "{{"),
                  let e = line.range(of: "}}", range: r.lowerBound..<line.endIndex) else { continue }
            let v = line[r.lowerBound..<e.upperBound]
                .split(whereSeparator: { !"-0123456789.".contains($0) }).compactMap { Double($0) }
            guard v.count >= 4 else { continue }
            let rect = CGRect(x: v[0], y: v[1], width: v[2], height: v[3])
            guard isWindowSized(rect, screen: screen) else { continue }
            var label = ""
            if let lr = line.range(of: ", label: '") {
                let rest = line[lr.upperBound...]
                if let le = rest.range(of: "'") { label = String(rest[..<le.lowerBound]) }
            }
            out.append(PaneCandidate(rect: rect, label: label))
        }
        return out
    }

    /// On screen, smaller than it, and big enough to hold an app.
    static func isWindowSized(_ r: CGRect, screen: CGSize) -> Bool {
        let s = CGRect(origin: .zero, size: screen).insetBy(dx: -slack, dy: -slack)
        guard s.contains(r), r.width >= screen.width * 0.2, r.height >= screen.height * 0.2 else { return false }
        let fills = r.width >= screen.width - slack && r.height >= screen.height - slack
        return !fills
    }

    /// The one window an app of `appSize` is drawn in, or why there isn't one.
    /// Ambiguity is a failure: picking the wrong one of two same-shaped panes
    /// sends taps into the other app.
    static func choose(appSize: CGSize, appName: String?, among candidates: [PaneCandidate])
        -> Result<CGRect, PaneError> {
        guard appSize.width > 0, appSize.height > 0 else { return .failure(.noMatch(0)) }
        let aspect = Double(appSize.width / appSize.height)
        var fits: [PaneCandidate] = []
        for c in candidates where c.rect.width > 0 && c.rect.height > 0 {
            let a = Double(c.rect.width / c.rect.height)
            guard abs(a - aspect) / aspect <= aspectTolerance else { continue }
            // Drawn at most at its own size, never shrunk to a sliver.
            let s = Double(c.rect.width / appSize.width)
            guard s >= 0.25, s <= 1.05 else { continue }
            if fits.contains(where: { near($0.rect, c.rect) }) { continue }
            fits.append(c)
        }
        if let name = appName?.trimmingCharacters(in: .whitespaces), !name.isEmpty, fits.count > 1 {
            let named = fits.filter { !$0.label.isEmpty && ($0.label.contains(name) || name.contains($0.label)) }
            if !named.isEmpty { fits = named }
        }
        switch fits.count {
        case 1: return .success(fits[0].rect)
        case 0: return .failure(.noMatch(candidates.count))
        default: return .failure(.ambiguous(fits.count))
        }
    }

    enum PaneError: Error, Equatable {
        case noMatch(Int)
        case ambiguous(Int)

        var text: String {
            switch self {
            case .noMatch(let n): return "no window on screen has the app's shape (\(n) checked)"
            case .ambiguous(let n): return "\(n) windows on screen have the app's shape"
            }
        }
    }

    static func near(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) <= slack && abs(a.minY - b.minY) <= slack
            && abs(a.width - b.width) <= slack && abs(a.height - b.height) <= slack
    }

    /// The whole decision: root first, then SpringBoard's tree, then the
    /// screenshot (called only when needed — it costs a capture).
    static func resolve(root: CGRect, screen: CGSize, appName: String?,
                        springboard: [PaneCandidate], screenshotPanes: () -> [CGRect]?) -> AppPlacement {
        if let p = classify(root: root, screen: screen) { return p }
        let size = root.size
        func placement(_ r: CGRect, _ source: String) -> AppPlacement {
            let v = AppViewport(appSize: size, screenRect: r)
            // A left pane drawn at its own size: its frames already are screen points.
            if abs(r.minX) <= slack, abs(r.minY) <= slack, abs(v.scaleX - 1) < 0.01, abs(v.scaleY - 1) < 0.01 {
                return .screenSpace(CGRect(origin: .zero, size: size))
            }
            return .mapped(v, source: source)
        }
        var why: [String] = []
        switch choose(appSize: size, appName: appName, among: springboard) {
        case .success(let r): return placement(r, "springboard")
        case .failure(let e): why.append("SpringBoard: " + e.text)
        }
        guard let shots = screenshotPanes() else {
            why.append("screenshot: not taken")
            return .unresolved(why.joined(separator: "; "))
        }
        switch choose(appSize: size, appName: nil, among: shots.map { PaneCandidate(rect: $0, label: "") }) {
        case .success(let r): return placement(r, "screenshot")
        case .failure(let e): why.append("screenshot: " + e.text)
        }
        return .unresolved(why.joined(separator: "; "))
    }

    // MARK: - Screenshot

    /// Panes in a one-luma-byte-per-point screenshot: the busy rectangles left
    /// once the dark divider and letterbox bars are cut away. A column or row
    /// counts as a bar when nearly all of it is near-black.
    ///
    /// A dark-mode app can have black margins of its own, which shrink its
    /// pane here; the shape check in `choose` then rejects it rather than
    /// mapping taps onto the wrong rectangle.
    static func panes(luma: [UInt8], width: Int, height: Int,
                      darkBelow: UInt8 = 24, barShare: Double = 0.97) -> [CGRect] {
        guard width > 0, height > 0, luma.count >= width * height else { return [] }
        func dark(_ v: UInt8) -> Bool { v < darkBelow }
        func columnIsBar(_ x: Int, _ y0: Int, _ y1: Int) -> Bool {
            var n = 0
            for y in y0..<y1 where dark(luma[y * width + x]) { n += 1 }
            return Double(n) >= Double(y1 - y0) * barShare
        }
        func rowIsBar(_ y: Int, _ x0: Int, _ x1: Int) -> Bool {
            var n = 0
            for x in x0..<x1 where dark(luma[y * width + x]) { n += 1 }
            return Double(n) >= Double(x1 - x0) * barShare
        }
        func runs(_ count: Int, minLength: Int, isBar: (Int) -> Bool) -> [Range<Int>] {
            var out: [Range<Int>] = []
            var start: Int?
            for i in 0...count {
                let bar = i == count || isBar(i)
                if !bar, start == nil { start = i }
                if bar, let s = start {
                    if i - s >= minLength { out.append(s..<i) }
                    start = nil
                }
            }
            return out
        }
        var out: [CGRect] = []
        for cols in runs(width, minLength: max(1, width * 15 / 100), isBar: { columnIsBar($0, 0, height) }) {
            let rows = runs(height, minLength: max(1, height * 20 / 100),
                            isBar: { rowIsBar($0, cols.lowerBound, cols.upperBound) })
            // The tallest stretch: a status bar strip above the panes is short.
            guard let r = rows.max(by: { $0.count < $1.count }) else { continue }
            out.append(CGRect(x: cols.lowerBound, y: r.lowerBound, width: cols.count, height: r.count))
        }
        return out
    }
}
