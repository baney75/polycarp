import XCTest
@testable import BaneySpacesCore

final class ScanCheckTests: XCTestCase {
    func testParkingSkipsFrameIPCButHonorsMinimizeAndTimeout() {
        var reads = 0
        let frame = CGRect(x: 8, y: 40, width: 700, height: 920)
        let other = frame.offsetBy(dx: 200, dy: 0)
        func fallback() -> CGRect { reads += 1; return other }
        for _ in 0..<50 {
            XCTAssertEqual(ScanCheck.parkingFrame(minimized: false, responsive: true, bounds: frame, fallback: fallback()), frame)
        }
        XCTAssertNil(ScanCheck.parkingFrame(minimized: true, responsive: true, bounds: frame, fallback: fallback()))
        XCTAssertNil(ScanCheck.parkingFrame(minimized: false, responsive: false, bounds: frame, fallback: fallback()))
        XCTAssertEqual(reads, 0)
        for missing in [nil, CGRect.zero, .infinite] {
            XCTAssertEqual(ScanCheck.parkingFrame(minimized: false, responsive: true, bounds: missing, fallback: fallback()), other)
        }
        XCTAssertEqual(reads, 3)
    }

    func testPartialHideSamplesFallBackAndNeverClearAVisibleTarget() {
        var reads = 0
        func full() -> Set<WindowID> { reads += 1; return [2, 3] }
        for _ in 0..<30 {
            XCTAssertFalse(ScanCheck.allOffscreen([1, 2], sampled: [1: false, 2: true], fallback: full()))
        }
        XCTAssertTrue(ScanCheck.allOffscreen([1, 2], sampled: [1: false, 2: false], fallback: full()))
        XCTAssertEqual(reads, 0)
        XCTAssertFalse(ScanCheck.allOffscreen([1, 2], sampled: [:], fallback: full()))
        XCTAssertFalse(ScanCheck.allOffscreen([1, 2], sampled: [1: false], fallback: full()))
        XCTAssertTrue(ScanCheck.allOffscreen([1, 2], sampled: [1: false], fallback: [3]))
        XCTAssertFalse(ScanCheck.allOffscreen([1, 2], sampled: [1: false], fallback: nil))
        XCTAssertTrue(ScanCheck.allOffscreen([1, 2], sampled: [1: false], fallback: []))
        XCTAssertEqual(reads, 2)
    }

    func testParkingStillVerifiesTheMoveAndRecoversAnUnchangedWindow() throws {
        let spaces = try SourceText.code("Sources/BaneySpaces/Spaces.swift")
        let park = try XCTUnwrap(SourceText.block(after: "private func park(", in: spaces))
        // A window can move while a different app answers the minimize check.
        let sampled = try XCTUnwrap(park.range(of: "WindowMoves.states("))
        let coverage = try XCTUnwrap(park.range(of: "Windows.isCovered("))
        let fresh = park[sampled.upperBound..<coverage.lowerBound]
        XCTAssertTrue(fresh.contains("let server = WindowMoves.bounds(of: moving)"))
        XCTAssertTrue(fresh.contains("server[w.id] ?? saved.frames[w.id]"))
        let settled = try XCTUnwrap(SourceText.block(after: "settle(moving,", in: park))
        XCTAssertTrue(settled.contains("WindowMoves.bounds(of: moving)"))
        XCTAssertTrue(settled.contains("unparked.insert(w.pid)") && settled.contains("saved.frames[w.id] = nil"))
        XCTAssertTrue(settled.contains("NSRunningApplication(processIdentifier: pid)?.hide()"))
        let hidden = try XCTUnwrap(SourceText.block(after: "private func whileHidden(", in: spaces))
        XCTAssertTrue(hidden.contains("waitUntil(timeout: 0.3, interval: 0.01, { Windows.allOffscreen(ids) })"))
        let moves = try SourceText.code("Sources/BaneySpaces/WindowMoves.swift")
        let states = try XCTUnwrap(SourceText.block(after: "static func states(", in: moves))
        XCTAssertTrue(states.contains("ScanCheck.parkingFrame(") && states.contains("fallback: w.frame"))
        let windows = try SourceText.code("Sources/BaneySpaces/Windows.swift")
        let snap = try XCTUnwrap(SourceText.block(after: "static func snapshot(apps:", in: windows))
        XCTAssertFalse(snap.contains("[[String: Any]]"))
    }

    /// 10-16: Accessibility answered with nothing, the model dropped every window, and the dock
    /// showed workspace 1 empty with T3 Code on screen. Those windows must count as unplaced.
    func testWindowsOnScreenWithNoWorkspaceAreUnplaced() {
        let onScreen: [WindowID: Int32] = [48268: 53933, 41612: 46981]
        XCTAssertEqual(ScanCheck.unplaced(onScreen: onScreen, placed: [], notWindows: [], unsure: []), [48268, 41612])
    }

    func testPlacedSheetsAndUnreadableAppsDontCount() {
        let onScreen: [WindowID: Int32] = [1: 10, 2: 10, 3: 20, 4: 30]
        XCTAssertEqual(ScanCheck.unplaced(onScreen: onScreen, placed: [1], notWindows: [2], unsure: [20]), [4])
    }
}

final class UnplacedWindowsTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1000)

    func testAWindowNoScanHasLookedAtIsDueAtOnce() {
        XCTAssertTrue(UnplacedWindows().due([7], now: t0))
        XCTAssertFalse(UnplacedWindows().due([], now: t0))
    }

    func testNewWindowGetsItsOwnEarlyRetryBesideAnOlderOverlay() throws {
        var u = UnplacedWindows()
        let onScreen: [WindowID: Int32] = [7: 42, 8: 42]
        u.scanned(unplaced: [7], now: t0)
        u.scanned(unplaced: [7], now: t0.addingTimeInterval(0.1))
        let opened = t0.addingTimeInterval(1)
        u.scanned(unplaced: ScanCheck.unplaced(onScreen: onScreen, placed: [], notWindows: [], unsure: []), now: opened)
        let due = try XCTUnwrap(u.nextDue)
        let delay = UnplacedWindows.timerDelay(until: due, now: opened, busy: false)
        XCTAssertGreaterThan(delay, 0)
        XCTAssertLessThanOrEqual(delay, 0.2)
        XCTAssertTrue(u.due([8], now: opened.addingTimeInterval(delay)))
        XCTAssertFalse(u.due([7], now: due))
        XCTAssertGreaterThanOrEqual(UnplacedWindows.timerDelay(until: due, now: due, busy: true), 1)
        u.keep([7])
        XCTAssertGreaterThan(try XCTUnwrap(u.nextDue), due)
        u.keep([])
        XCTAssertNil(u.nextDue)
    }

    func testDelayedDiscoveryPreservesAgeAndWorkspaceUntilClose() {
        var model = Workspaces(), u = UnplacedWindows()
        model.sync(seen: [1], alive: [1])
        model.assign(1, to: 4)
        model.sync(seen: [], alive: [1, 2])
        u.scanned(unplaced: [2], now: t0)
        u.scanned(unplaced: [2], now: t0.addingTimeInterval(0.1))
        XCTAssertFalse(u.isNew(2, now: t0.addingTimeInterval(5)))
        XCTAssertEqual(model.sync(seen: [1, 2], alive: [1, 2]), [2])
        XCTAssertEqual(model.workspace(of: 1), 4)
        XCTAssertEqual(model.workspace(of: 2), model.current)
        model.sync(seen: [1], alive: [1])
        XCTAssertNil(model.workspace(of: 2))
    }

    func testBacksOffAfterEachMissAndNeverStops() {
        var u = UnplacedWindows()
        var now = t0
        for wait in [0.09, 3, 6, 12, 12, 12] {
            u.scanned(unplaced: [7], known: [7], now: now)
            XCTAssertFalse(u.due([7], now: now.addingTimeInterval(wait - 0.01)))
            XCTAssertTrue(u.due([7], now: now.addingTimeInterval(wait)))
            XCTAssertEqual(u.nextDue, now.addingTimeInterval(wait))
            now = now.addingTimeInterval(wait)
        }
    }

    /// r3 S1: scans that run early for other reasons (a burst at login) don't push the next look
    /// out; only the due look counts as a miss.
    func testEarlyScansLeaveTheNextLookAlone() {
        var u = UnplacedWindows()
        u.scanned(unplaced: [7], now: t0)
        for s in [0.01, 0.04, 0.08] { u.scanned(unplaced: [7], now: t0.addingTimeInterval(s)) }
        XCTAssertEqual(u.nextDue, t0.addingTimeInterval(0.09))
        u.scanned(unplaced: [7], now: t0.addingTimeInterval(0.09))
        for s in [0.5, 1, 1.5, 2, 2.5] { u.scanned(unplaced: [7], now: t0.addingTimeInterval(s)) }
        XCTAssertEqual(u.nextDue, t0.addingTimeInterval(0.09).addingTimeInterval(3))
        XCTAssertTrue(u.due([7], now: t0.addingTimeInterval(3.1)))
    }

    /// r3 F1: a window hidden or minimized stops counting without a scan. Its entry must go, or
    /// the timer waits on an overdue look that never comes.
    func testKeepDropsWindowsThatStoppedCounting() {
        var u = UnplacedWindows()
        u.scanned(unplaced: [7, 8], now: t0)
        u.keep([8])
        XCTAssertFalse(u.due([], now: t0.addingTimeInterval(10)))
        u.keep([])
        XCTAssertNil(u.nextDue)
    }

    func testPlacedWindowsAreForgottenAndANewOneIsDueRegardless() {
        var u = UnplacedWindows()
        u.scanned(unplaced: [7], now: t0)
        u.scanned(unplaced: [], now: t0.addingTimeInterval(3))
        XCTAssertNil(u.nextDue)
        u.scanned(unplaced: [8], now: t0.addingTimeInterval(3))
        XCTAssertTrue(u.due([8, 9], now: t0.addingTimeInterval(3)))
    }

    /// r2 S2: a window Accessibility lists a moment late is still new; one that sat unplaced
    /// through an outage isn't.
    func testNewOnlyIfFirstFoundUnplacedRecently() {
        var u = UnplacedWindows()
        u.scanned(unplaced: [7], now: t0)
        XCTAssertTrue(u.isNew(7, now: t0.addingTimeInterval(3)))
        XCTAssertFalse(u.isNew(7, now: t0.addingTimeInterval(9)))
        XCTAssertTrue(u.isNew(99, now: t0))
    }

    /// r4 F2: the first heal look comes just after the blip, inside `newFor`. A window that had a
    /// workspace before isn't new, however soon it heals.
    func testAWindowThatHadAWorkspaceIsNeverNew() {
        var u = UnplacedWindows()
        u.scanned(unplaced: [7], known: [7], now: t0)
        XCTAssertFalse(u.isNew(7, known: [7], now: u.nextDue!))
        XCTAssertTrue(u.isNew(8, known: [7], now: t0))
    }

    /// r4 F1: hiding it drops the entry (`keep`), which used to make it new again.
    func testHidingAKnownWindowDoesntMakeItNew() {
        var u = UnplacedWindows()
        u.scanned(unplaced: [7], known: [7], now: t0)
        u.keep([])
        XCTAssertFalse(u.isNew(7, known: [7], now: t0.addingTimeInterval(300)))
    }

    /// r4 F3: one that never had a workspace settles to a look a minute; one that had one keeps 12 s.
    func testOnlyKnownWindowsKeepTheFastLook() {
        var u = UnplacedWindows()
        var now = t0
        for wait in [0.09, 3, 6, 12, 30, 60, 60] {
            u.scanned(unplaced: [9], now: now)
            XCTAssertEqual(u.nextDue, now.addingTimeInterval(wait))
            now = now.addingTimeInterval(wait)
        }
        var k = UnplacedWindows()
        now = t0
        for wait in [0.09, 3, 6, 12, 12, 12] {
            k.scanned(unplaced: [7], known: [7], now: now)
            XCTAssertEqual(k.nextDue, now.addingTimeInterval(wait))
            now = now.addingTimeInterval(wait)
        }
    }
}

/// 11-13 bench: 383 Accessibility misses in 23.5 h, none tied to a scan. A slow scan says what it was, and since
/// 2026-11-21 which thread paid for it: only launch and quit may say "on main".
final class SlowScanLineTests: XCTestCase {
    func testAScanUnderATenthOfASecondSaysNothing() {
        XCTAssertNil(ScanCheck.slowScanLine(seconds: 0.099, kind: "full", switching: false, missed: ["Word"], onMain: false))
    }

    func testASlowScanNamesItsKindWhoMissedAndItsThread() {
        XCTAssertEqual(ScanCheck.slowScanLine(seconds: 0.2504, kind: "full", switching: true, missed: ["Word", "Maps"], onMain: true),
                       "slow scan: 250 ms on main, full mid-switch; missed: Maps, Word")
        XCTAssertEqual(ScanCheck.slowScanLine(seconds: 0.1, kind: "windows", switching: false, missed: [], onMain: false),
                       "slow scan: 100 ms off main, windows; every app answered")
    }
}
