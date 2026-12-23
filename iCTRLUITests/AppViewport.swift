import CoreGraphics
import Foundation

/// A coordinate as an Int for text and keys, without trapping: accessibility
/// frames can be infinite or null (an origin of ±8.98e307 or NaN), and
/// `Int(_:)` traps on anything outside Int's range. Those become 0.
@inline(__always)
func clampedInt<T: BinaryFloatingPoint>(_ v: T) -> Int {
    guard v.isFinite, abs(v) < 1e12 else { return 0 }
    return Int(v)
}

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
    /// Element type from the tree ("StaticText", "Button"…); empty for OCR.
    var type: String = ""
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

    /// The app windows SpringBoard says are up on a foldable, by bundle id,
    /// in upright screen points: its switcher window holds one
    /// `card:<bundle>:sceneID:…` per app. Their frames are in that window's
    /// own grid, the panel's portrait one, so they are turned like touches.
    /// Cards that don't stand the full screen height (the app switcher, an
    /// animation) are not windows in place and are left out.
    static func cards(inTree body: String, screen: CGSize, turn: TouchRotation) -> [(bundle: String, rect: CGRect)] {
        func rect(_ line: Substring) -> CGRect? {
            guard let r = line.range(of: "{{", options: .backwards) else { return nil }
            let v = line[r.lowerBound...].split(whereSeparator: { !"-0123456789.".contains($0) }).compactMap { Double($0) }
            return v.count >= 4 ? CGRect(x: v[0], y: v[1], width: v[2], height: v[3]) : nil
        }
        var grid = CGSize.zero
        var out: [(bundle: String, rect: CGRect)] = []
        for line in body.split(separator: "\n") {
            if line.drop(while: { $0 == " " }).hasPrefix("Window,") { grid = rect(line)?.size ?? .zero; continue }
            guard let c = line.range(of: "id: 'card:"), let f = rect(line) else { continue }
            let bundle = String(line[c.upperBound...].prefix { $0 != ":" && $0 != "'" })
            var r = f
            if abs(grid.width - screen.width) > slack || abs(grid.height - screen.height) > slack {
                guard abs(grid.width - screen.height) <= slack, abs(grid.height - screen.width) <= slack,
                      turn == .cw || turn == .ccw else { continue }
                let a = TouchSpace.toUpright(CGPoint(x: f.minX, y: f.minY), rotation: turn, screen: screen)
                let b = TouchSpace.toUpright(CGPoint(x: f.maxX, y: f.maxY), rotation: turn, screen: screen)
                r = CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
            }
            guard !bundle.isEmpty, abs(r.minY) <= slack, abs(r.height - screen.height) <= slack,
                  r.minX >= -slack, r.maxX <= screen.width + slack, r.width >= screen.width * 0.2 else { continue }
            out.append((bundle, r))
        }
        return out
    }

    /// Where an app of `root` size is drawn in its card. An app at least as
    /// big as the card is drawn 1:1 from the card's corner (its root can keep
    /// the whole panel's size while its window is the card's). nil when it is
    /// smaller: letterboxed or scaled, which only its content can tell.
    static func placement(inCard card: CGRect, root: CGRect, screen: CGSize) -> AppPlacement? {
        if card.width >= screen.width - slack { return .fullScreen }
        guard root.width >= card.width - slack, root.height >= card.height - slack else { return nil }
        return .mapped(AppViewport(appSize: card.size, screenRect: card), source: "springboard_card")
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
        "\(clampedInt(r.minX.rounded())),\(clampedInt(r.minY.rounded())) \(clampedInt(r.width.rounded()))x\(clampedInt(r.height.rounded()))"
    }

    // MARK: - Content check

    /// Letters and digits only, lowercased: OCR drops or invents spaces,
    /// slashes and emoji, so they are no evidence either way.
    static func normalized(_ s: String) -> String {
        String(s.lowercased().filter { $0.isLetter || $0.isNumber })
    }

    static func levenshtein(_ a: [Character], _ b: [Character]) -> Int {
        if a.isEmpty { return b.count }
        if b.isEmpty { return a.count }
        var prev = Array(0...b.count)
        var cur = [Int](repeating: 0, count: b.count + 1)
        for i in 1...a.count {
            cur[0] = i
            for j in 1...b.count {
                cur[j] = min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1))
            }
            swap(&prev, &cur)
        }
        return prev[b.count]
    }

    /// Similarity a match must reach: two characters must be exact (a single
    /// error in two is chance), longer text tolerates OCR misreads.
    static func required(_ n: Int) -> Double { n <= 2 ? 1 : (n == 3 ? 0.66 : 0.6) }

    /// Whether an OCR string reads as this label (both normalized).
    static func sameText(_ label: String, _ ocr: String) -> Bool {
        locate(label, in: TextBox(text: ocr, rect: CGRect(x: 0, y: 0, width: 10, height: 10)), normalizedBox: true) != nil
    }

    /// Where `label` (normalized) reads in an OCR box, and how well: the whole
    /// box, the slice of a longer line holding it (a row of icons often comes
    /// back as one line), or the box when OCR cut the label short.
    static func locate(_ label: String, in box: TextBox, normalizedBox: Bool = false)
        -> (rect: CGRect, similarity: Double)? {
        let l = Array(label)
        let o = Array(normalizedBox ? box.text : normalized(box.text))
        guard l.count >= 2, !o.isEmpty else { return nil }
        if l == o { return (box.rect, 1) }
        func sim(_ a: ArraySlice<Character>, _ b: [Character]) -> Double {
            1 - Double(levenshtein(Array(a), b)) / Double(max(a.count, b.count))
        }
        if o.count > l.count {
            var best = 0.0, at = 0
            for i in 0...(o.count - l.count) {
                let v = sim(o[i..<(i + l.count)], l)
                if v > best { best = v; at = i }
            }
            guard best >= required(l.count) else { return nil }
            let r = box.rect
            let slice = CGRect(x: r.minX + r.width * CGFloat(at) / CGFloat(o.count), y: r.minY,
                               width: r.width * CGFloat(l.count) / CGFloat(o.count), height: r.height)
            return (slice, best * 0.95)
        }
        // OCR shorter than the label: it read part of it.
        guard o.count >= 3 else { return nil }
        var best = 0.0
        for i in 0...(l.count - o.count) { best = max(best, sim(l[i..<(i + o.count)], o)) }
        return best >= required(o.count) ? (box.rect, best * 0.8) : nil
    }

    /// Element types whose label is text drawn on screen.
    static let textTypes: Set<String> = ["StaticText", "Button", "Link", "Cell", "TextField", "SearchField", ""]

    /// The labels worth matching: text-bearing types, distinct, 2–40 characters.
    static func usableLabels(_ labels: [TextBox]) -> [TextBox] {
        var seen = Set<String>()
        var out: [TextBox] = []
        for l in labels where textTypes.contains(l.type) {
            let t = normalized(l.text)
            guard t.count >= 2, t.count <= 40, l.rect.width > 0, l.rect.height > 0, seen.insert(t).inserted else { continue }
            out.append(TextBox(text: t, rect: l.rect, type: l.type))
        }
        return out
    }

    /// The spot a mapped label may be read in: its rect plus a margin, since
    /// OCR boxes hug glyphs and a label's frame can be wider than its text.
    static func spot(_ m: CGRect) -> CGRect {
        m.insetBy(dx: -max(6, m.width * 0.1), dy: -max(6, m.height * 0.25))
    }

    /// How many of the app's labels the screen shows where `v` puts them.
    static func textScore(labels: [TextBox], ocr: [TextBox], viewport v: AppViewport) -> Int {
        textEvidence(labels: labels, ocr: ocr, viewport: v).score
    }

    /// The labels found in place, and their mean distance from where `v`
    /// expects them — the tie-break between variants of one window.
    static func textEvidence(labels: [TextBox], ocr: [TextBox], viewport v: AppViewport) -> (score: Int, meanError: Double) {
        var score = 0
        var err = 0.0
        for l in usableLabels(labels) {
            let m = v.toScreen(l.rect)
            let area = spot(m)
            var best = Double.infinity
            for b in ocr {
                guard let r = locate(l.text, in: b)?.rect, area.contains(CGPoint(x: r.midX, y: r.midY)) else { continue }
                best = min(best, hypot(Double(r.midX - m.midX), Double(r.midY - m.midY)))
            }
            if best.isFinite { score += 1; err += best }
        }
        return (score, score > 0 ? err / Double(score) : .infinity)
    }

    /// One label read somewhere on screen.
    struct TextPair {
        var label: Int
        var app: CGRect
        var screen: CGPoint
        var similarity: Double
    }

    static func pairs(_ labels: [TextBox], _ ocr: [TextBox]) -> [TextPair] {
        var out: [TextPair] = []
        for (i, l) in labels.enumerated() {
            for b in ocr {
                guard let m = locate(l.text, in: b) else { continue }
                out.append(TextPair(label: i, app: l.rect, screen: CGPoint(x: m.rect.midX, y: m.rect.midY), similarity: m.similarity))
            }
        }
        return out
    }

    /// The mapping read straight off the text, robustly: every two labels in
    /// different rows and columns, read on screen, propose an x and a y
    /// mapping; the one that puts the most distinct labels where OCR read
    /// them wins (RANSAC), then is refitted by least squares on those.
    /// No shape is assumed. `accept` can demand more of the inliers.
    static func fit(labels raw: [TextBox], ocr: [TextBox], appSize: CGSize, minInliers: Int = 4,
                    accept: ([TextPair]) -> Bool = { _ in true }) -> (viewport: AppViewport, inliers: Int)? {
        let labels = usableLabels(raw)
        var cand = pairs(labels, ocr)
        // Keep the work bounded: the best few readings per label, 160 in all.
        cand.sort { $0.similarity > $1.similarity }
        var perLabel: [Int: Int] = [:]
        cand = cand.filter { p in perLabel[p.label, default: 0] += 1; return perLabel[p.label]! <= 3 }
        if cand.count > 160 { cand = Array(cand.prefix(160)) }
        guard Set(cand.map(\.label)).count >= minInliers else { return nil }

        func inliers(sx: Double, ox: Double, sy: Double, oy: Double) -> [TextPair] {
            var best: [Int: TextPair] = [:]
            var bestErr: [Int: Double] = [:]
            for p in cand {
                let m = CGRect(x: ox + Double(p.app.minX) * sx, y: oy + Double(p.app.minY) * sy,
                               width: Double(p.app.width) * sx, height: Double(p.app.height) * sy)
                guard spot(m).contains(p.screen) else { continue }
                let e = hypot(Double(m.midX - p.screen.x), Double(m.midY - p.screen.y))
                if e < bestErr[p.label] ?? .infinity { bestErr[p.label] = e; best[p.label] = p }
            }
            return Array(best.values)
        }
        var bestSet: [TextPair] = []
        for i in 0..<cand.count {
            for j in (i + 1)..<cand.count {
                let a = cand[i], b = cand[j]
                guard a.label != b.label else { continue }
                let dxa = Double(a.app.midX - b.app.midX), dya = Double(a.app.midY - b.app.midY)
                guard abs(dxa) >= 20, abs(dya) >= 15 else { continue }
                let sx = Double(a.screen.x - b.screen.x) / dxa, sy = Double(a.screen.y - b.screen.y) / dya
                guard scaleRange.contains(sx), scaleRange.contains(sy) else { continue }
                let ox = Double(a.screen.x) - sx * Double(a.app.midX), oy = Double(a.screen.y) - sy * Double(a.app.midY)
                let set = inliers(sx: sx, ox: ox, sy: sy, oy: oy)
                if set.count > bestSet.count { bestSet = set }
            }
        }
        guard bestSet.count >= minInliers, accept(bestSet) else { return nil }
        func line(_ xs: [Double], _ ys: [Double]) -> (a: Double, b: Double)? {
            let n = Double(xs.count)
            let mx = xs.reduce(0, +) / n, my = ys.reduce(0, +) / n
            var sxx = 0.0, sxy = 0.0
            for (x, y) in zip(xs, ys) { sxx += (x - mx) * (x - mx); sxy += (x - mx) * (y - my) }
            guard sxx > 1 else { return nil }
            return (my - sxy / sxx * mx, sxy / sxx)
        }
        guard let fx = line(bestSet.map { Double($0.app.midX) }, bestSet.map { Double($0.screen.x) }),
              let fy = line(bestSet.map { Double($0.app.midY) }, bestSet.map { Double($0.screen.y) }),
              scaleRange.contains(fx.b), scaleRange.contains(fy.b) else { return nil }
        let rect = CGRect(x: fx.a, y: fy.a, width: Double(appSize.width) * fx.b, height: Double(appSize.height) * fy.b)
        return (AppViewport(appSize: appSize, screenRect: rect), bestSet.count)
    }

    /// The fit from structural anchors only: the header (top 20% of the app)
    /// and the bottom bar (lowest 15%, where tab bars sit in a tidy row).
    /// Fewer labels, but ones apps rarely move, and both ends pin the y scale.
    static func anchorFit(labels: [TextBox], ocr: [TextBox], appSize: CGSize) -> (viewport: AppViewport, inliers: Int)? {
        let h = Double(appSize.height)
        func top(_ r: CGRect) -> Bool { Double(r.midY) < h * 0.2 }
        func bottom(_ r: CGRect) -> Bool { Double(r.midY) > h * 0.85 }
        let anchors = usableLabels(labels).filter { top($0.rect) || bottom($0.rect) }
        return fit(labels: anchors, ocr: ocr, appSize: appSize, minInliers: 3) { set in
            set.contains { top($0.app) } && set.filter { bottom($0.app) }.count >= 2
        }
    }

    /// One line per label: where the mapping expects it, the closest OCR
    /// reading of it, and how far apart — why a window was or wasn't confirmed.
    static func pairingReport(labels raw: [TextBox], ocr: [TextBox], viewport v: AppViewport?, limit: Int = 14) -> [String] {
        let labels = usableLabels(raw).sorted { $0.rect.midY < $1.rect.midY }
        var out: [String] = []
        for l in labels.prefix(limit) {
            let readings = ocr.compactMap { b in locate(l.text, in: b).map { (b, $0) } }
            var line = "'\(l.text)' app \(describe(l.rect))"
            guard let v = v else {
                line += readings.isEmpty ? " — no OCR text like it"
                    : " — read as " + readings.prefix(2).map { "'\($0.0.text)' at \(describe($0.1.rect))" }.joined(separator: ", ")
                out.append(line); continue
            }
            let m = v.toScreen(l.rect)
            line += " → expected \(describe(m))"
            guard let best = readings.min(by: {
                hypot(Double($0.1.rect.midX - m.midX), Double($0.1.rect.midY - m.midY))
                    < hypot(Double($1.1.rect.midX - m.midX), Double($1.1.rect.midY - m.midY))
            }) else { out.append(line + ": ✗ no OCR text like it"); continue }
            let d = hypot(Double(best.1.rect.midX - m.midX), Double(best.1.rect.midY - m.midY))
            let ok = spot(m).contains(CGPoint(x: best.1.rect.midX, y: best.1.rect.midY))
            out.append(line + String(format: ": %@ nearest '%@' at %@, %.0fpt off (similarity %.2f)", ok ? "✓" : "✗",
                                     best.0.text, describe(best.1.rect), d, best.1.similarity))
        }
        if labels.count > limit { out.append("… \(labels.count - limit) more labels") }
        return out
    }

    // MARK: - Decision

    /// The whole decision. Candidates come from SpringBoard's tree and the
    /// screenshot; each is checked for size, then by content: the app's labels
    /// must show up on screen (OCR) where that window would put them. Shape is
    /// not used — split view scales the axes unequally. With no candidate
    /// confirmed, the mapping is fitted from the text alone (all labels, then
    /// header and bottom-bar anchors only). Anything less certain is
    /// unresolved, with each step's outcome in the reason: a wrong window
    /// sends taps into the other app.
    static func resolve(root: CGRect, screen: CGSize, appName: String?,
                        springboard: [PaneCandidate], screenshotPanes: [CGRect]?, exclude: [CGRect] = [],
                        content: () -> (labels: [TextBox], ocr: [TextBox])?) -> PlacementResolution {
        if let p = classify(root: root, screen: screen) { return PlacementResolution(placement: p, report: []) }
        let size = root.size
        var report: [String] = []
        var steps: [String] = []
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
        let sbFits = fits.filter { $0.source == "springboard" }.count
        steps.append("springboard: \(springboard.count) pane-sized, \(sbFits) plausible")
        steps.append(screenshotPanes == nil ? "screenshot: not taken"
                     : "screenshot: \(screenshotPanes!.count) panes, \(fits.count - sbFits) plausible")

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
            steps.append("content: screen not read")
            return PlacementResolution(placement: .unresolved(steps.joined(separator: "; ")), report: report)
        }
        let labels = usableLabels(text.labels)
        let readable = Set(pairs(labels, text.ocr).map(\.label)).count
        report.append("content: \(labels.count) app labels, \(text.ocr.count) OCR boxes, \(readable) labels read somewhere")
        steps.append("content: \(labels.count) labels, \(text.ocr.count) OCR boxes, \(readable) read")

        var scored: [(c: PaneCandidate, v: AppViewport, score: Int, error: Double)] = []
        for c in fits {
            let v = AppViewport(appSize: size, screenRect: c.rect)
            let e = textEvidence(labels: labels, ocr: text.ocr, viewport: v)
            scored.append((c, v, e.score, e.meanError))
            report.append(String(format: "  %@ %@: scale x %.3f y %.3f, %d labels in place, mean %.1fpt off",
                                 c.source, describe(c.rect), v.scaleX, v.scaleY, e.score, e.meanError))
        }
        scored.sort { $0.score != $1.score ? $0.score > $1.score : $0.error < $1.error }
        var pane: (c: PaneCandidate, v: AppViewport, score: Int, error: Double)?
        if let best = scored.first, best.score >= minTextMatches {
            // Variants of the same window (trimmed or not) agree; only a
            // different window can make the choice ambiguous.
            let second = scored.dropFirst().filter { overlap($0.c.rect, best.c.rect) < 0.7 }.map(\.score).max() ?? 0
            if best.score >= second * 2, best.score > second {
                pane = best
                report.append("· best window \(best.c.source) \(describe(best.c.rect)) (\(best.score) vs \(second))")
                steps.append("panes: \(best.c.source) \(describe(best.c.rect)) with \(best.score) labels")
            } else {
                report.append("✗ windows too close: \(best.score) vs \(second)")
                steps.append("panes: too close (\(best.score) vs \(second))")
            }
        } else {
            steps.append("panes: best \(scored.first?.score ?? 0) labels in place (need \(minTextMatches))")
        }

        // The mapping fitted from the text: it checks the window (a pane's
        // edges can include a bar the app doesn't draw in) and replaces it
        // when it puts more labels in place.
        var fitted: (v: AppViewport, source: String, score: Int, error: Double)?
        for (name, attempt) in [("text fit", fit(labels: labels, ocr: text.ocr, appSize: size)),
                                ("anchor fit", anchorFit(labels: labels, ocr: text.ocr, appSize: size))] {
            guard let (v, inliers) = attempt else {
                report.append("✗ \(name): too few consistent label pairs")
                steps.append("\(name): too few consistent pairs")
                continue
            }
            let e = textEvidence(labels: labels, ocr: text.ocr, viewport: v)
            let tag = String(format: "%@ %@: scale x %.3f y %.3f, %d labels agree, %d in place, mean %.1fpt off", name,
                             describe(v.screenRect), v.scaleX, v.scaleY, inliers, e.score, e.meanError)
            if let why = implausible(v.screenRect.intersection(CGRect(origin: .zero, size: screen)), appSize: size,
                                     screen: screen, exclude: []) {
                report.append("✗ \(tag): \(why)")
                steps.append("\(name): \(why)")
                continue
            }
            report.append("· " + tag)
            steps.append(String(format: "%@: %d labels agree", name, inliers))
            fitted = (v, name == "text fit" ? "text_fit" : "anchor_fit", e.score, e.meanError)
            break
        }

        var chosen: (v: AppViewport, source: String)?
        switch (pane, fitted) {
        case let (p?, f?):
            if overlap(p.c.rect, f.v.screenRect) >= 0.5 {
                // Same window: keep whichever puts more labels in place, then closer.
                let fitWins = f.score > p.score || (f.score == p.score && f.error < p.error)
                chosen = fitWins ? (f.v, p.c.source + "+" + f.source) : (p.v, p.c.source)
            } else if p.score >= f.score * 2 {
                chosen = (p.v, p.c.source)
            } else if f.score >= p.score * 2 {
                chosen = (f.v, f.source)
            } else {
                report.append("✗ window \(describe(p.c.rect)) and \(f.source) \(describe(f.v.screenRect)) disagree "
                              + "(\(p.score) vs \(f.score) labels)")
                steps.append("window and text fit disagree")
            }
        case let (p?, nil):
            chosen = (p.v, p.c.source)
        case let (nil, f?):
            if f.score >= minTextMatches + 1 { chosen = (f.v, f.source) }
            else { steps.append("text fit: only \(f.score) labels in place") }
        case (nil, nil):
            break
        }
        if let c = chosen {
            report.append(String(format: "✓ %@ %@: scale x %.3f y %.3f", c.source, describe(c.v.screenRect),
                                 c.v.scaleX, c.v.scaleY))
            report += pairingReport(labels: labels, ocr: text.ocr, viewport: c.v, limit: 8).map { "    " + $0 }
            return PlacementResolution(placement: placement(c.v, c.source), report: report)
        }
        // Nothing held: say, label by label, what the best guess expected.
        let guess = fitted?.v ?? scored.first?.v
        report.append("labels vs OCR" + (guess.map { " under \(describe($0.screenRect))" } ?? "") + ":")
        report += pairingReport(labels: labels, ocr: text.ocr, viewport: guess).map { "    " + $0 }
        return PlacementResolution(placement: .unresolved(steps.joined(separator: "; ")), report: report)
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
