import XCTest

extension XCSynthesizedEventRecord {
    /// A touch record as XCTest's own taps make one: carrying SpringBoard's
    /// interface orientation, so testmanagerd turns upright points into the
    /// panel's grid (iPhone Duo inner display). Plain when there is none to
    /// carry or the touch space is forced (see TouchInjection).
    static func touches(_ name: String) -> XCSynthesizedEventRecord {
        let o = TouchInjection.recordOrientation()
        if o > 0, XCSynthesizedEventRecord.instancesRespond(to: NSSelectorFromString("initWithName:interfaceOrientation:")) {
            return XCSynthesizedEventRecord(name: name, interfaceOrientation: o)
        }
        return XCSynthesizedEventRecord(name: name)
    }
}

class FastActionHandler {
    /// Where the last tap/press landed, for the settle check to watch that
    /// spot as well as the whole screen. Cleared per call by the dispatcher.
    var lastTouchPoint: CGPoint?
    /// The last single tap and when, kept across calls: typing that has to
    /// re-focus a field taps it again there.
    private(set) var lastTap: (point: CGPoint, at: Date)?
    private let app: XCUIApplication

    init(app: XCUIApplication) {
        self.app = app
    }

    /// Taps one after another in a single synthesized record: one round trip
    /// to testmanagerd instead of one per tap, which is most of a tap's cost.
    /// For keys on the on-screen keyboard, so `lastTap` is left alone: it has
    /// to keep pointing at the field.
    func tapSequence(_ points: [CGPoint], gap: TimeInterval = 0.1) -> Bool {
        guard !points.isEmpty else { return true }
        let record = XCSynthesizedEventRecord.touches("Key Taps")
        for (i, p) in points.enumerated() {
            let t = Double(i) * gap
            let path = XCPointerEventPath(forTouchAt: TouchInjection.point(p), offset: t)
            path.pressDown(atOffset: t)
            path.liftUp(atOffset: t + 0.04)
            record.add(path)
        }
        return (try? record.synthesize()) != nil
    }

    func fastTap(x: Double, y: Double) -> ([String: JSONValue]?, JSONRPCError?) {
        lastTouchPoint = CGPoint(x: x, y: y)
        lastTap = (CGPoint(x: x, y: y), Date())
        let eventRecord = XCSynthesizedEventRecord.touches("Fast Tap")
        let point = CGPoint(x: x, y: y)
        // Upright screen point in, the panel's own grid out (see TouchSpace).
        iCTRLUITests.logBuffer.append(TouchInjection.describe(point, "tap"))
        let eventPath = XCPointerEventPath(forTouchAt: TouchInjection.point(point), offset: 0.0)
        eventPath.pressDown(atOffset: 0.0)
        eventPath.liftUp(atOffset: 0.05)
        eventRecord.add(eventPath)

        do {
            try eventRecord.synthesize()
            let n = TouchInjection.point(point)
            return (["message": .string("Fast tapped at (\(x), \(y))"),
                     "touch": .object(["x": .double(x), "y": .double(y),
                                       "injected_x": .double(Double(n.x)), "injected_y": .double(Double(n.y)),
                                       "space": .string(TouchInjection.spaceName)])], nil)
        } catch {
            return (nil, .serverError("Fast tap failed: \(error.localizedDescription)"))
        }
    }

    /// A tap sent to one display at a point already turned for it — how
    /// XCTest's own element taps reach an app on an iPhone Duo's inner panel.
    func routedTap(screen: CGPoint, injected: CGPoint, displayID: UInt64, orientation: Int)
        -> ([String: JSONValue]?, JSONRPCError?) {
        guard XCSynthesizedEventRecord.instancesRespond(to: NSSelectorFromString("initWithName:displayID:interfaceOrientation:")) else {
            return (nil, .serverError("This XCTest can't address a display"))
        }
        lastTouchPoint = screen
        lastTap = (screen, Date())
        let record = XCSynthesizedEventRecord(name: "Display Tap", displayID: displayID, interfaceOrientation: orientation)
        let path = XCPointerEventPath(forTouchAt: injected, offset: 0.0)
        path.pressDown(atOffset: 0.0)
        path.liftUp(atOffset: 0.05)
        record.add(path)
        do {
            try record.synthesize()
            return (["message": .string("Tapped at (\(Int(screen.x)), \(Int(screen.y)))"),
                     "touch": .object(["x": .double(Double(screen.x)), "y": .double(Double(screen.y)),
                                       "injected_x": .double(Double(injected.x)), "injected_y": .double(Double(injected.y)),
                                       "space": .string("display-\(displayID) orientation-\(orientation)")])], nil)
        } catch {
            return (nil, .serverError("Display tap failed: \(error.localizedDescription)"))
        }
    }

    /// Two taps back to back, each its own synthesize call and no sleep between.
    /// Spacing is then whatever two IPC round-trips cost — not controlled by us,
    /// which is the whole risk: too slow and the system sees two single taps.
    func fastDoubleTapSeparate(x: Double, y: Double) -> ([String: JSONValue]?, JSONRPCError?) {
        let first = fastTap(x: x, y: y)
        if let err = first.1 { return (nil, err) }
        let second = fastTap(x: x, y: y)
        if let err = second.1 { return (nil, err) }
        return (["message": .string("Fast double tapped at (\(x), \(y)) (two records)")], nil)
    }

    /// Two taps close enough together to read as a double tap.
    ///
    /// Both presses live in ONE event path, so their spacing is set by the
    /// offsets below and nothing else. Sending two separate fastTap calls does
    /// NOT work: each is its own synthesize round-trip, so the real gap is the
    /// sleep plus two IPC hops — past the ~250ms system window, and TikTok read
    /// it as a single tap (the video paused instead of liking).
    func fastDoubleTap(x: Double, y: Double) -> ([String: JSONValue]?, JSONRPCError?) {
        lastTouchPoint = CGPoint(x: x, y: y)
        let eventRecord = XCSynthesizedEventRecord.touches("Fast Double Tap")
        let point = CGPoint(x: x, y: y)
        iCTRLUITests.logBuffer.append(TouchInjection.describe(point, "double tap"))
        let eventPath = XCPointerEventPath(forTouchAt: TouchInjection.point(point), offset: 0.0)
        eventPath.pressDown(atOffset: 0.0)
        eventPath.liftUp(atOffset: 0.05)
        eventPath.pressDown(atOffset: 0.12)   // 70ms gap — well inside the window
        eventPath.liftUp(atOffset: 0.17)
        eventRecord.add(eventPath)

        do {
            try eventRecord.synthesize()
            return (["message": .string("Fast double tapped at (\(x), \(y))")], nil)
        } catch {
            return (nil, .serverError("Fast double tap failed: \(error.localizedDescription)"))
        }
    }

    /// Press and hold at a point. Same synthesized path as fastTap, just holding
    /// the touch down for `duration` before lifting, so it never pays the
    /// quiescence wait that XCUICoordinate.press(forDuration:) does.
    func fastLongPress(x: Double, y: Double, duration: Double) -> ([String: JSONValue]?, JSONRPCError?) {
        lastTouchPoint = CGPoint(x: x, y: y)
        let eventRecord = XCSynthesizedEventRecord.touches("Fast Long Press")
        iCTRLUITests.logBuffer.append(TouchInjection.describe(CGPoint(x: x, y: y), "long press"))
        let point = TouchInjection.point(CGPoint(x: x, y: y))
        let eventPath = XCPointerEventPath(forTouchAt: point, offset: 0.0)
        eventPath.pressDown(atOffset: 0.0)
        // Hold with periodic samples at the SAME point. A path that only presses
        // and lifts carries no events in between, and UIKit's long-press
        // recognizer never sees the touch persist — WeChat opened the chat as if
        // it were a plain tap. Re-stating the position every 100ms keeps the
        // touch alive for the recognizer without moving it (which would cancel).
        var t = 0.1
        while t < duration {
            eventPath.move(to: point, atOffset: t)
            t += 0.1
        }
        eventPath.liftUp(atOffset: duration)
        eventRecord.add(eventPath)

        do {
            try eventRecord.synthesize()
            return (["message": .string("Fast long-pressed at (\(x), \(y)) for \(duration)s")], nil)
        } catch {
            return (nil, .serverError("Fast long press failed: \(error.localizedDescription)"))
        }
    }

    /// `hold`: how long the finger rests at the end before lifting. A finger
    /// that stops before it lifts leaves with no velocity, so the content
    /// stops where the drag ended — no momentum, whatever the drag speed.
    func fastSwipe(fromX: Double, fromY: Double, toX: Double, toY: Double, duration: Double = 0.3,
                   hold: Double = 0.05) -> ([String: JSONValue]?, JSONRPCError?) {
        let eventRecord = XCSynthesizedEventRecord.touches("Fast Swipe")
        let startPoint = CGPoint(x: fromX, y: fromY)
        let endPoint = CGPoint(x: toX, y: toY)
        iCTRLUITests.logBuffer.append(TouchInjection.describe(startPoint, "swipe from")
                                      + " to (\(Int(toX)),\(Int(toY)))")
        let eventPath = XCPointerEventPath(forTouchAt: TouchInjection.point(startPoint), offset: 0.0)
        eventPath.pressDown(atOffset: 0.0)
        eventPath.move(to: TouchInjection.point(endPoint), atOffset: duration)
        // A long hold gets stationary samples at the end point. Without them,
        // iOS estimates lift-off velocity from the last moving segment and adds
        // momentum however long the finger rested. With them, a fast drag
        // stops where it was aimed.
        if hold >= 0.1 {
            var t = duration + 0.04
            var jitter = 0.3   // identical points may be coalesced away
            while t < duration + hold - 0.01 {
                eventPath.move(to: TouchInjection.point(CGPoint(x: endPoint.x, y: endPoint.y + jitter)), atOffset: t)
                jitter = -jitter
                t += 0.04
            }
        }
        eventPath.liftUp(atOffset: duration + hold)
        eventRecord.add(eventPath)

        do {
            try eventRecord.synthesize()
            return (["message": .string("Swiped from (\(Int(fromX)),\(Int(fromY))) to (\(Int(toX)),\(Int(toY))) over \(String(format: "%.2g", duration))s")], nil)
        } catch {
            return (nil, .serverError("Fast swipe failed: \(error.localizedDescription)"))
        }
    }

    func fastTypeText(_ text: String) -> ([String: JSONValue]?, JSONRPCError?) {
        let eventRecord = XCSynthesizedEventRecord(name: "Fast Type")
        let eventPath = XCPointerEventPath(forTextInput: ())
        eventPath.typeText(text, atOffset: 0.0, typingSpeed: 60, shouldRedact: false)
        eventRecord.add(eventPath)

        do {
            try eventRecord.synthesize()
            return (["message": .string("Fast typed: \(text)")], nil)
        } catch {
            return (nil, .serverError("Fast type failed: \(error.localizedDescription)"))
        }
    }
}
