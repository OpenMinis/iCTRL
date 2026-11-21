import CoreGraphics
import Foundation

var failures = 0
var checks = 0

func expect(_ condition: @autoclosure () -> Bool, _ name: String) {
    checks += 1
    if !condition() {
        failures += 1
        print("FAIL: \(name)")
    }
}

func close(_ a: CGFloat, _ b: CGFloat, _ eps: CGFloat = 0.01) -> Bool { abs(a - b) <= eps }
func close(_ a: CGRect, _ b: CGRect, _ eps: CGFloat = 0.01) -> Bool {
    close(a.minX, b.minX, eps) && close(a.minY, b.minY, eps) && close(a.width, b.width, eps) && close(a.height, b.height, eps)
}

// iPhone Duo inner screen in split view, as reported: 466x678, Ctrip's root
// {{0,0},{375,667}} drawn scaled in the right pane.
let duo = CGSize(width: 466, height: 678)
let ctripRoot = CGRect(x: 0, y: 0, width: 375, height: 667)
let ctripPane = CGRect(x: 237, y: 100, width: 183, height: 325.5)   // 375:667 at scale 0.488

// MARK: viewport arithmetic

let v = AppViewport(appSize: ctripRoot.size, screenRect: ctripPane)
expect(close(CGFloat(v.scaleX), 0.488), "scale x")
expect(close(CGFloat(v.scaleY), 0.488, 0.001), "scale y")
expect(close(v.toScreen(CGPoint(x: 0, y: 0)).x, 237) && close(v.toScreen(CGPoint(x: 0, y: 0)).y, 100), "origin maps to pane origin")
let ticket = CGRect(x: 154, y: 69, width: 68, height: 60)            // 机票 in app points
let ticketOnScreen = v.toScreen(ticket)
expect(ctripPane.contains(CGPoint(x: ticketOnScreen.midX, y: ticketOnScreen.midY)), "button centre lands in the pane")
expect(close(ticketOnScreen.midX, 237 + 188 * 0.488), "button centre x")
let back = v.toApp(v.toScreen(CGPoint(x: 336, y: 608)))
expect(close(back.x, 336, 0.001) && close(back.y, 608, 0.001), "toApp inverts toScreen")
expect(v.toScreen(CGRect.null).isNull, "null rect stays null")

// MARK: classify

expect(AppViewportResolver.classify(root: CGRect(origin: .zero, size: duo), screen: duo) == .fullScreen, "full screen")
expect(AppViewportResolver.classify(root: CGRect(x: 0, y: 0, width: 465, height: 677), screen: duo) == .fullScreen,
       "rounding slack still full screen")
expect(AppViewportResolver.classify(root: CGRect(x: 507, y: 0, width: 517, height: 1366), screen: CGSize(width: 1024, height: 1366))
       == .screenSpace(CGRect(x: 507, y: 0, width: 517, height: 1366)), "iPad right pane already in screen space")
expect(AppViewportResolver.classify(root: ctripRoot, screen: duo) == nil, "app-local root needs a window")
expect(AppViewportResolver.classify(root: ctripRoot, screen: .zero) == .fullScreen, "unknown screen: leave frames alone")

// MARK: SpringBoard candidates

let tree = """
Application, label: 'SpringBoard', {{0, 0}, {466, 678}}
  Window, {{0, 0}, {466, 678}}
    Other, label: 'Minis', {{0, 0}, {229, 678}}
    Other, label: '携程旅行', {{237, 100}, {183, 326}}
    Button, label: '分隔条', {{229, 300}, {8, 60}}
    StaticText, label: '10:24', {{20, 4}, {50, 20}}
"""
let cands = AppViewportResolver.candidates(inTree: tree, screen: duo)
expect(cands.count == 2, "two window-sized nodes (got \(cands.count))")
expect(cands.contains { $0.label == "携程旅行" }, "label kept")

switch AppViewportResolver.choose(appSize: ctripRoot.size, appName: "携程旅行", among: cands) {
case .success(let r): expect(close(r, CGRect(x: 237, y: 100, width: 183, height: 326)), "picks the pane with Ctrip's shape")
case .failure(let e): expect(false, "choose failed: \(e)")
}

// Two panes of the same shape: the name settles it, else refuse.
let twins = [PaneCandidate(rect: CGRect(x: 0, y: 100, width: 183, height: 326), label: "Minis"),
             PaneCandidate(rect: CGRect(x: 237, y: 100, width: 183, height: 326), label: "携程旅行")]
switch AppViewportResolver.choose(appSize: ctripRoot.size, appName: "携程旅行", among: twins) {
case .success(let r): expect(close(r.minX, 237), "name picks the right twin")
case .failure: expect(false, "name should disambiguate")
}
expect(AppViewportResolver.choose(appSize: ctripRoot.size, appName: nil, among: twins) == .failure(.ambiguous(2)),
       "same-shaped panes without a name: refuse")
expect(AppViewportResolver.choose(appSize: ctripRoot.size, appName: "Other", among: twins) == .failure(.ambiguous(2)),
       "name matching neither: still ambiguous")
expect(AppViewportResolver.choose(appSize: ctripRoot.size, appName: nil,
                                  among: [PaneCandidate(rect: CGRect(x: 0, y: 0, width: 229, height: 678), label: "")])
       == .failure(.noMatch(1)), "wrong shape rejected")
expect(AppViewportResolver.choose(appSize: ctripRoot.size, appName: nil,
                                  among: [PaneCandidate(rect: CGRect(x: 0, y: 0, width: 60, height: 107), label: "")])
       == .failure(.noMatch(1)), "a sliver is not a window")
expect(AppViewportResolver.choose(appSize: ctripRoot.size, appName: nil,
                                  among: twins + [PaneCandidate(rect: CGRect(x: 238, y: 101, width: 183, height: 326), label: "")])
       == .failure(.ambiguous(2)), "near-duplicates count once")

// MARK: resolve

var shotCalls = 0
let viaTree = AppViewportResolver.resolve(root: ctripRoot, screen: duo, appName: "携程旅行", springboard: cands) {
    shotCalls += 1; return nil
}
expect(viaTree.state == "mapped" && shotCalls == 0, "SpringBoard answer skips the screenshot")
if case .mapped(_, let source) = viaTree { expect(source == "springboard", "source springboard") }

let viaShot = AppViewportResolver.resolve(root: ctripRoot, screen: duo, appName: nil, springboard: []) {
    [CGRect(x: 0, y: 0, width: 229, height: 678), CGRect(x: 237, y: 100, width: 183, height: 326)]
}
if case .mapped(let vv, let source) = viaShot {
    expect(source == "screenshot" && close(vv.screenRect.minX, 237), "falls back to the screenshot")
} else { expect(false, "screenshot fallback (got \(viaShot))") }

let none = AppViewportResolver.resolve(root: ctripRoot, screen: duo, appName: nil, springboard: []) { [] }
expect(none.state == "unresolved", "nothing found: unresolved")
let noShot = AppViewportResolver.resolve(root: ctripRoot, screen: duo, appName: nil, springboard: []) { nil }
if case .unresolved(let why) = noShot { expect(why.contains("not taken"), "says the screenshot wasn't taken") }

// A left pane at its own size: frames are already screen points.
let leftNative = AppViewportResolver.resolve(root: CGRect(x: 0, y: 0, width: 229, height: 678), screen: duo, appName: nil,
                                             springboard: [PaneCandidate(rect: CGRect(x: 0, y: 0, width: 229, height: 678), label: "")]) { nil }
expect(leftNative == .screenSpace(CGRect(x: 0, y: 0, width: 229, height: 678)), "left pane at scale 1 is screen space")

expect(AppViewportResolver.resolve(root: CGRect(origin: .zero, size: duo), screen: duo, appName: nil, springboard: []) {
    shotCalls += 1; return nil
} == .fullScreen && shotCalls == 0, "full screen never looks further")

// MARK: tap refusal

let mapped = AppPlacement.mapped(v, source: "springboard")
expect(mapped.tapRefusal(at: CGPoint(x: ticketOnScreen.midX, y: ticketOnScreen.midY), app: "ctrip") == nil, "inside the pane: tap")
expect(mapped.tapRefusal(at: CGPoint(x: 188, y: 99), app: "ctrip") != nil, "raw app point would hit Minis: refuse")
expect(mapped.tapRefusal(at: CGPoint(x: 188, y: 99), app: "ctrip")!.contains("Nothing was tapped"), "refusal says nothing was tapped")
expect(AppPlacement.fullScreen.tapRefusal(at: CGPoint(x: 1, y: 1), app: "x") == nil, "full screen never refuses")
expect(AppPlacement.unresolved("no window").tapRefusal(at: CGPoint(x: 300, y: 300), app: "ctrip") != nil, "unresolved refuses")
expect(AppPlacement.screenSpace(CGRect(x: 0, y: 0, width: 229, height: 678)).tapRefusal(at: CGPoint(x: 300, y: 300), app: "minis") != nil,
       "screen-space pane refuses points outside it")
expect(AppPlacement.screenSpace(CGRect(x: 0, y: 0, width: 229, height: 678)).tapRefusal(at: CGPoint(x: 229.5, y: 10), app: "minis") == nil,
       "edge slack")

// MARK: wire form round trip

for p in [AppPlacement.fullScreen, .screenSpace(CGRect(x: 507, y: 0, width: 517, height: 1366)), mapped, .unresolved("why")] {
    expect(AppPlacement(dictionary: p.dictionary) == p, "round trip \(p.state)")
}
expect(AppPlacement(dictionary: ["state": "mapped", "x": 1, "y": 1, "w": 0, "h": 1, "app_w": 1, "app_h": 1]) == nil, "bad rect rejected")
expect(AppPlacement(dictionary: ["state": "bogus"]) == nil, "unknown state rejected")
expect(mapped.pane == ctripPane && AppPlacement.fullScreen.pane == nil, "pane accessor")

// MARK: screenshot panes

func image(_ w: Int, _ h: Int, fill: UInt8, rects: [(CGRect, UInt8)]) -> [UInt8] {
    var px = [UInt8](repeating: fill, count: w * h)
    for (r, value) in rects {
        for y in Int(r.minY)..<Int(r.maxY) { for x in Int(r.minX)..<Int(r.maxX) { px[y * w + x] = value } }
    }
    return px
}
// Black background; Minis on the left (light grey with dark text lines), Ctrip
// scaled on the right, letterboxed in black.
var split = image(466, 678, fill: 0, rects: [(CGRect(x: 0, y: 0, width: 229, height: 678), 230),
                                             (CGRect(x: 237, y: 100, width: 183, height: 326), 250)])
for y in stride(from: 120, to: 400, by: 14) { for x in 250..<400 { split[y * 466 + x] = 10 } }   // dark text inside Ctrip
let found = AppViewportResolver.panes(luma: split, width: 466, height: 678)
expect(found.count == 2, "two panes in the screenshot (got \(found.count))")
expect(found.contains { close($0, CGRect(x: 237, y: 100, width: 183, height: 326)) }, "Ctrip pane bounds exact")
expect(found.contains { close($0, CGRect(x: 0, y: 0, width: 229, height: 678)) }, "Minis pane bounds exact")
switch AppViewportResolver.choose(appSize: ctripRoot.size, appName: nil, among: found.map { PaneCandidate(rect: $0, label: "") }) {
case .success(let r): expect(close(r.minX, 237), "screenshot pane chosen by shape")
case .failure(let e): expect(false, "choose from screenshot: \(e)")
}
let white = image(466, 678, fill: 255, rects: [])
expect(AppViewportResolver.panes(luma: white, width: 466, height: 678) == [CGRect(x: 0, y: 0, width: 466, height: 678)],
       "single full-screen app is one pane")
expect(AppViewportResolver.panes(luma: [], width: 466, height: 678).isEmpty, "short buffer: nothing")
let allBlack = image(100, 100, fill: 0, rects: [])
expect(AppViewportResolver.panes(luma: allBlack, width: 100, height: 100).isEmpty, "all black: no pane")

print("AppViewport: \(checks - failures)/\(checks) checks passed")
exit(failures == 0 ? 0 : 1)
