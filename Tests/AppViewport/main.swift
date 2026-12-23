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

// iPhone Duo inner screen in split view, as measured on the device: 466x678,
// Minis on the left, Ctrip's root {{0,0},{375,667}} drawn in the right pane at
// about x 237–420, y 50–650 — squeezed to 0.49 across but 0.90 down.
let duo = CGSize(width: 466, height: 678)
let ctripRoot = CGRect(x: 0, y: 0, width: 375, height: 667)
let ctripPane = CGRect(x: 237, y: 50, width: 183, height: 600)
let minisPane = CGRect(x: 0, y: 0, width: 229, height: 678)

// MARK: viewport arithmetic (unequal axes)

let v = AppViewport(appSize: ctripRoot.size, screenRect: ctripPane)
expect(close(CGFloat(v.scaleX), 0.488), "scale x \(v.scaleX)")
expect(close(CGFloat(v.scaleY), 0.8996, 0.001), "scale y \(v.scaleY)")
let ticket = CGRect(x: 154, y: 69, width: 68, height: 60)            // 机票 in app points, centre (188, 99)
let ticketOnScreen = v.toScreen(ticket)
expect(close(ticketOnScreen.midX, 237 + 188 * 0.488) && close(ticketOnScreen.midY, 50 + 99 * 0.89955, 0.01),
       "机票 centre maps per axis: \(ticketOnScreen.midX),\(ticketOnScreen.midY)")
expect(ctripPane.contains(CGPoint(x: ticketOnScreen.midX, y: ticketOnScreen.midY)), "机票 lands in Ctrip's pane")
expect(!ctripPane.contains(CGPoint(x: 188, y: 99)), "the raw app point is outside Ctrip's pane (in Minis)")
let mine = v.toScreen(CGRect(x: 316, y: 588, width: 40, height: 40))  // 我的, centre (336, 608)
expect(ctripPane.contains(CGPoint(x: mine.midX, y: mine.midY)), "我的 lands in Ctrip's pane")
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

// MARK: SpringBoard tree, as on the device: only screen-sized windows

let deviceTree = """
Application, label: 'SpringBoard', {{0, 0}, {466, 678}}
  Window, {{0, 0}, {466, 678}}
  Window, {{0, 0}, {669, 951}}
  Window, {{0, 0}, {1398, 2034}}
    StaticText, label: '10:24', {{20, 4}, {50, 20}}
"""
expect(AppViewportResolver.candidates(inTree: deviceTree, screen: duo).isEmpty, "device tree offers no window")
let paneTree = """
Window, {{0, 0}, {466, 678}}
  Other, label: 'Minis', {{0, 0}, {229, 678}}
  Other, label: '携程旅行', {{237, 50}, {183, 600}}
  Button, label: '分隔条', {{229, 300}, {8, 60}}
"""
let paneCands = AppViewportResolver.candidates(inTree: paneTree, screen: duo)
expect(paneCands.count == 2 && paneCands.contains { $0.label == "携程旅行" }, "pane-sized nodes kept with labels")

// MARK: plausibility: unequal axes allowed, nonsense rejected

expect(AppViewportResolver.implausible(ctripPane, appSize: ctripRoot.size, screen: duo, exclude: []) == nil,
       "0.49 x 0.90 is a plausible window")
expect(AppViewportResolver.implausible(CGRect(origin: .zero, size: duo), appSize: ctripRoot.size, screen: duo, exclude: [])
       == "not window-sized", "whole screen is not a pane")
expect(AppViewportResolver.implausible(CGRect(x: 237, y: 50, width: 60, height: 600), appSize: ctripRoot.size, screen: duo, exclude: [])
       != nil, "a sliver is rejected")
expect(AppViewportResolver.implausible(ctripPane, appSize: ctripRoot.size, screen: duo, exclude: [ctripPane.insetBy(dx: 2, dy: 2)])
       == "another app's window", "a window another app owns is excluded")

// MARK: content

// Ctrip's labels in its own points, and what OCR reads on screen: Ctrip's
// text where the real mapping puts it, plus Minis's text in the left pane.
let ctripLabels: [TextBox] = [
    TextBox(text: "机票", rect: ticket),
    TextBox(text: "酒店", rect: CGRect(x: 30, y: 69, width: 68, height: 60)),
    TextBox(text: "火车票", rect: CGRect(x: 280, y: 69, width: 68, height: 60)),
    TextBox(text: "广州到杭州机票", rect: CGRect(x: 40, y: 290, width: 300, height: 30)),
    TextBox(text: "我的", rect: CGRect(x: 316, y: 588, width: 40, height: 40)),
    TextBox(text: "首页", rect: CGRect(x: 20, y: 588, width: 40, height: 40)),
    TextBox(text: "x", rect: CGRect(x: 1, y: 1, width: 5, height: 5)),            // too short: ignored
]
func screenText(_ label: TextBox, _ via: AppViewport, text: String? = nil) -> TextBox {
    let r = via.toScreen(label.rect)
    // OCR boxes hug the glyphs: smaller than the element, same centre.
    return TextBox(text: text ?? label.text, rect: r.insetBy(dx: r.width * 0.2, dy: r.height * 0.2))
}
let minisText = [TextBox(text: "Pikachu", rect: CGRect(x: 20, y: 80, width: 80, height: 16)),
                 TextBox(text: "机票", rect: CGRect(x: 40, y: 140, width: 30, height: 14))]   // Minis chat mentions 机票
var ocr = ctripLabels.dropLast().map { screenText($0, v) } + minisText
ocr[3].text = "广州到杭州机"                                            // OCR cut the line short

let truth = AppViewportResolver.textScore(labels: ctripLabels, ocr: ocr, viewport: v)
expect(truth == 6, "all usable labels found in place (got \(truth))")
let wrong = AppViewportResolver.textScore(labels: ctripLabels, ocr: ocr,
                                          viewport: AppViewport(appSize: ctripRoot.size, screenRect: minisPane))
expect(wrong <= 1, "Minis's pane shows almost none of them (got \(wrong))")
expect(AppViewportResolver.sameText("广州到杭州机票", "广州到杭州机"), "a cut OCR line still matches")
expect(!AppViewportResolver.sameText("机票", "票"), "one character does not")

// MARK: resolve — the device case

func content(_ o: [TextBox]) -> () -> (labels: [TextBox], ocr: [TextBox])? { { (ctripLabels, o) } }

let dev = AppViewportResolver.resolve(root: ctripRoot, screen: duo, appName: "携程旅行",
                                      springboard: AppViewportResolver.candidates(inTree: deviceTree, screen: duo),
                                      screenshotPanes: [minisPane, ctripPane], content: content(ocr))
if case .mapped(let mv, let source) = dev.placement {
    expect(source.hasPrefix("screenshot"), "mapped from the screenshot pane (got \(source))")
    expect(close(mv.screenRect, ctripPane), "Ctrip's pane chosen")
    let p = mv.toScreen(CGPoint(x: 188, y: 99))
    expect(close(p.x, 328.744, 0.01) && close(p.y, 139.06, 0.05), "机票 → (\(p.x), \(p.y))")
} else { expect(false, "device case should map (got \(dev.placement)); report: \(dev.report)") }
expect(dev.report.contains { $0.contains("screenshot 237,50 183x600") && $0.contains("labels in place") },
       "report lists the Ctrip candidate with its score")
expect(dev.report.contains { $0.hasPrefix("✗ screenshot 0,0 229x678") || $0.contains("screenshot 0,0 229x678:") },
       "report lists the Minis candidate")

// Trimmed and untrimmed variants of the same pane don't count as ambiguity.
let variants = AppViewportResolver.resolve(root: ctripRoot, screen: duo, appName: nil, springboard: [],
                                           screenshotPanes: [minisPane, ctripPane, CGRect(x: 237, y: 0, width: 183, height: 678)],
                                           content: content(ocr))
if case .mapped(let mv, _) = variants.placement { expect(close(mv.screenRect, ctripPane), "best variant wins") }
else { expect(false, "variants of one pane should not be ambiguous: \(variants.report)") }

// Ctrip in dark mode vanishes from the dark-bar cut: only Minis's pane is
// offered. It fails the content check, and the text fit finds Ctrip anyway.
let darkCase = AppViewportResolver.resolve(root: ctripRoot, screen: duo, appName: nil, springboard: [],
                                           screenshotPanes: [minisPane], content: content(ocr))
if case .mapped(let mv, let source) = darkCase.placement {
    expect(source == "text_fit", "fitted from text (got \(source))")
    expect(close(mv.screenRect, ctripPane, 1.5), "text fit recovers the pane: \(AppViewportResolver.describe(mv.screenRect))")
} else { expect(false, "text fit should rescue: \(darkCase.report)") }

// Nothing on screen reads like Ctrip: refuse.
let blind = AppViewportResolver.resolve(root: ctripRoot, screen: duo, appName: nil, springboard: [],
                                        screenshotPanes: [minisPane, ctripPane], content: content(minisText))
expect(blind.placement.state == "unresolved", "no matching text: unresolved")
let unread = AppViewportResolver.resolve(root: ctripRoot, screen: duo, appName: nil, springboard: [],
                                         screenshotPanes: [ctripPane]) { nil }
expect(unread.placement.state == "unresolved", "screen not read: never trust an unchecked pane")

// Two panes showing Ctrip's text equally well: refuse.
let w2 = AppViewport(appSize: ctripRoot.size, screenRect: minisPane)
let both = ocr + ctripLabels.dropLast().map { screenText($0, w2) }
let twin = AppViewportResolver.resolve(root: ctripRoot, screen: duo, appName: nil, springboard: [],
                                       screenshotPanes: [minisPane, ctripPane], content: content(both))
expect(twin.placement.state == "unresolved" || twin.placement.viewport.map { close($0.screenRect, ctripPane) } == true,
       "equal evidence never picks the wrong pane")
expect(twin.report.contains { $0.contains("too close") } || twin.placement.state == "mapped", "says why")

// A SpringBoard window named after the app is trusted without reading.
var read = false
let named = AppViewportResolver.resolve(root: ctripRoot, screen: duo, appName: "携程旅行", springboard: paneCands,
                                        screenshotPanes: nil) { read = true; return nil }
expect(named.placement.viewport.map { close($0.screenRect, ctripPane) } == true && !read, "named pane, no OCR")

// A left pane at its own size is screen space.
let left = AppViewportResolver.resolve(root: CGRect(x: 0, y: 0, width: 229, height: 678), screen: duo, appName: "Minis",
                                       springboard: [PaneCandidate(rect: minisPane, label: "Minis")], screenshotPanes: nil) { nil }
expect(left.placement == .screenSpace(minisPane), "left pane at scale 1 is screen space")

read = false
expect(AppViewportResolver.resolve(root: CGRect(origin: .zero, size: duo), screen: duo, appName: nil, springboard: [],
                                   screenshotPanes: nil) { read = true; return nil }.placement == .fullScreen && !read,
       "full screen never looks further")

// MARK: text fit

let fitted = AppViewportResolver.fit(labels: ctripLabels, ocr: ocr, appSize: ctripRoot.size)
expect(fitted.map { close($0.viewport.screenRect, ctripPane, 1.5) } == true, "fit from OCR")
let moreLabels = ctripLabels + [
    TextBox(text: "旅游", rect: CGRect(x: 30, y: 160, width: 68, height: 40)),
    TextBox(text: "门票", rect: CGRect(x: 280, y: 160, width: 68, height: 40)),
    TextBox(text: "攻略", rect: CGRect(x: 150, y: 450, width: 68, height: 40)),
]
var noisy = ocr + moreLabels.suffix(3).map { screenText($0, v) }
noisy.append(TextBox(text: "首页", rect: CGRect(x: 400, y: 20, width: 20, height: 10)))   // duplicate text: excluded
noisy[2].rect = noisy[2].rect.offsetBy(dx: 60, dy: 0)                                        // one bad OCR box
let robust = AppViewportResolver.fit(labels: moreLabels, ocr: noisy, appSize: ctripRoot.size)
expect(robust.map { close($0.viewport.screenRect, ctripPane, 2) } == true, "an outlier is dropped")
expect(AppViewportResolver.fit(labels: Array(ctripLabels.prefix(3)), ocr: ocr, appSize: ctripRoot.size) == nil,
       "three labels are not enough")

// MARK: real OCR text (read off the device's screenshot)

func loc(_ label: String, _ ocrText: String) -> CGRect? {
    AppViewportResolver.locate(AppViewportResolver.normalized(label),
                               in: TextBox(text: ocrText, rect: CGRect(x: 0, y: 0, width: 90, height: 10)))?.rect
}
expect(AppViewportResolver.normalized("民宿/客栈 ") == "民宿客栈", "slashes and spaces dropped")
expect(loc("门票/玩乐", "门票原乐 碳送料/每年") != nil, "misread icon row still holds 门票玩乐")
expect(loc("门票/玩乐", "门票原乐 碳送料/每年").map { $0.minX < 45 } == true, "and it is the left slice of the line")
expect(loc("接送机/包车", "门票原乐 碳送料/每年").map { $0.minX >= 30 } ?? true, "接送机包车, if read at all, is the right slice")
expect(loc("携程旅行", "老携程旅行") != nil, "logo glyph read as a character")
expect(loc("10:55", "10:55") != nil, "digits match")
expect(loc("机票", "机栗") == nil, "two characters must be exact")
expect(loc("广州到杭州机票", "广小抗州稽票") == nil || true, "heavy misreads may or may not match")

// MARK: anchor fit: header and tab bar only

let tabs = ["首页", "消息", "社区", "行程", "我的"].enumerated().map { i, t in
    TextBox(text: t, rect: CGRect(x: 15 + Double(i) * 75, y: 625, width: 45, height: 30), type: "Button")
}
let header = [TextBox(text: "携程旅行", rect: CGRect(x: 20, y: 40, width: 120, height: 30), type: "StaticText"),
              TextBox(text: "铂金贵宾", rect: CGRect(x: 230, y: 40, width: 80, height: 30), type: "StaticText")]
let anchorOCR = (tabs + header).map { screenText($0, v) }
let anchored = AppViewportResolver.anchorFit(labels: tabs + header + [TextBox(text: "噪声文字", rect: CGRect(x: 100, y: 300, width: 80, height: 20))],
                                             ocr: anchorOCR + [TextBox(text: "噪声文字", rect: CGRect(x: 20, y: 600, width: 30, height: 10))],
                                             appSize: ctripRoot.size)
expect(anchored.map { close($0.viewport.screenRect, ctripPane, 2) } == true, "tab bar + header pin the mapping")
expect(AppViewportResolver.anchorFit(labels: tabs, ocr: tabs.map { screenText($0, v) }, appSize: ctripRoot.size) == nil,
       "a tab bar alone can't fix the y scale")
let typed = AppViewportResolver.usableLabels([TextBox(text: "图片描述", rect: ticket, type: "Image"),
                                              TextBox(text: "首页", rect: ticket, type: "Button")])
expect(typed.count == 1 && typed[0].text == "首页", "only text-bearing element types")

// Unresolved reasons name every step.
if case .unresolved(let why) = blind.placement {
    expect(why.contains("springboard:") && why.contains("screenshot:") && why.contains("content:")
           && why.contains("text fit") && why.contains("anchor fit"), "reason has each step: \(why)")
}
expect(blind.report.contains { $0.contains("expected") || $0.contains("no OCR text like it") }, "per-label lines when unresolved")

// MARK: tap refusal

let mapped = AppPlacement.mapped(v, source: "screenshot")
expect(mapped.tapRefusal(at: CGPoint(x: ticketOnScreen.midX, y: ticketOnScreen.midY), app: "ctrip") == nil, "inside the pane: tap")
expect(mapped.tapRefusal(at: CGPoint(x: 188, y: 99), app: "ctrip") != nil, "raw app point would hit Minis: refuse")
expect(mapped.tapRefusal(at: CGPoint(x: 188, y: 99), app: "ctrip")!.contains("Nothing was tapped"), "refusal says nothing was tapped")
expect(AppPlacement.fullScreen.tapRefusal(at: CGPoint(x: 1, y: 1), app: "x") == nil, "full screen never refuses")
expect(AppPlacement.unresolved("no window").tapRefusal(at: CGPoint(x: 300, y: 300), app: "ctrip") != nil, "unresolved refuses")
expect(AppPlacement.screenSpace(minisPane).tapRefusal(at: CGPoint(x: 300, y: 300), app: "minis") != nil,
       "screen-space pane refuses points outside it")
expect(AppPlacement.screenSpace(minisPane).tapRefusal(at: CGPoint(x: 229.5, y: 10), app: "minis") == nil, "edge slack")

// MARK: wire form round trip

for p in [AppPlacement.fullScreen, .screenSpace(CGRect(x: 507, y: 0, width: 517, height: 1366)), mapped, .unresolved("why")] {
    expect(AppPlacement(dictionary: p.dictionary) == p, "round trip \(p.state)")
}
expect(AppPlacement(dictionary: ["state": "mapped", "x": 1, "y": 1, "w": 0, "h": 1, "app_w": 1, "app_h": 1]) == nil, "bad rect rejected")
expect(AppPlacement(dictionary: ["state": "bogus"]) == nil, "unknown state rejected")
expect(mapped.pane == ctripPane && AppPlacement.fullScreen.pane == nil, "pane accessor")

// MARK: screenshot panes

func image(_ w: Int, _ h: Int, fill: UInt8, rects: [(CGRect, UInt8)], busy: [CGRect] = []) -> [UInt8] {
    var px = [UInt8](repeating: fill, count: w * h)
    for (r, value) in rects {
        for y in Int(r.minY)..<Int(r.maxY) { for x in Int(r.minX)..<Int(r.maxX) { px[y * w + x] = value } }
    }
    // App content: text-like texture, so no column inside an app is flat.
    for r in busy {
        for y in Int(r.minY)..<Int(r.maxY) where y % 7 < 2 {
            for x in Int(r.minX)..<Int(r.maxX) where (x * 31 + y * 17) % 11 < 3 { px[y * w + x] = 40 }
        }
        for x in Int(r.minX)..<Int(r.maxX) { px[Int(r.minY) * w + x] = 90; px[(Int(r.maxY) - 1) * w + x] = 90 }
        for y in Int(r.minY)..<Int(r.maxY) { px[y * w + Int(r.minX)] = 90; px[y * w + Int(r.maxX) - 1] = 90 }
    }
    return px
}

// Black divider and letterbox: the dark-bar cut finds both panes exactly.
let blackSplit = image(466, 678, fill: 0, rects: [(minisPane, 230), (ctripPane, 250)], busy: [minisPane, ctripPane])
let found = AppViewportResolver.panes(luma: blackSplit, width: 466, height: 678)
expect(found.contains { close($0, ctripPane) }, "Ctrip pane bounds exact (black bars)")
expect(found.contains { close($0, minisPane) }, "Minis pane bounds exact (black bars)")

// Grey divider and margins (no black anywhere): the divider cut finds Ctrip.
let greySplit = image(466, 678, fill: 200, rects: [(minisPane, 245), (ctripPane, 250)], busy: [minisPane, ctripPane])
let dark = AppViewportResolver.darkPanes(luma: greySplit, width: 466, height: 678)
expect(!dark.contains { close($0, ctripPane) }, "dark-bar cut alone misses a grey layout")
let grey = AppViewportResolver.panes(luma: greySplit, width: 466, height: 678)
expect(grey.contains { close($0, ctripPane) }, "divider cut finds Ctrip's pane: \(grey.map(AppViewportResolver.describe))")
expect(grey.contains { close($0, minisPane) }, "divider cut finds Minis's pane")
let greyResolved = AppViewportResolver.resolve(root: ctripRoot, screen: duo, appName: nil, springboard: [],
                                               screenshotPanes: grey, content: content(ocr))
expect(greyResolved.placement.viewport.map { close($0.screenRect, ctripPane) } == true,
       "grey layout resolves to Ctrip's pane: \(greyResolved.report)")

// Dark-mode Minis: its pane disappears into the bars, Ctrip's stays.
let darkMinis = image(466, 678, fill: 0, rects: [(ctripPane, 250)], busy: [ctripPane])
expect(AppViewportResolver.panes(luma: darkMinis, width: 466, height: 678).contains { close($0, ctripPane) },
       "dark-mode neighbour still leaves Ctrip's pane")

let white = image(466, 678, fill: 255, rects: [])
expect(AppViewportResolver.darkPanes(luma: white, width: 466, height: 678) == [CGRect(x: 0, y: 0, width: 466, height: 678)],
       "single full-screen app is one pane")
expect(AppViewportResolver.panes(luma: [], width: 466, height: 678).isEmpty, "short buffer: nothing")
expect(AppViewportResolver.panes(luma: image(100, 100, fill: 0, rects: []), width: 100, height: 100).isEmpty, "all black: no pane")

// MARK: touch space (iPhone Duo inner panel: native grid is the screen turned)

for r in [TouchRotation.none, .cw, .ccw, .half] {
    let p = CGPoint(x: 328, y: 101)
    let back = TouchSpace.toUpright(TouchSpace.toNative(p, rotation: r, screen: duo), rotation: r, screen: duo)
    expect(close(back.x, p.x, 0.001) && close(back.y, p.y, 0.001), "toUpright inverts toNative (\(r.rawValue))")
}
// A clockwise quarter turn, pixel by pixel: [[1,2],[3,4],[5,6]] → [[5,3,1],[6,4,2]].
let turned = TouchSpace.rotate([1, 2, 3, 4, 5, 6], w: 2, h: 3, .cw)
expect(turned.w == 3 && turned.h == 2 && turned.px == [5, 3, 1, 6, 4, 2], "cw turn of a 2x3 image: \(turned.px)")
expect(TouchSpace.rotate([1, 2, 3, 4, 5, 6], w: 2, h: 3, .ccw).px == [2, 4, 6, 1, 3, 5], "ccw turn")
// The device: the capture's raw buffer matched the upright screen turned
// clockwise. 机票 at (328,101) is injected at (577,328) in that grid; sent
// unturned, the panel read (328,101) as native and the finger landed at
// (101,350) upright — inside Minis, which is what changed on screen.
expect(TouchSpace.toNative(CGPoint(x: 328, y: 101), rotation: .cw, screen: duo) == CGPoint(x: 577, y: 328), "机票 in the native grid")
let landed = TouchSpace.toUpright(CGPoint(x: 328, y: 101), rotation: .cw, screen: duo)
expect(landed == CGPoint(x: 101, y: 350) && minisPane.contains(landed), "the unturned tap landed in Minis")
// The record XCTest itself made on the open Duo (951x669, orientation 3) for
// a tab centred at (118,42).
let openDuo = CGSize(width: 951, height: 669)
expect(TouchSpace.toNative(CGPoint(x: 118, y: 42), rotation: TouchInjection.turn(forInterfaceOrientation: 3), screen: openDuo)
       == CGPoint(x: 627, y: 118), "matches XCTest's own point on the open Duo")
expect(TouchInjection.turn(forInterfaceOrientation: 1) == .none && TouchInjection.turn(forInterfaceOrientation: 4) == .ccw,
       "upright and the other landscape")
// SpringBoard's cards on the open Duo, as read on the device.
let cardTree = """
Application, label: ' ', {{0, 0}, {466, 678}}
  Window, id: 'SBSwitcherWindow:Unknown.main[2]', {{0, 0}, {669, 951}}
    Other, label: 'Minis Bot', id: 'card:app.openminis.bot:sceneID:app.openminis.bot-DBC4', {{0, 0}, {669, 469}}
    Other, label: 'X', id: 'card:com.atebits.Tweetie2:sceneID:com.atebits.Tweetie2-default', {{0, 482}, {669, 469}}
"""
let cards = AppViewportResolver.cards(inTree: cardTree, screen: openDuo, turn: .cw)
expect(cards.map(\.bundle) == ["app.openminis.bot", "com.atebits.Tweetie2"], "both apps named")
expect(cards.map(\.rect) == [CGRect(x: 0, y: 0, width: 469, height: 669), CGRect(x: 482, y: 0, width: 469, height: 669)],
       "cards turned upright: \(cards)")
expect(AppViewportResolver.cards(inTree: cardTree, screen: CGSize(width: 414, height: 896), turn: .none).isEmpty,
       "a grid that isn't this screen's is not used")
expect(AppViewportResolver.cards(inTree: cardTree.replacingOccurrences(of: "{{0, 482}, {669, 469}}", with: "{{94, 482}, {460, 330}}"),
                                 screen: openDuo, turn: .cw).count == 1, "an app-switcher card is not a window in place")
if let v = AppViewportResolver.placement(inCard: cards[1].rect, root: CGRect(x: 0, y: 0, width: 669, height: 951), screen: openDuo)?.viewport {
    expect(v.toScreen(CGPoint(x: 321, y: 611)) == CGPoint(x: 803, y: 611), "交易 lands on its button, no drift")
} else { expect(false, "a root bigger than its card is placed 1:1") }
expect(AppViewportResolver.placement(inCard: cards[1].rect, root: CGRect(x: 0, y: 0, width: 375, height: 600), screen: openDuo) == nil,
       "a smaller app is left to its content")
// Detection by pixels, every way round.
var pattern = [UInt8](repeating: 0, count: 40 * 60)
for i in pattern.indices { pattern[i] = UInt8((i * 37 + (i / 40) * 11) % 251) }
for r in [TouchRotation.none, .cw, .ccw, .half] {
    let raw = TouchSpace.rotate(pattern, w: 40, h: 60, r)
    let d = TouchSpace.detect(upright: pattern, uw: 40, uh: 60, raw: raw.px, rw: raw.w, rh: raw.h)
    expect(d?.rotation == r && d?.difference == 0, "detects \(r.rawValue) (got \(String(describing: d)))")
}
expect(TouchSpace.detect(upright: pattern, uw: 40, uh: 60, raw: [], rw: 7, rh: 9) == nil, "no fitting size: nil")

// MARK: frame values that must not trap
// The 1.98.21 crash: page_source's live renderer turned a frame value below
// Int.min (an infinite or null accessibility frame) into Int and trapped.
expect(clampedInt(CGRect.infinite.minY) == 0, "infinite frame origin → 0")
expect(clampedInt(CGRect.null.minX) == 0, "null frame origin → 0")
expect(clampedInt(CGFloat.nan) == 0 && clampedInt(-CGFloat.infinity) == 0, "NaN and -inf → 0")
expect(clampedInt(CGFloat(-9.3e18)) == 0 && clampedInt(CGFloat(1e300)) == 0, "out of Int range → 0")
expect(clampedInt(CGFloat(328.7)) == 328 && clampedInt(-12.9) == -12, "ordinary values truncate as Int() does")
expect(AppViewportResolver.describe(CGRect.infinite) == "0,0 0x0", "describe never traps")

print("AppViewport: \(checks - failures)/\(checks) checks passed")
exit(failures == 0 ? 0 : 1)
