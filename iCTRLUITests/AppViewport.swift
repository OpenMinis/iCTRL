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

/// A rectangle offered as an app window: from SpringBoard's tree (with its
/// label) or cut out of a screenshot.
struct PaneCandidate: Equatable {
    var rect: CGRect
    var label: String
    var source: String = "springboard"
}

/// A piece of text and where it is: an app's labelled element in its own
/// points, or an OCR box in screen points.
struct TextBox: Equatable {
    var text: String
    var rect: CGRect
}

/// What the resolver decided, and a line per candidate saying why — the
/// runner logs these, since a wrong window is only diagnosable from them.
struct PlacementResolution {
    var placement: AppPlacement
    var report: [String]
}

enum AppViewportResolver {
    /// Points of slack when comparing frames: trees round to whole points.
    static let slack: CGFloat = 2
    /// Range of per-axis scale an app can be drawn at. Split view can squeeze
    /// one axis more than the other (iPhone Duo: x 0.49, y 0.90), so the axes
    /// are checked separately and the shape is not.
    static let scaleRange: ClosedRange<Double> = 0.25...1.05
    /// Labels a window must show where the mapping puts them before it is
    /// trusted, and the margin the best window must win by.
    static let minTextMatches = 2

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

    /// Why `r` can't be the window of an app of `appSize`, or nil if it can.
    static func implausible(_ r: CGRect, appSize: CGSize, screen: CGSize, exclude: [CGRect]) -> String? {
        guard isWindowSized(r, screen: screen) else { return "not window-sized" }
        let sx = Double(r.width / appSize.width), sy = Double(r.height / appSize.height)
        guard scaleRange.contains(sx), scaleRange.contains(sy) else {
            return String(format: "scale x %.2f / y %.2f out of range", sx, sy)
        }
        for e in exclude {
            let i = r.intersection(e)
            if !i.isNull, i.width * i.height > r.width * r.height * 0.5 { return "another app's window" }
        }
        return nil
    }

    static func near(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) <= slack && abs(a.minY - b.minY) <= slack
            && abs(a.width - b.width) <= slack && abs(a.height - b.height) <= slack
    }

    /// Intersection over union.
    static func overlap(_ a: CGRect, _ b: CGRect) -> Double {
        let i = a.intersection(b)
        guard !i.isNull else { return 0 }
        let inter = Double(i.width * i.height)
        let union = Double(a.width * a.height + b.width * b.height) - inter
        return union > 0 ? inter / union : 0
    }

    static func describe(_ r: CGRect) -> String {
        "\(Int(r.minX.rounded())),\(Int(r.minY.rounded())) \(Int(r.width.rounded()))x\(Int(r.height.rounded()))"
    }

    // MARK: - Content check

    static func normalized(_ s: String) -> String {
        s.lowercased().filter { !$0.isWhitespace }
    }

    /// Whether an OCR string reads as this label: equal, or one holding the
    /// other when the shorter part is long enough not to match by chance.
    static func sameText(_ label: String, _ ocr: String) -> Bool {
        if label == ocr { return true }
        if ocr.count >= 3, label.contains(ocr) { return true }
        if label.count >= 2, ocr.contains(label) { return true }
        return false
    }

    /// The labels worth matching: distinct, 2–40 characters.
    static func usableLabels(_ labels: [TextBox]) -> [TextBox] {
        var seen = Set<String>()
        var out: [TextBox] = []
        for l in labels {
            let t = normalized(l.text)
            guard t.count >= 2, t.count <= 40, l.rect.width > 0, l.rect.height > 0, seen.insert(t).inserted else { continue }
            out.append(TextBox(text: t, rect: l.rect))
        }
        return out
    }

    /// How many of the app's labels the screen shows where `v` puts them.
    static func textScore(labels: [TextBox], ocr: [TextBox], viewport v: AppViewport) -> Int {
        let boxes = ocr.map { TextBox(text: normalized($0.text), rect: $0.rect) }
        var score = 0
        for l in usableLabels(labels) {
            let m = v.toScreen(l.rect)
            let spot = m.insetBy(dx: -max(6, m.width * 0.1), dy: -max(6, m.height * 0.1))
            if boxes.contains(where: { sameText(l.text, $0.text) && spot.contains(CGPoint(x: $0.rect.midX, y: $0.rect.midY)) }) {
                score += 1
            }
        }
        return score
    }

    /// The mapping read straight off the text: labels whose text appears once
    /// in the tree and once on screen pair up, and each axis is fitted on its
    /// own (no shape assumed). nil without enough consistent pairs.
    static func fit(labels: [TextBox], ocr: [TextBox], appSize: CGSize) -> AppViewport? {
        var counts: [String: Int] = [:]
        for b in ocr { counts[normalized(b.text), default: 0] += 1 }
        var pairs: [(app: CGPoint, screen: CGPoint)] = []
        for l in usableLabels(labels) where counts[l.text] == 1 {
            guard let b = ocr.first(where: { normalized($0.text) == l.text }) else { continue }
            pairs.append((CGPoint(x: l.rect.midX, y: l.rect.midY), CGPoint(x: b.rect.midX, y: b.rect.midY)))
        }
        func line(_ xs: [Double], _ ys: [Double]) -> (a: Double, b: Double)? {
            let n = Double(xs.count)
            let mx = xs.reduce(0, +) / n, my = ys.reduce(0, +) / n
            var sxx = 0.0, sxy = 0.0
            for (x, y) in zip(xs, ys) { sxx += (x - mx) * (x - mx); sxy += (x - mx) * (y - my) }
            guard sxx > 1 else { return nil }
            let b = sxy / sxx
            return (my - b * mx, b)
        }
        // Drop the worst pair while any is off by more than 8pt.
        while pairs.count >= 3 {
            guard let fx = line(pairs.map { Double($0.app.x) }, pairs.map { Double($0.screen.x) }),
                  let fy = line(pairs.map { Double($0.app.y) }, pairs.map { Double($0.screen.y) }) else { return nil }
            let errs = pairs.map { p -> Double in
                max(abs(fx.a + fx.b * Double(p.app.x) - Double(p.screen.x)), abs(fy.a + fy.b * Double(p.app.y) - Double(p.screen.y)))
            }
            let worst = errs.indices.max { errs[$0] < errs[$1] }!
            if errs[worst] > 8 { pairs.remove(at: worst); continue }
            guard pairs.count >= 3, scaleRange.contains(fx.b), scaleRange.contains(fy.b) else { return nil }
            let rect = CGRect(x: fx.a, y: fy.a, width: Double(appSize.width) * fx.b, height: Double(appSize.height) * fy.b)
            return AppViewport(appSize: appSize, screenRect: rect)
        }
        return nil
    }

    // MARK: - Decision

    /// The whole decision. Candidates come from SpringBoard's tree and the
    /// screenshot; each is checked for size, then by content: the app's labels
    /// must show up on screen (OCR) where that window would put them. Shape is
    /// not used — split view scales the axes unequally. With no candidate
    /// confirmed, the mapping is fitted from the text alone. Anything less
    /// certain is unresolved: a wrong window sends taps into the other app.
    static func resolve(root: CGRect, screen: CGSize, appName: String?,
                        springboard: [PaneCandidate], screenshotPanes: [CGRect]?, exclude: [CGRect] = [],
                        content: () -> (labels: [TextBox], ocr: [TextBox])?) -> PlacementResolution {
        if let p = classify(root: root, screen: screen) { return PlacementResolution(placement: p, report: []) }
        let size = root.size
        var report: [String] = []
        func placement(_ v: AppViewport, _ source: String) -> AppPlacement {
            let r = v.screenRect
            // A left pane drawn at its own size: its frames already are screen points.
            if abs(r.minX) <= slack, abs(r.minY) <= slack, abs(v.scaleX - 1) < 0.01, abs(v.scaleY - 1) < 0.01 {
                return .screenSpace(CGRect(origin: .zero, size: size))
            }
            return .mapped(v, source: source)
        }

        var all = springboard
        all += (screenshotPanes ?? []).map { PaneCandidate(rect: $0, label: "", source: "screenshot") }
        var fits: [PaneCandidate] = []
        for c in all {
            let tag = "\(c.source) \(describe(c.rect))" + (c.label.isEmpty ? "" : " '\(c.label)'")
            if let why = implausible(c.rect, appSize: size, screen: screen, exclude: exclude) {
                report.append("✗ \(tag): \(why)")
            } else if fits.contains(where: { near($0.rect, c.rect) }) {
                report.append("· \(tag): duplicate")
            } else {
                fits.append(c)
            }
        }
        if screenshotPanes == nil { report.append("screenshot: not taken") }

        // A SpringBoard window carrying the app's own name needs no reading.
        if let name = appName?.trimmingCharacters(in: .whitespaces), !name.isEmpty {
            let named = fits.filter { $0.source == "springboard" && !$0.label.isEmpty
                && ($0.label.contains(name) || name.contains($0.label)) }
            if named.count == 1 {
                let v = AppViewport(appSize: size, screenRect: named[0].rect)
                report.append("✓ springboard \(describe(named[0].rect)): named '\(named[0].label)'")
                return PlacementResolution(placement: placement(v, "springboard"), report: report)
            }
        }

        guard let text = content() else {
            for c in fits { report.append("? \(c.source) \(describe(c.rect)): content not checked") }
            report.append("no content check (screen not read)")
            return PlacementResolution(placement: .unresolved("the window could not be confirmed: screen not read"), report: report)
        }
        let labels = usableLabels(text.labels)
        report.append("content: \(labels.count) app labels, \(text.ocr.count) OCR boxes")

        var scored: [(c: PaneCandidate, v: AppViewport, score: Int)] = []
        for c in fits {
            let v = AppViewport(appSize: size, screenRect: c.rect)
            let score = textScore(labels: labels, ocr: text.ocr, viewport: v)
            scored.append((c, v, score))
            report.append(String(format: "  %@ %@: scale x %.3f y %.3f, %d labels in place",
                                 c.source, describe(c.rect), v.scaleX, v.scaleY, score))
        }
        scored.sort { $0.score > $1.score }
        if let best = scored.first, best.score >= minTextMatches {
            // Variants of the same window (trimmed or not) agree; only a
            // different window can make the choice ambiguous.
            let second = scored.dropFirst().filter { overlap($0.c.rect, best.c.rect) < 0.7 }.map(\.score).max() ?? 0
            if best.score >= second * 2, best.score > second {
                report.append("✓ \(best.c.source) \(describe(best.c.rect)) (\(best.score) vs \(second))")
                return PlacementResolution(placement: placement(best.v, best.c.source), report: report)
            }
            report.append("✗ windows too close: \(best.score) vs \(second)")
        }

        if let v = fit(labels: labels, ocr: text.ocr, appSize: size) {
            let score = textScore(labels: labels, ocr: text.ocr, viewport: v)
            let tag = String(format: "text fit %@: scale x %.3f y %.3f, %d labels in place",
                             describe(v.screenRect), v.scaleX, v.scaleY, score)
            if score >= minTextMatches + 1, implausible(v.screenRect, appSize: size, screen: screen, exclude: []) == nil {
                report.append("✓ " + tag)
                return PlacementResolution(placement: placement(v, "text_fit"), report: report)
            }
            report.append("✗ " + tag)
        } else {
            report.append("✗ text fit: too few consistent label pairs")
        }
        let why = fits.isEmpty
            ? "no window-sized candidate (\(all.count) checked) and the text fit failed"
            : "no window showed the app's labels in place (\(fits.count) checked) and the text fit failed"
        return PlacementResolution(placement: .unresolved(why), report: report)
    }

    // MARK: - Screenshot

    /// Panes in a one-luma-byte-per-point screenshot: the busy rectangles left
    /// once the dark divider and letterbox bars are cut away. A column or row
    /// counts as a bar when nearly all of it is near-black.
    ///
    /// A dark-mode app can have black margins of its own, which shrink its
    /// pane here, or vanish into the bars entirely; the content check then
    /// rejects the rectangle rather than mapping taps onto it.
    static func panes(luma: [UInt8], width: Int, height: Int) -> [CGRect] {
        var out = darkPanes(luma: luma, width: width, height: height)
        for r in dividerPanes(luma: luma, width: width, height: height) where !out.contains(where: { near($0, r) }) {
            out.append(r)
        }
        return out
    }

    /// Panes either side of a divider of any colour: a narrow run of columns,
    /// in the middle of the screen, that are one flat colour from top to
    /// bottom. Each side is offered as is and with edge bars in the divider's
    /// colour (the letterbox) trimmed; the content check picks. Only that
    /// colour is trimmed: an app's own blank rows are part of its window.
    static func dividerPanes(luma: [UInt8], width: Int, height: Int, flat: Int = 6) -> [CGRect] {
        guard width > 0, height > 0, luma.count >= width * height else { return [] }
        let y0 = height / 10, y1 = height - height / 10
        func flatColumn(_ x: Int, _ ya: Int, _ yb: Int) -> Bool {
            var lo = UInt8.max, hi = UInt8.min
            for y in ya..<yb { let v = luma[y * width + x]; lo = min(lo, v); hi = max(hi, v) }
            return Int(hi) - Int(lo) <= flat
        }
        func flatRow(_ y: Int, _ xa: Int, _ xb: Int) -> Bool {
            var lo = UInt8.max, hi = UInt8.min
            for x in xa..<xb { let v = luma[y * width + x]; lo = min(lo, v); hi = max(hi, v) }
            return Int(hi) - Int(lo) <= flat
        }
        func isBackground(_ v: UInt8, _ bg: UInt8) -> Bool { abs(Int(v) - Int(bg)) <= flat }
        var dividers: [Range<Int>] = []
        var start: Int?
        for x in (width * 15 / 100)...(width * 85 / 100) {
            let isFlat = x < width * 85 / 100 && flatColumn(x, y0, y1)
            if isFlat, start == nil { start = x }
            if !isFlat, let st = start {
                if x - st <= 24 { dividers.append(st..<x) }
                start = nil
            }
        }
        var out: [CGRect] = []
        func offer(_ xa: Int, _ xb: Int, bg: UInt8) {
            guard xb - xa >= width / 5 else { return }
            var a = xa, b = xb
            while a < b, flatColumn(a, y0, y1), isBackground(luma[height / 2 * width + a], bg) { a += 1 }
            while b > a, flatColumn(b - 1, y0, y1), isBackground(luma[height / 2 * width + b - 1], bg) { b -= 1 }
            guard b - a >= width / 5 else { return }
            var top = 0, bottom = height
            while top < bottom, flatRow(top, a, b), isBackground(luma[top * width + a], bg) { top += 1 }
            while bottom > top, flatRow(bottom - 1, a, b), isBackground(luma[(bottom - 1) * width + a], bg) { bottom -= 1 }
            for r in [CGRect(x: a, y: 0, width: b - a, height: height),
                      CGRect(x: a, y: top, width: b - a, height: bottom - top)]
                where r.height >= CGFloat(height) / 5 && !out.contains(where: { near($0, r) }) {
                out.append(r)
            }
        }
        for d in dividers {
            // The divider's colour is what most of the run shows; flat edge
            // columns of another colour (a 1pt app border) belong to the apps.
            let mid = height / 2 * width
            let values = d.map { luma[mid + $0] }.sorted()
            let bg = values[values.count / 2]
            guard let lo = d.first(where: { isBackground(luma[mid + $0], bg) }),
                  let hi = d.last(where: { isBackground(luma[mid + $0], bg) }) else { continue }
            offer(0, lo, bg: bg)
            offer(hi + 1, width, bg: bg)
        }
        return out
    }

    static func darkPanes(luma: [UInt8], width: Int, height: Int,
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
