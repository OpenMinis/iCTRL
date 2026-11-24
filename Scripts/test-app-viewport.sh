#!/bin/sh
# Split-view coordinate mapping: pure Swift checks, no signing or iPhone needed.
set -eu
root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
tmp=$(mktemp -d "${TMPDIR:-/tmp}/ictrl-viewport-tests.XXXXXX")
trap 'rm -rf "$tmp"' EXIT HUP INT TERM
swiftc -module-cache-path "$tmp/module-cache" \
    "$root/iCTRLUITests/AppViewport.swift" \
    "$root/iCTRLUITests/TouchSpace.swift" \
    "$root/Tests/AppViewport/main.swift" \
    -o "$tmp/app-viewport-tests"
"$tmp/app-viewport-tests"

# The call sites live in XCTest / Objective-C code this script can't compile;
# a merge that drops one still builds, so check they are there.
wired() {
    grep -qF -- "$2" "$root/$1" || { echo "❌ not wired: $1 lacks $2" >&2; exit 1; }
}
wired iCTRLUITests/ForegroundApp.m 'ICTRLApplyViewportToRoot(root, bundleId);'
wired iCTRLUITests/ForegroundApp.m 'ICTRLApplyCachedViewport(snap, [self bundleIDOfElement:element]);'
wired iCTRLUITests/ForegroundApp.m 'ICTRLApplyCachedViewport(snap, bundleId);'
wired iCTRLUITests/ActionHandler.swift 'ForegroundApp.setViewportResolver {'
wired iCTRLUITests/ActionHandler.swift 'ForegroundApp.setScreenSize(frame.size)'
wired iCTRLUITests/ActionHandler.swift 'if let err = splitRefusal(bid, at: CGPoint(x: cx, y: cy), method: "tap") { return (nil, err) }'
wired iCTRLUITests/ActionHandler.swift 'if let err = splitRefusal(refBid, at: CGPoint(x: cx, y: cy), method: "tap") { return (nil, err) }'
wired iCTRLUITests/ActionHandler.swift 'if let bid = cmd.bundleId, let err = splitRefusal(bid, at: CGPoint(x: x, y: y), method: "tap")'
wired iCTRLUITests/ActionHandler.swift 'let hit = elementUnder(x: x, y: y, bundleId: cmd.bundleId)'
wired iCTRLUITests/ActionHandler.swift 'return Self.hit(in: body, x: x, y: y, area: area)'
wired iCTRLUITests/ActionHandler.swift 'viewport: visibleArea(of: bundleId),'
wired iCTRLUITests/ActionHandler.swift 'result["app_frames"] = .array(layout.frames)'
wired iCTRLKit/RPCMethod.swift '"split_screen",'
wired iCTRLUITests/FastActionHandler.swift 'XCPointerEventPath(forTouchAt: TouchInjection.point(point), offset: 0.0)'
wired iCTRLUITests/FastActionHandler.swift 'eventPath.move(to: TouchInjection.point(endPoint), atOffset: duration)'
wired iCTRLUITests/ActionHandler.swift 'touch.move(to: TouchInjection.point(sample.point), atOffset: sample.offset)'
wired iCTRLUITests/ActionHandler.swift 'TouchInjection.detector = { [weak self] in self?.detectTouchRotation() }'
wired iCTRLUITests/ActionHandler.swift 'TouchInjection.orientationProvider = { [weak self] in self?.springboardInterfaceOrientation() ?? 0 }'
wired iCTRLUITests/FastActionHandler.swift 'let eventRecord = XCSynthesizedEventRecord.touches("Fast Tap")'
wired iCTRLUITests/FastActionHandler.swift 'XCSynthesizedEventRecord(name: "Display Tap", displayID: displayID, interfaceOrientation: orientation)'
wired iCTRLUITests/ActionHandler.swift 'let r = routedTap(bid: bid, at: CGPoint(x: cx, y: cy)) ?? fastHandler.fastTap(x: cx, y: cy)'
wired iCTRLUITests/ActionHandler.swift 'let r = routedTap(bid: refBid, at: CGPoint(x: cx, y: cy)) ?? fastHandler.fastTap(x: cx, y: cy)'
wired iCTRLUITests/ActionHandler.swift 'var r = routedTap(bid: target, at: CGPoint(x: x, y: y)) ?? fastHandler.fastTap(x: x, y: y)'
wired iCTRLUITests/ActionHandler.swift 'data["split_probe"] = .object(o)'
wired iCTRLUITests/ActionHandler.swift 'if TouchInjection.useNative(), let refId = cmd.ref {'
wired iCTRLUITests/ActionHandler.swift 'data["touch_may_be_dropped"] = .bool(true)'
wired iCTRLUITests/ActionHandler.swift 'EventTracer.install()'
wired iCTRLUITests/FastActionHandler.swift 'guard nativeTap(at: CGPoint(x: x, y: y)) else'
wired iCTRLUITests/ActionHandler.swift 'let key = "\(s.elementType.rawValue)|\(clampedInt(f.minX)),\(clampedInt(f.minY)),'
echo "AppViewport: call sites wired"
