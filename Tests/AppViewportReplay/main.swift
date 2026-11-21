// Replays split-view window resolution offline on a real device screenshot.
//
//   Scripts/replay-split-view.sh <screenshot> [page_source.txt] [app_w app_h]
//
// <screenshot>: a whole-screen capture (screenshot{scale:1} is one pixel per
// point; larger captures are read as is for OCR). [page_source.txt]: the
// target app's page_source `source` text taken while it was unresolved, so its
// frames are still in the app's own points. Without it only the panes and the
// OCR text are printed.
import CoreGraphics
import Foundation
import ImageIO
import Vision

let args = CommandLine.arguments
guard args.count >= 2, let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: args[1]) as CFURL, nil),
      let image = CGImageSourceCreateImageAtIndex(src, 0, nil) else {
    print("usage: replay <screenshot> [page_source.txt] [app_w app_h]")
    exit(2)
}
let appSize = args.count >= 5 ? CGSize(width: Double(args[3]) ?? 375, height: Double(args[4]) ?? 667)
                              : CGSize(width: 375, height: 667)
// Screen size in points: a scale-1 capture is already that; else assume @3.
let scale: CGFloat = image.width > 900 ? 3 : 1
let screen = CGSize(width: CGFloat(image.width) / scale, height: CGFloat(image.height) / scale)
let w = Int(screen.width.rounded()), h = Int(screen.height.rounded())
var px = [UInt8](repeating: 0, count: w * h)
_ = px.withUnsafeMutableBytes { buf -> Bool in
    guard let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                              space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
    ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
    return true
}
let panes = AppViewportResolver.panes(luma: px, width: w, height: h)
print("screen \(w)x\(h) points; panes: \(panes.map(AppViewportResolver.describe))")

let request = VNRecognizeTextRequest()
request.recognitionLevel = .accurate
request.usesLanguageCorrection = false
request.recognitionLanguages = ["zh-Hans", "zh-Hant", "en-US"]
try VNImageRequestHandler(cgImage: image, orientation: .up, options: [:]).perform([request])
let ocr: [TextBox] = (request.results ?? []).compactMap { obs in
    guard let top = obs.topCandidates(1).first, top.confidence >= 0.3 else { return nil }
    let b = obs.boundingBox
    return TextBox(text: top.string, rect: CGRect(x: b.minX * screen.width, y: (1 - b.maxY) * screen.height,
                                                  width: b.width * screen.width, height: b.height * screen.height))
}
print("OCR: \(ocr.count) boxes")
guard args.count >= 3, let tree = try? String(contentsOfFile: args[2], encoding: .utf8) else {
    for b in ocr { print("  \(AppViewportResolver.describe(b.rect)) '\(b.text)'") }
    exit(0)
}
// `Type, label: '…', … {{x, y}, {w, h}}` lines, as page_source writes them.
var labels: [TextBox] = []
for line in tree.split(separator: "\n") {
    guard let lr = line.range(of: ", label: '"), let fr = line.range(of: "{{") else { continue }
    let rest = line[lr.upperBound...]
    guard let le = rest.range(of: "'") else { continue }
    let v = line[fr.lowerBound...].split(whereSeparator: { !"-0123456789.".contains($0) }).compactMap { Double($0) }
    guard v.count >= 4 else { continue }
    let type = String(line.drop { $0 == " " }.prefix { $0 != "," })
    labels.append(TextBox(text: String(rest[..<le.lowerBound]), rect: CGRect(x: v[0], y: v[1], width: v[2], height: v[3]), type: type))
}
print("labels: \(labels.count) (\(AppViewportResolver.usableLabels(labels).count) usable)")
let res = AppViewportResolver.resolve(root: CGRect(origin: .zero, size: appSize), screen: screen, appName: nil,
                                      springboard: [], screenshotPanes: panes) { (labels, ocr) }
print("→ \(res.placement.state)" + (res.placement.pane.map { " at " + AppViewportResolver.describe($0) } ?? ""))
if case .unresolved(let why) = res.placement { print("  reason: \(why)") }
for line in res.report { print("  " + line) }
