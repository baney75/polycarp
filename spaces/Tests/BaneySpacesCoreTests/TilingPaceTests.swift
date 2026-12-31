import XCTest
@testable import BaneySpacesCore

/// spec/tiling-speed.md R-TS4 and R-TS5: a look never waits on a settle, and a frame on its way isn't asked twice.
final class TilingPaceTests: XCTestCase {
    private func engine(_ ids: [WindowID]) -> (TilingEngine, TilingShot) {
        var e = TilingEngine()
        var o = TilingOptions()
        o.everywhere = true
        e.apply(o)
        let windows = ids.map { TilingWindow(id: $0, pid: 7, bundle: "app", workspace: 1, frame: CGRect(x: 40, y: 60, width: 700, height: 500)) }
        return (e, TilingShot(windows: windows, shown: [1: .init(display: "D1", area: CGRect(x: 0, y: 25, width: 1728, height: 1050))], focused: nil))
    }

    func testCase16ASettleReportsOnlyTheWindowsItsWriteStillHolds() {
        var w = TilingWrites()
        let a = w.wrote([1, 2]), b = w.wrote([1])
        XCTAssertEqual(w.own([1, 2], a), [2])
        XCTAssertEqual(w.own([1], b), [1])
        w.done([1, 2], a)
        XCTAssertEqual(w.own([1], b), [1], "A's end leaves B's window to B")
        w.done([1], b)
        XCTAssertEqual(w.own([1], b), [])
    }

    func testCase17AFrameInFlightIsNotAskedAgain() throws {
        var (e, shot) = engine([1])
        let first = e.plan(shot)
        XCTAssertEqual(first.count, 1)
        e.flying([1])
        XCTAssertEqual(e.plan(shot), [], "the same target, still on its way")
        e.grounded([1])
        XCTAssertEqual(e.plan(shot).count, 1, "asked again once its settle ended")
    }

    func testCase18AnotherTargetIsAskedAtOnce() throws {
        var (e, shot) = engine([1])
        _ = e.plan(shot)
        e.flying([1])
        shot.windows.append(TilingWindow(id: 2, pid: 7, bundle: "app", workspace: 1, frame: CGRect(x: 40, y: 60, width: 700, height: 500)))
        let moves = e.plan(shot)
        XCTAssertTrue(moves.contains { $0.id == 1 }, "window 1's tile halved: a new target")
        XCTAssertTrue(moves.contains { $0.id == 2 })
    }

    func testCase19And20LandingOrATouchEndsTheFlight() throws {
        for end in ["landed", "touched"] {
            var (e, shot) = engine([1])
            _ = e.plan(shot)
            e.flying([1])
            if end == "landed" { _ = e.landed([1: shot.windows[0].frame]) } else { e.touched(1) }
            XCTAssertEqual(e.plan(shot).count, 1, end)
        }
    }

    /// Review of #863, first-F1: settle A, still watching window 1 after key 2 asked it for another target, must not
    /// grade A's frame against B's target (it learned a minimum 1728 wide from a half tile).
    func testAnOldSettleNeverGradesANewerTarget() throws {
        var (e, shot) = engine([1])
        let a = try XCTUnwrap(e.plan(shot).first)
        e.flying([1])
        shot.windows.append(TilingWindow(id: 2, pid: 7, bundle: "app", workspace: 1, frame: CGRect(x: 40, y: 60, width: 700, height: 500)))
        let b = try XCTUnwrap(e.plan(shot).first { $0.id == 1 })
        XCTAssertNotEqual(a.to, b.to)
        XCTAssertFalse(e.landed([1: a.to], targets: [1: a.to]), "A's frame, B's target: nothing learned")
        XCTAssertNil(e.minimums[1])
        XCTAssertTrue(e.asked[1]?.flying == false || e.asked[1]?.target == b.to)
    }

    /// The other half of first-F1: a write owns its windows from its start, so A's settle gives window 1 up as soon as B
    /// begins, before B returns.
    func testAWriteOwnsItsWindowsFromItsStart() {
        var w = TilingWrites()
        let a = w.wrote([1, 2])
        _ = w.wrote([1])
        XCTAssertEqual(w.own([1, 2], a), [2])
    }

    /// Review of #863, second-F6: a window late on its second try, skipped by a plan during its flight, must get the
    /// look that plan didn't give it when its settle finds it short.
    func testAWindowHeldBackInFlightIsLookedAtAgainIfItLandsShort() throws {
        var (e, shot) = engine([1])
        let m = try XCTUnwrap(e.plan(shot).first)
        e.grounded([1])
        _ = e.landed([1: shot.windows[0].frame])
        XCTAssertEqual(e.plan(shot).first?.to, m.to, "asked a second time")
        e.flying([1])
        XCTAssertEqual(e.plan(shot), [], "held back in flight")
        XCTAssertTrue(e.landed([1: shot.windows[0].frame], targets: [1: m.to]), "it never moved: a look is owed")
        XCTAssertEqual(e.plan(shot).first?.to, m.to, "and that look asks it a third time")
    }

    /// Review of #863, second-F5: a plan that held a window back wrote something in effect; its rounding count stands.
    func testAPlanThatHeldAWindowBackKeepsTheRoundingCount() throws {
        var (e, shot) = engine([1])
        _ = e.plan(shot)
        e.flying([1])
        e.roundings[1] = 2
        XCTAssertEqual(e.plan(shot), [])
        XCTAssertEqual(e.roundings[1], 2)
    }

    /// Review of #863 round 2, second-F2: a tab that takes the place of a window in flight is not in flight itself, since
    /// no settle watches its id; it gets its tile.
    func testATabThatTakesAFlyingWindowsPlaceIsAskedForItsTile() throws {
        var (e, shot) = engine([1])
        let m = try XCTUnwrap(e.plan(shot).first)
        e.flying([1])
        shot.windows = [TilingWindow(id: 2, pid: 7, bundle: "app", workspace: 1, frame: shot.windows[0].frame)]
        let moves = e.plan(shot)
        XCTAssertEqual(moves.first?.id, 2)
        XCTAssertEqual(moves.first?.to, m.to)
    }

    /// Review of #863 round 2: the settle grades before it grounds (grounding first erased that a plan held a window
    /// back, first-F1), and a write a switch cut off looks again shortly, not at once (second-F3).
    func testTheSettleGradesFirstAndACutWriteWaits() throws {
        let code = try SourceText.code("Sources/BaneySpaces/Tiling.swift")
        let settle = try XCTUnwrap(code.range(of: "private func settle(")).lowerBound
        let after = try XCTUnwrap(code.range(of: "private func ready()", range: settle..<code.endIndex)).lowerBound
        let body = String(code[settle..<after])
        let graded = try XCTUnwrap(body.range(of: "self.engine.landed(now, targets: targets, reached: state.reached)"))
        let grounded = try XCTUnwrap(body.range(of: "self.engine.grounded(ids.subtracting(now.keys))"))
        XCTAssertLessThan(graded.lowerBound, grounded.lowerBound)
        let write = try XCTUnwrap(code.range(of: "private func write(")).lowerBound
        let wbody = String(code[write..<settle])
        XCTAssertFalse(wbody.contains("self.again = true"), "a cut write must not loop back at once")
        XCTAssertTrue(wbody.contains("else if cut { self.lookSoon(0.03) }"))
    }

    /// Cases 13 to 15, the wiring: tiling is busy only while it asks or writes. The ratchet: a settle that holds `busy`
    /// again (the 2026-11-26 lag, up to 600 ms behind each key) fails here.
    func testCases13To15ASettleNeverHoldsTheNextLook() throws {
        let code = try SourceText.code("Sources/BaneySpaces/Tiling.swift")
        let settle = try XCTUnwrap(code.range(of: "private func settle(")).lowerBound
        let after = try XCTUnwrap(code.range(of: "private func ready()", range: settle..<code.endIndex)).lowerBound
        let body = String(code[settle..<after])
        XCTAssertFalse(body.contains("ready()"), "the settle must not end the busy time")
        XCTAssertFalse(body.contains("busy"), "the settle must not touch busy")
        let write = try XCTUnwrap(code.range(of: "private func write(")).lowerBound
        let wbody = String(code[write..<settle])
        let r = try XCTUnwrap(wbody.range(of: "self.ready()")), s = try XCTUnwrap(wbody.range(of: "self.settle("))
        XCTAssertLessThan(r.lowerBound, s.lowerBound, "the write's return ends the busy time, before the settle starts")
        XCTAssertTrue(wbody.contains("if again { self.look() }"), "a look asked meanwhile runs at the write's return")
    }

    func testAnAsyncBounceAfterSettleLearnsMinimumAndSolvesNeighborInOnePass() throws {
        var (e, shot) = engine([1, 2])
        let first = e.plan(shot)
        let w1Target = try XCTUnwrap(first.first { $0.id == 1 }?.to)
        let w2Target = try XCTUnwrap(first.first { $0.id == 2 }?.to)
        e.flying([1, 2])
        // Electron accepts AXSize synchronously and reports target during settle.
        XCTAssertFalse(e.landed([1: w1Target, 2: w2Target], targets: [1: w1Target, 2: w2Target]))
        // 60 ms later, Electron clamps window 1 wider by 120 pt in place.
        let bounced = CGRect(x: w1Target.minX, y: w1Target.minY, width: w1Target.width + 120, height: w1Target.height)
        shot.windows[0].frame = bounced
        shot.windows[1].frame = w2Target
        let next = e.plan(shot)
        XCTAssertEqual(e.minimums[1]?.width, bounced.width, "async bounce is learned as minimum width")
        XCTAssertFalse(next.contains { $0.id == 1 }, "must not re-write the rejected target onto the bounced window")
        let w2Next = try XCTUnwrap(next.first { $0.id == 2 }?.to, "neighbor adjusts in the same pass")
        XCTAssertLessThan(w2Next.width, w2Target.width)
    }

    func testLateWaitPollsAtFrameRateFirstThenBacksOff() {
        XCTAssertEqual(TileCauses.lateWait(looks: 0), 0.016)
        XCTAssertEqual(TileCauses.lateWait(looks: 5), 0.016)
        XCTAssertEqual(TileCauses.lateWait(looks: 6), 0.05)
        XCTAssertEqual(TileCauses.lateWait(looks: 10), 0.1)
    }

    func testNativeTabSwapToleratesTabBarAndGridDeltasAndGroupedStayingCountsMembers() throws {
        var (e, shot) = engine([1, 2])
        let first = e.plan(shot)
        let w1Tile = try XCTUnwrap(first.first { $0.id == 1 }?.to)
        let w2Tile = try XCTUnwrap(first.first { $0.id == 2 }?.to)
        shot.windows[0].frame = w1Tile
        shot.windows[1].frame = w2Tile
        _ = e.plan(shot)
        // Native tab 3 replaces tab 1 with a 4 pt cell-grid width delta and 24 pt tab-bar height delta.
        let tab3Frame = CGRect(x: w1Tile.minX + 2, y: w1Tile.minY, width: w1Tile.width - 4, height: w1Tile.height - 24)
        shot.windows[0] = TilingWindow(id: 3, pid: 7, bundle: "app", workspace: 1, frame: tab3Frame)
        _ = e.plan(shot)
        XCTAssertEqual(e.windows(of: 1), [3, 2], "native tab with slight grid/tab-bar delta takes window 1's slot")
        XCTAssertEqual(e.tile(of: 3), w1Tile, "new tab keeps the replaced tile instead of reshuffling")
        // Frames outside tabNear's tolerance (e.g. 50 pt height delta) do not swap into the old slot.
        let farFrame = CGRect(x: w1Tile.minX + 20, y: w1Tile.minY, width: w1Tile.width - 20, height: w1Tile.height - 50)
        var (eFar, shotFar) = engine([1, 2])
        let firstFar = eFar.plan(shotFar)
        shotFar.windows[0].frame = try XCTUnwrap(firstFar.first { $0.id == 1 }?.to)
        shotFar.windows[1].frame = try XCTUnwrap(firstFar.first { $0.id == 2 }?.to)
        _ = eFar.plan(shotFar)
        shotFar.windows[0] = TilingWindow(id: 9, pid: 7, bundle: "app", workspace: 1, frame: farFrame)
        _ = eFar.plan(shotFar)
        XCTAssertNotEqual(eFar.tile(of: 9), w1Tile, "unrelated frame far outside tabNear tolerance must not hijack the old slot")
        // Grouped windows (both front and hidden tabs) count in staying(after:).
        XCTAssertEqual(e.run(.group, on: 1, focused: 3), .changed)
        XCTAssertEqual(e.run(.join(.left), on: 1, focused: 2), .changed)
        XCTAssertEqual(e.staying(after: [3])[1], 1, "staying counts hidden group member when front tab leaves")
        XCTAssertEqual(e.staying(after: [2])[1], 1, "staying counts front group member when hidden tab leaves")
    }

    func testEnhancedUIHoldIsOffMainAndBatchedScanRunsInWindowsAll() throws {
        let windows = try SourceText.code("Sources/BaneySpaces/Windows.swift")
        let hold = try XCTUnwrap(SourceText.block(after: "enum EnhancedUI", in: windows))
        XCTAssertFalse(hold.contains("DispatchQueue.main"), "EnhancedUI restore must never block the main thread")
        XCTAssertTrue(hold.contains("attributeUnsupported"), "unsupported apps must be cached")
        let focus = try XCTUnwrap(SourceText.block(after: "func focus() -> Bool", in: windows))
        XCTAssertFalse(focus.contains("AXUIElementSetMessagingTimeout(element, 0)"), "focus must not reset AX timeout to 6s default")
        let all = try XCTUnwrap(SourceText.block(after: "static func all(asking apps: Set<pid_t>)", in: windows))
        XCTAssertTrue(all.contains("scanAttributes(") && windows.contains("AXUIElementCopyMultipleAttributeValues"),
                      "Windows.all must batch per-window attributes in one AX round-trip")
        let spaces = try SourceText.code("Sources/BaneySpaces/Spaces.swift")
        let restore = try XCTUnwrap(SourceText.block(after: "func restoreAll()", in: spaces))
        XCTAssertTrue(restore.contains("EnhancedUI.restoreAll()"), "quit must restore any held AXEnhancedUserInterface")
        XCTAssertTrue(hold.contains("knownOff") && hold.contains("restoreEpoch"),
                      "EnhancedUI must cache false attributes and guard against restore races")
        XCTAssertTrue(all.contains("guard isResponsive(pid) else { truncated = true; break }") && all.contains("if incomplete { a.answered = false }"),
                      "Windows.all must stop after a PID times out and mark the truncated answer incomplete")
        let focused = try XCTUnwrap(SourceText.block(after: "static func focusedPid() -> pid_t?", in: windows))
        XCTAssertFalse(focused.contains("AXUIElementSetMessagingTimeout("),
                       "focusedPid must not mutate the process-wide system AX messaging timeout")
        let standard = try XCTUnwrap(SourceText.block(after: "static func standardIDs(of pid: pid_t)", in: windows))
        XCTAssertTrue(standard.contains("err == .cannotComplete || err == .apiDisabled { break }"),
                      "standardIDs must stop looping after a timeout")
    }

    func testBringHomeSamplesVisibilityOnlyAfterTheFirstNonHiddenTarget() throws {
        let code = try SourceText.code("Sources/BaneySpaces/Spaces.swift")
        let home = try XCTUnwrap(SourceText.block(after: "private func bringHome(", in: code))
        XCTAssertTrue(home.contains("lazy var coverage = Windows.coverage(screens: screens)"))
        XCTAssertEqual(home.components(separatedBy: "coverage.").count - 1, 2, "Only the filter should force the sample")
        let filter = try XCTUnwrap(SourceText.block(after: "let exposed = targets.filter", in: home))
        let hidden = try XCTUnwrap(filter.range(of: "if NSRunningApplication(processIdentifier: w.pid)?.isHidden == true { return true }"))
        let visible = try XCTUnwrap(filter.range(of: "return !coverage.inSight.contains(w.pid) && !coverage.covers("))
        XCTAssertLessThan(hidden.lowerBound, visible.lowerBound)
    }

    func testSwitchUnblocksTilingBeforeParkAndGuardsDormantAndConceal() throws {
        let spaces = try SourceText.code("Sources/BaneySpaces/Spaces.swift")
        let tilingView = try SourceText.code("Sources/BaneySpaces/TilingView.swift")
        XCTAssertTrue(tilingView.contains("!switching || parking"), "tilingView must open while leaving windows park")
        XCTAssertTrue(spaces.contains("Window.gate.set(shut: switching && !parking)"),
                      "updateGate must open Window.gate during parking")
        let finish = try XCTUnwrap(SourceText.block(after: "private func finish()", in: spaces))
        let swOff = try XCTUnwrap(finish.range(of: "switching = false"))
        let pkOff = try XCTUnwrap(finish.range(of: "parking = false"))
        XCTAssertLessThan(swOff.lowerBound, pkOff.lowerBound, "finish() must clear switching before parking so Window.gate never flashes shut")
        let apply = try XCTUnwrap(SourceText.block(after: "private func apply(", in: spaces))
        let parkFlag = try XCTUnwrap(apply.range(of: "parking = true"))
        let settled = try XCTUnwrap(apply.range(of: "onSettled()"))
        let parkCall = try XCTUnwrap(apply.range(of: "park(how,"))
        XCTAssertLessThan(parkFlag.lowerBound, settled.lowerBound)
        XCTAssertLessThan(settled.lowerBound, parkCall.lowerBound, "target workspace must tile before previous workspace parks")
        XCTAssertTrue(apply.contains("if !switchQueued"), "done() must skip tiling an intermediate workspace when another switch is queued")
        let full = try XCTUnwrap(SourceText.block(after: "private func fullScreen(among ids: [WindowID])", in: spaces))
        XCTAssertFalse(full.contains("Windows.serverWindows()"), "fullScreen must reuse the refresh snapshot instead of rescanning WindowServer")
        let conceal = try XCTUnwrap(SourceText.block(after: "private func conceal(", in: spaces))
        XCTAssertTrue(conceal.contains("self.isCurrent(gen: gen)"), "off-main conceal restore must re-check generation before AX writes")
        XCTAssertTrue(conceal.contains("Spaces.axQueue.async"), "delayed conceal restore must run off main without cutting WriteGate")
        XCTAssertTrue(spaces.contains("destroyedIDs.insert(id)"), "kAXUIElementDestroyed must record destroyed window IDs")
        XCTAssertTrue(spaces.contains("if !destroyedIDs.contains(id) { dormant[id]"), "destroyed windows must not enter dormant and defeat close-fill")
        XCTAssertTrue(spaces.contains("if let d = dormant.removeValue(forKey: id)"), "returning windows must unconditionally clear dormant")
        let moves = try SourceText.code("Sources/BaneySpaces/WindowMoves.swift")
        let targets = try XCTUnwrap(SourceText.block(after: "static func targets(", in: moves))
        XCTAssertTrue(targets.contains("Windows.isResponsive(w.pid)"), "WindowMoves.targets must skip benched apps even when WindowServer reports bounds")
        let settle = try XCTUnwrap(SourceText.block(after: "static func settle(", in: moves))
        let immediate = try XCTUnwrap(settle.range(of: "if settling.look(bounds(of: ids)"))
        let timer = try XCTUnwrap(settle.range(of: "Timer.scheduledTimer"))
        XCTAssertLessThan(immediate.lowerBound, timer.lowerBound, "settle must check immediately before starting a timer")
    }

    func testThePlanStartsAnyFrameWriteBeforeUpdatingBordersAndStrips() throws {
        let code = try SourceText.code("Sources/BaneySpaces/Tiling.swift")
        let look = try XCTUnwrap(SourceText.block(after: "func look()", in: code))
        let write = try XCTUnwrap(look.range(of: "write(go,"))
        let publish = try XCTUnwrap(look.range(of: "onChange()"))
        XCTAssertLessThan(write.lowerBound, publish.lowerBound)
        let writable = try XCTUnwrap(SourceText.block(after: "if !go.isEmpty", in: look))
        XCTAssertTrue(writable.contains("write(go,"))
        XCTAssertFalse(writable.contains("onChange()") || writable.contains("drawStrips()"))
        XCTAssertTrue(look.filter { !$0.isWhitespace }.hasSuffix("}onChange()drawStrips()}"),
                      "Empty and all-silent plans still redraw once.")
    }
}
