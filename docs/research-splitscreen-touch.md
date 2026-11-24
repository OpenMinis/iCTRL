# iCTRL: split-screen taps on iPhone Duo — research and re-analysis

Date: 2026-11-25. Runner build under test: 1.98.23 (branch `fix/split-screen-coordinates`).
Everything below about the real device is **unverified** until Ethan runs the steps at the end.

## 1. What the 1.98.22 experiments rule out

Seven ways of tapping Ctrip's 机票 in the right pane did nothing:

- XCTest's tap on the ref element, at (329,111).
- auto with orientation 3, at (328,98).
- screen, at (328,98).
- cw, at (580,328).
- ccw, at (98,138).
- screen with touch_scale_x 2, at (656,98).
- auto with touch_scale_x 2, at (656,98).

Every `hit` was 机票, and the window mapping matched 30 text labels.

So the point itself was right, and turning or scaling it does not help.

Correction on the first row: when that run's placement was mapped, the runner never called XCTest's own `XCUIElement.tap()`. `nativeActionsSafe` was false, so the ref went through the same synthesized `fastTap`. "XCTest's own tap" was therefore not actually tried. 1.98.23 adds `touch_space:"xctest"`, which really calls it.

## 2. Root cause (strong hypothesis): the touch went to the other display

An iPhone Duo has **two displays**, and XCTest names them by display ID:

- **Display 1** is the outer, cover panel: 466x678 pt, 1398x2034 px. It is `XCUIScreen.main`.
- **Display 3** is the inner panel: 669x951 pt, 2007x2853 px. It is `XCUIScreen.screens[1]`.

A touch record made with `-[XCSynthesizedEventRecord initWithName:]` or `initWithName:interfaceOrientation:` carries no display ID. testmanagerd then delivers it to the **main** display.

This fits everything we saw:

- The taps "succeed" (`synthesize` returns no error), and nothing happens in the app.
- 466x678 is exactly the cover panel's size. The runner's coordinate space (SpringBoard's `app.frame`, `XCUIScreen.main`) is the cover's.
- Other projects hit the same Duo bug, and so far they report it on the Duo simulator:
  - appium-xcuitest-driver #3161: taps are silently ignored on the unfolded display (iOS 27.2). <https://github.com/appium/appium-xcuitest-driver/issues/3161>
  - Maestro PR #3670: "Without a display id, events go to the main (cover) screen." It fixes this with `initWithName:displayID:interfaceOrientation:` and the display ID of the app's **window**, noting that the application element itself reports display 0. <https://github.com/mobile-dev-inc/Maestro/pull/3670>
  - xhzq233/ios-use PR #39 fixes Duo routing the same way. It takes the display ID from the foreground window snapshot (`displayID` via KVC). It turns the point with the window snapshot's `point:transformedForEventSynthesisFromOrientation:error:`, which is what `XCUICoordinate.screenPoint` uses. It notes that the app's root snapshot "can retain portrait geometry". That matches Ctrip's 375x667 root on our device. <https://github.com/xhzq233/ios-use/pull/39>
  - vory #576: `app.coordinate(withNormalizedOffset:)` taps go to the cover display, while element taps (`button.tap()`) reach the inner display. <https://github.com/matt0975/vory/issues/576>
  - shaman #710 has the display IDs and sizes. Rotation through `XCUIDevice.orientation` has no effect on a Duo. `screens[1]` captures are `cgImage`-sideways (orientation `.right`). <https://github.com/jake-tucker/shaman/issues/710>
  - devicekit-ios PR #82: `XCUIScreen.main` is always display 1, the cover. <https://github.com/mobile-next/devicekit-ios/pull/82>

### One thing that does not fit yet

On the open simulator, those reports say `XCUIScreen.main` captures black. Ethan's screenshot through iCTRL, which uses `XCUIScreen.main`, shows the split screen with Minis and Ctrip.

So on this real device, either the split is on the cover display, or `main` behaves differently from the simulator. 1.98.23 logs both the display list and each app window's display ID, which will settle it.

If the apps really are on the display that `main` captures, the cause is something else. See section 4.

## 3. Checks on the local XCTest binaries (Xcode 27.2 SDK)

These are `strings` on XCUIAutomation, XCTAutomationSupport and XCTestCore.

Present:
- `initWithName:displayID:interfaceOrientation:` and `initWithName:displayID:` on the event record.
- `point:transformedForEventSynthesisFromOrientation:error:`.
- `_resolvedDisplayIDForSnapshot:`.
- The log line `Could not resolve displayID for snapshot %@; falling back to main display`. XCTest's own element taps resolve the display; coordinate taps fall back to main.
- `XCUIScreen` `screens`, `displayID`, `isMainScreen`.
- `_targetProcessID` and `setTargetProcessID:`.
- `_windowID`, `windowContextID`, `XC_kAXXCAttributeWindowContextId`, `XC_kAXXCAttributeWindowDisplayId`, and `XC_kAXXCParameterizedAttributeContextIdForPointWithDisplayId`. Accessibility hit testing is per display.

Not found: a per-event scene identifier. Routing to one scene within a display is the system's normal hit-testing at the point. Nothing shows that testmanagerd delivers only to the focused scene.

## 4. Fixes, most likely first

1. **Route app-aimed taps to the app window's display.** Done in 1.98.23 as `touch_space` `auto`, the default whenever XCTest lists more than one display.
   - For the target app, read its first visible window (`app.windows[i]`, via a raw XCTest snapshot) and take its `displayID`.
   - Turn the app-local point with that window snapshot's `point:transformedForEventSynthesisFromOrientation:error:`.
   - Send it with `initWithName:displayID:interfaceOrientation:`, using the app's `interfaceOrientation`.
   - Sources: Maestro #3670, ios-use #39.
2. **XCTest's own element tap** (`XCUIElement.coordinate(withNormalizedOffset:).tap()`). This resolves the display inside XCTest, and vory #576 reports that element taps reach the inner display. It is in 1.98.23 as `touch_space:"xctest"`, for ref taps only. It is slow, because it waits for the app to idle.
3. **Portrait orientation with the display ID**, as Maestro does, instead of the app's orientation. Not built. Try it if (1) reaches the right display but lands off target.
4. **Screenshots from the app's display** (`XCUIScreen.screens` matched by display ID, drawn upright). Not built, because the current captures already show the split. Needed if the display list shows the apps on display 3 while `main` is 1.
5. **Make the pane focused first** (`activate_app` on the target). This is a cheap side experiment. Nothing found says focus gates synthesized touches.
6. **Fallbacks if XCTest can't reach a split-view app at all:**
   - Ask the user to make the app full screen.
   - Drive the split with SpringBoard gestures.
   - IOHID injection from outside the runner is not available to an XCTest runner on a stock device. It is out of scope.

## 5. What 1.98.23 adds for the experiments

- `touch_space` gains:
  - `display`: always route as in fix 1.
  - `xctest`: fix 2.
  - `auto` now means display routing whenever more than one display exists.
- 🖥 log lines:
  - The display list: ID, main, scale.
  - For each routed tap: screen point, app point, each window with its frame and display, the chosen display and orientation, and the turned point. A failed turn is logged too.
- `device_info.touch_space.displays`, and per app in `app_frames`: `window_display_id`, `windows`, `interface_orientation`.
- `split_probe`, on every tap-like call in split view: both sides' trees are read before and after, and the reply says which app changed (for example `com.openminis.app` unchanged, `ctrip.com` changed). The `🪟 … split probe` log line says the same. This closes the "was Minis touched?" gap. It costs a few hundred ms per tap in split view only.

## 6. Steps for Ethan (1.98.23, same split: Minis left, Ctrip right)

1. Send `device_info`, specifically:
   - `touch_space.displays`
   - `app_frames[*].window_display_id` and `windows`
2. Default `auto`: `find_element 机票` and then `tap{ref}`. Send:
   - the reply's `touch` and `split_probe`
   - `logs{text:"🖥"}`
3. If it does not open: `config{touch_space:"xctest"}`, then `tap{ref}` again. Send the reply and `split_probe`.
4. Then `config{touch_space:"auto"}` to restore the default.
5. Optional: `activate_app{bundle_id:"ctrip.com"}`, then step 2 again.
6. Full-screen control: Ctrip alone, `auto`, tap 机票.

## 7. Not verified

- Every claim about the real device. The cited reports are on the Duo **simulator** (Xcode 27.1–27.2).
- Whether Ethan's split is on display 1 or 3.
- Whether `point:transformedForEventSynthesisFromOrientation:error:` returns an object or a struct here. Both are handled; the log says if the turn failed.
- appium #3161 reports element taps also failing when unfolded. vory and shaman report them working. The difference is unexplained.
- The Apple docs pages for `XCUIScreen.screens` and `main` could not be read through the fetcher. They exist at <https://developer.apple.com/documentation/xcuiautomation/xcuiscreen/screens> and <https://developer.apple.com/documentation/xcuiautomation/xcuiscreen/main>.
- No Apple documentation or WWDC session covers XCTest and split view or multiple scenes. None was found.


---

## 8. Update after the 1.98.23 device run (full screen, Ctrip alone on the inner panel)

### What the run showed

- `displays`: `[{display_id 2, main}, {display_id 1}]`.
  - The `display_id:true` in the reply was a reporting bug: NSNumber(1) bridged to Bool. Fixed in 1.98.24.
  - So on this real device, **main is display 2**, and Ctrip is on it. This differs from the simulator reports, where main is the cover.
- `UIScreen` bounds 871x669, native 2007x2613.
- `auto` (display routing) sent `display 2`, `orientation 3`, at (234,99).
  - The window-snapshot turn failed ("no point returned").
  - **Ctrip did not react.**
- `touch_space:"xctest"` used `XCUIElement.coordinate(0.5,0.5).tap()` and **Ctrip opened 机票**: labels went from 11 to 3.

### Conclusion so far

The display ID was not what was missing: our record already named display 2, the same as main. In full screen, on this device, the runner's synthesized touches are dropped and XCTest's own tap is delivered.

What XCTest's tap adds beyond our record is not yet confirmed. Candidates, from the selectors present in XCUIAutomation:

1. **The point.** XCTest sends `XCUICoordinate.screenPoint`, turned for synthesis from the app's interface orientation (3 here). Our display-mode record fell back to the untransformed screen point when the turn failed.
   - The hand-turned cw/ccw tries on 1.98.22 used the 466x678 screen size from the earlier split session. They were **not** a valid test of a turn on this 871x669 panel.
2. **The target process.** XCTest's event target has `_targetProcessID` / `setTargetProcessID:`. Our records never set it.
3. **The path.** Element taps go through `_dispatchEventWithEventBuilder:eventSynthesizer:withSnapshot:applicationSnapshot:process:error:` and `XCUIDevice.eventSynthesizer synthesizeEvent:completion:`. Ours go through `synthesizeWithError:`.

### 1.98.24

- **EventTracer** (`iCTRLUITests/EventTracer.m`) wraps:
  - `initWithName:displayID:interfaceOrientation:` and `initWithName:interfaceOrientation:`
  - `initForTouchAtPoint:offset:` and `moveToPoint:atOffset:`
  - `synthesizeWithError:`
  - the event synthesizer's `synthesizeEvent:completion:`

  It logs each one's arguments, plus the record's name, displayID, interfaceOrientation and targetProcessID, and the number of paths. The log lines start with 🧬. One XCTest tap and one runner tap, side by side, answer question 1 directly.
- **Display routing** (`touch_space:"display"`) now:
  - uses XCTest's own `screenPoint`, from a coordinate anchored on the app's window at the app point;
  - sets `targetProcessID` to the app's pid;
  - logs the window-snapshot turn's failure: the error, the return type and the class.
- **Default `auto` on a device with more than one display uses XCTest's own taps:**
  - element taps for refs, `find_and_tap` and `tap_element`;
  - SpringBoard-anchored `XCUICoordinate` tap, double tap, press, and press-drag for points, swipes and key taps.

  Quiescence waits are already disabled (QuiescenceDisabler), so the cost is the element resolution, not idle waits. Single-display devices keep the synthesized path.
- **`touch_may_be_dropped: true`**, plus a hint to switch to `xctest`, whenever a synthesized tap is followed by no screen change.
- Still not done: continuous drag paths (`drag{points}`) stay synthesized, because XCTest has no multi-point drag.

### Steps for the assistant on the device (1.98.24)

1. **Full screen, Ctrip:** in `auto`, `find_element 机票` then `tap{ref}`. Expect a jump, `touch.space = "xctest"`, and 🧬 lines for XCTest's record.
2. Same screen, after going back: `config{touch_space:"display"}` then `tap{ref}`. Send `logs{text:"🧬"}` and `logs{text:"🖥"}`. This compares our record, now with screenPoint and pid, against XCTest's.
3. **Split view (Minis left, Ctrip right):** `config{touch_space:"auto"}`, then `tap{ref}` on 机票. Send `split_probe`, which should show Ctrip changed and Minis unchanged.
4. Coordinate taps in split view: `tap{x,y}` inside Ctrip's pane, with `bundle_id:"ctrip.com"`. Send `split_probe`.

### Still unverified

- Everything in 1.98.24 on the device.
- Whether a SpringBoard-anchored XCTest coordinate reaches an app in split view, given the vory report that app-anchored coordinates went to the cover on the simulator. On this device main is the panel the apps are on, so it should.
- Speed of element taps on heavy apps.
