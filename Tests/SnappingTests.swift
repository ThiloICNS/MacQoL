import Cocoa

/// Where windows go and which window a shortcut means, on made-up frames. Moves no window.
func testSnapping() {
    // MARK: Zone geometry tiles the visible frame exactly (even and odd sizes, and a second display's origin)
    for v in [CGRect(x: 0, y: 0, width: 1440, height: 875), CGRect(x: 1440, y: 25, width: 2561, height: 1417)] {
        func f(_ z: SnapZone) -> CGRect { z.targetAppKitFrame(in: v) }
        let tag = "\(Int(v.width))×\(Int(v.height))@\(Int(v.minX))"
        check("\(tag): thirds tile the width", f(.leftThird).minX == v.minX && f(.leftThird).maxX == f(.centerThird).minX
              && f(.centerThird).maxX == f(.rightThird).minX && f(.rightThird).maxX == v.maxX)
        check("\(tag): two-thirds = third + third", f(.leftTwoThirds) == f(.leftThird).union(f(.centerThird))
              && f(.rightTwoThirds) == f(.centerThird).union(f(.rightThird)))
        check("\(tag): top/bottom halves tile the height", f(.bottomHalf).minY == v.minY && f(.bottomHalf).maxY == f(.topHalf).minY
              && f(.topHalf).maxY == v.maxY && f(.topHalf).width == v.width)
        check("\(tag): quarters tile the screen", f(.topLeftQuarter).union(f(.topRightQuarter)).union(f(.bottomLeftQuarter)).union(f(.bottomRightQuarter)) == v
              && f(.topLeftQuarter).maxX == f(.topRightQuarter).minX && f(.bottomLeftQuarter).maxY == f(.topLeftQuarter).minY)
        check("\(tag): every zone full height or a half", [SnapZone.leftThird, .centerThird, .rightThird, .leftTwoThirds, .rightTwoThirds].allSatisfy { f($0).height == v.height })
    }

    // MARK: Cycling
    check("first press: half", SnapZone.cycled(.leftHalf, last: nil, windowUnchanged: false) == .leftHalf)
    check("½ → ⅔", SnapZone.cycled(.leftHalf, last: .leftHalf, windowUnchanged: true) == .leftTwoThirds)
    check("⅔ → ⅓", SnapZone.cycled(.leftHalf, last: .leftTwoThirds, windowUnchanged: true) == .leftThird)
    check("⅓ → ½", SnapZone.cycled(.leftHalf, last: .leftThird, windowUnchanged: true) == .leftHalf)
    check("right side cycles the same way", SnapZone.cycled(.rightHalf, last: .rightHalf, windowUnchanged: true) == .rightTwoThirds)
    check("window moved or resized since: back to half", SnapZone.cycled(.leftHalf, last: .leftTwoThirds, windowUnchanged: false) == .leftHalf)
    check("other side's zone: half", SnapZone.cycled(.rightHalf, last: .leftTwoThirds, windowUnchanged: true) == .rightHalf)
    check("app that clamped ⅔ still reaches ⅓ (goes by the last zone, not the size)", SnapZone.cycled(.leftHalf, last: .leftTwoThirds, windowUnchanged: true) == .leftThird)
    check("non-cycling zone stays put", SnapZone.cycled(.topHalf, last: .topHalf, windowUnchanged: true) == .topHalf)
    // Whether a repeated press counts as a repeat (Quartz frames)
    let halfTarget = CGRect(x: 0, y: 25, width: 720, height: 850)
    let preSnap = CGRect(x: 300, y: 120, width: 900, height: 600)
    check("repeat: window settled at the target", AccessibilityHelper.isStillAtLastSnap(halfTarget, settled: halfTarget, target: halfTarget))
    check("repeat: async app hadn't settled when recorded, now at the target", AccessibilityHelper.isStillAtLastSnap(halfTarget, settled: preSnap, target: halfTarget))
    let clamped = CGRect(x: 0, y: 25, width: 800, height: 850)
    check("repeat: app clamped the size, still where it settled", AccessibilityHelper.isStillAtLastSnap(clamped, settled: clamped, target: CGRect(x: 0, y: 25, width: 480, height: 850)))
    check("no repeat: moved away since", !AccessibilityHelper.isStillAtLastSnap(CGRect(x: 200, y: 100, width: 720, height: 850), settled: halfTarget, target: halfTarget))
    check("no repeat: resized by hand since", !AccessibilityHelper.isStillAtLastSnap(CGRect(x: 0, y: 25, width: 600, height: 850), settled: halfTarget, target: halfTarget))

    // MARK: Which window a keyboard command acts on: use / fall back / stop
    typealias Lookup = AccessibilityHelper.WindowLookup<String>
    var asked: [String] = []
    func source(_ name: String, _ result: Lookup) -> (name: String, find: () -> Lookup) {
        (name: name, find: { asked.append(name); return result })
    }
    let ineligible: (String) -> String? = { $0.hasPrefix("panel") ? "AXDialog" : nil }
    func resolve(_ focused: Lookup, _ main: Lookup, _ front: Lookup) -> (window: String?, foundBy: String?, notes: [String]) {
        asked = []
        return AccessibilityHelper.resolveWindow([source("focused", focused), source("main", main), source("front", front)], ineligibility: ineligible)
    }
    var r = resolve(.window("doc"), .window("other"), .window("front"))
    check("focused window used, nothing else asked", r.window == "doc" && r.foundBy == "focused" && asked == ["focused"] && r.notes.isEmpty)
    r = resolve(.window("panel"), .window("doc"), .window("front"))
    check("focused panel/dialog: stop, never a window behind it", r.window == nil && asked == ["focused"] && r.notes == ["focused can't be moved and resized (AXDialog)"])
    r = resolve(.none("error -25212"), .window("doc"), .window("front"))
    check("no focused window reported: main window", r.window == "doc" && r.foundBy == "main" && asked == ["focused", "main"] && r.notes == ["focused: error -25212"])
    r = resolve(.none("error -25204"), .none("none reported"), .window("front"))
    check("neither reported: front window on screen", r.window == "front" && r.foundBy == "front" && asked == ["focused", "main", "front"])
    r = resolve(.none("error -25212"), .window("panel"), .window("front"))
    check("main window ineligible: stop too", r.window == nil && asked == ["focused", "main"])
    r = resolve(.unresponsive("no answer within 1.0 s"), .window("doc"), .window("front"))
    check("app not answering: stop without asking again", r.window == nil && asked == ["focused"] && r.notes == ["focused: no answer within 1.0 s"])
    r = resolve(.none("e1"), .none("e2"), .none("none on screen"))
    check("nothing anywhere: no window, every reason noted", r.window == nil && r.foundBy == nil && r.notes == ["focused: e1", "main: e2", "front: none on screen"])

    // MARK: Title-bar double-click: restore only a maximized window (Quartz frames, visible frame below a 39 pt menu bar)
    typealias State = AccessibilityHelper.SavedWindowState
    let vis = CGRect(x: 0, y: 39, width: 1722, height: 1130)
    let small = CGRect(x: 300, y: 200, width: 900, height: 700)
    let leftHalfFrame = CGRect(x: 0, y: 39, width: 861, height: 1130)
    func restores(_ current: CGRect, _ saved: State?, visible: CGRect = vis) -> Bool {
        AccessibilityHelper.doubleClickRestores(current: current, visible: visible, saved: saved)
    }
    let afterHalf = AccessibilityHelper.stateAfterChange(nil, from: small, applied: leftHalfFrame, maximized: false, visible: vis)
    check("⌃⌥← from a small window records it", afterHalf == State(originalFrame: small, appliedFrame: leftHalfFrame, screenVisibleQuartz: vis, appliedIsMaximized: false))
    check("snapped half: double-click maximizes", !restores(leftHalfFrame, afterHalf))
    let twoThirds = CGRect(x: 0, y: 39, width: 1148, height: 1130)
    check("snapped ⅔: maximizes", !restores(twoThirds, AccessibilityHelper.stateAfterChange(nil, from: small, applied: twoThirds, maximized: false, visible: vis)))
    let quarter = CGRect(x: 861, y: 604, width: 861, height: 565)
    check("snapped quarter: maximizes", !restores(quarter, AccessibilityHelper.stateAfterChange(nil, from: small, applied: quarter, maximized: false, visible: vis)))
    check("filling the visible frame: restores (even with nothing saved)", restores(vis, nil) && restores(vis, afterHalf))
    let limited = CGRect(x: 0, y: 39, width: 1400, height: 1130) // an app with a maximum width
    let limitedMax = State(originalFrame: small, appliedFrame: limited, screenVisibleQuartz: vis, appliedIsMaximized: true)
    check("maximize the app limited: restores", restores(limited, limitedMax))
    check("same frame but from a snap, not a maximize: maximizes", !restores(limited, State(originalFrame: small, appliedFrame: limited, screenVisibleQuartz: vis, appliedIsMaximized: false)))
    check("applied frame unknown after a display change: maximizes", !restores(limited, State(originalFrame: small, appliedFrame: .null, screenVisibleQuartz: vis, appliedIsMaximized: true)))
    check("maximized on another display: maximizes here", !restores(limited, limitedMax, visible: CGRect(x: 1722, y: 0, width: 2560, height: 1415)))
    // Double-click maximize, then ⌃⌥←, then double-click again: the snap clears the maximize flag
    let maxThenHalf = AccessibilityHelper.stateAfterChange(State(originalFrame: small, appliedFrame: vis, screenVisibleQuartz: vis, appliedIsMaximized: true),
                                                             from: vis, applied: leftHalfFrame, maximized: false, visible: vis)
    check("max → ⌃⌥← → double-click maximizes, original kept", !restores(leftHalfFrame, maxThenHalf) && maxThenHalf?.originalFrame == small)
    check("⌃⌥↑ (a maximize snap) is restored by double-click", restores(limited, AccessibilityHelper.stateAfterChange(afterHalf, from: leftHalfFrame, applied: limited, maximized: true, visible: vis)))
    check("first snap from a maximized window saves nothing", AccessibilityHelper.stateAfterChange(nil, from: vis, applied: leftHalfFrame, maximized: false, visible: vis) == nil)

    // MARK: "Still as MacQoL left it" also accepts the frame MacQoL asked for (Firefox reports its size late)
    let wanted = CGRect(x: 0, y: 39, width: 861, height: 1130)
    let stale = State(originalFrame: small, appliedFrame: CGRect(x: 300, y: 200, width: 900, height: 700), screenVisibleQuartz: vis,
                      appliedIsMaximized: false, requestedFrame: wanted)
    check("late-reporting app: at the requested frame counts as unchanged", AccessibilityHelper.isStillAsLeft(current: wanted, state: stale))
    check("…as does the settled frame", AccessibilityHelper.isStillAsLeft(current: stale.appliedFrame, state: stale))
    check("resized by hand since: neither", !AccessibilityHelper.isStillAsLeft(current: CGRect(x: 0, y: 39, width: 600, height: 1130), state: stale))
    check("after a display change (nothing known): changed", !AccessibilityHelper.isStillAsLeft(current: wanted,
          state: State(originalFrame: small, appliedFrame: .null, screenVisibleQuartz: vis, appliedIsMaximized: false, requestedFrame: nil)))
    let afterLateSnap = AccessibilityHelper.stateAfterChange(stale, from: wanted, applied: wanted, requested: wanted, maximized: false, visible: vis)
    check("snapping again right away keeps the original size", afterLateSnap?.originalFrame == small)
}
