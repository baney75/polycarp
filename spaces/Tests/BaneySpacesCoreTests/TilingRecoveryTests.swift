import XCTest
@testable import BaneySpacesCore

final class TilingRecoveryTests: XCTestCase {
    func testTwentyVideoReturnsEachReclaimTheScreenAndThenRest() {
        var f = FakeWindows()
        f.open(1); f.rest()
        let full = f.wins[1]!.w.frame
        var misses = 0
        for _ in 0..<20 {
            f.wins[1]!.w.away = true
            var hidden = f.shot
            hidden.shown = [:]
            XCTAssertTrue(f.engine.plan(hidden).isEmpty)
            f.wins[1]!.w.away = false
            f.wins[1]!.w.frame.size.width = full.width / 2
            f.look()
            if f.wins[1]!.w.frame != full { misses += 1 }
            XCTAssertTrue(f.engine.plan(f.shot).isEmpty)
        }
        XCTAssertEqual(misses, 0, "missed returns out of 20")
    }

    func testMovieFitsBothAxesWithoutTakingItsNeighborsSpace() throws {
        for ratio in [16.0 / 9, 9.0 / 16] {
            for followWidth in [true, false] {
                var f = FakeWindows()
                f.open(1, frame: CGRect(x: 0, y: 20, width: 400 * ratio, height: 400))
                f.open(2, pid: 200)
                let first = f.engine.plan(f.shot)
                let tile = try XCTUnwrap(first.first { $0.id == 1 }?.to)
                let neighbor = try XCTUnwrap(first.first { $0.id == 2 }?.to)
                var movie = tile
                if followWidth { movie.size.height = (tile.width / ratio).rounded() }
                else { movie.size.width = (tile.height * ratio).rounded() }
                f.wins[1]!.w.frame = movie
                f.wins[2]!.w.frame = neighbor
                // A height-driven player applies its aspect after reporting the exact target.
                _ = f.engine.landed([1: followWidth ? movie : tile, 2: neighbor])
                let next = f.engine.plan(f.shot)
                XCTAssertEqual(next.map(\.id), [1])
                let fit = try XCTUnwrap(next.first?.to)
                XCTAssertTrue(tile.contains(fit))
                XCTAssertEqual(fit.midX, tile.midX, accuracy: 1)
                XCTAssertEqual(fit.midY, tile.midY, accuracy: 1)
                XCTAssertEqual(fit.width, fit.height * ratio, accuracy: 2)
                XCTAssertTrue(fit.width == tile.width || fit.height == tile.height)
                XCTAssertNil(f.engine.minimums[1])
                f.engine.unsent(1)
                XCTAssertEqual(f.engine.plan(f.shot).first?.to, fit)
                f.wins[1]!.w.frame = fit
                XCTAssertFalse(f.engine.landed([1: fit]))
                XCTAssertTrue(f.engine.plan(f.shot).isEmpty)
                f.wins[1]!.w.away = true
                f.look()
                f.wins[1]!.w.away = false
                f.rest()
                XCTAssertEqual(f.wins[1]!.w.frame, tile, "ordinary mode can fill the tile again")
            }
        }
    }

    func testASecondUnansweredAttemptStillGetsItsLastTryWithoutAnotherEvent() {
        var f = FakeWindows()
        f.open(1)
        f.wins[1]!.busy = 2
        f.look()
        XCTAssertEqual(f.wins[1]!.w.frame, f.engine.frames(1)[1])
        XCTAssertEqual(f.writes, 3)
        XCTAssertTrue(f.engine.plan(f.shot).isEmpty)
    }

    func testEarlyLooksKeepLaterDeadlinesAndRetriesStop() throws {
        var r = TilingRecovery()
        r.transition(at: 0)
        r.missed(1, at: 0.01, responsive: true)
        XCTAssertTrue(r.waiting(1, at: 0.08))
        XCTAssertEqual(try XCTUnwrap(r.next(after: 0.08)), 0.01, accuracy: 0.0001)
        XCTAssertFalse(r.waiting(1, at: 0.1))
        r.missed(1, at: 0.1, responsive: true)
        XCTAssertEqual(try XCTUnwrap(r.next(after: 0.25)), 0.25)
        r.missed(1, at: 0.5, responsive: true)
        XCTAssertNil(r.next(after: 0.66))
        r.answered(1)
        r.missed(1, at: 1, responsive: true)
        XCTAssertLessThanOrEqual(try XCTUnwrap(r.next(after: 1)), 0.1)
        r.missed(2, at: 1, responsive: false)
        XCTAssertTrue(r.waiting(2, at: 1.1))
        XCTAssertFalse(r.waiting(2, at: 1.1, responsive: true))
        r.keep([TilingFacts(id: 2, pid: 1, bundle: "", workspace: 1, frame: nil)])
        XCTAssertEqual(try XCTUnwrap(r.next(after: 1)), 5.1, accuracy: 0.001)
        r.keep([])
        XCTAssertNil(r.next(after: 1))
    }

    func testARealScanCanCorrectAnEarlyFixedAnswerButNeverBypassFullScreen() {
        var f = TilingFacts(id: 1, pid: 2, bundle: "", workspace: 1, frame: CGRect(x: 0, y: 0, width: 720, height: 400))
        f.onScreen = true
        let fixed = TilingAnswer(resizable: false, fullScreen: false, screenSized: false)
        f.answer = TilingAnswer(resizable: true, fullScreen: false, screenSized: false)
        XCTAssertEqual(f.usingCache(fixed)?.resizable, true)
        f.answer = .init(resizable: false, fullScreen: true, screenSized: true)
        f.answer = f.usingCache(fixed)
        XCTAssertTrue(TilingRead.toAsk([f], shown: [1], options: FakeWindows.options()).isEmpty)
        f.screenSized = true
        f.answer = f.usingCache(fixed)
        XCTAssertFalse(f.here, "a timed out full-screen check cannot authorize a resize")
        XCTAssertEqual(TilingRead.toAsk([f], shown: [1], options: FakeWindows.options()).map(\.id), [1])
    }

    func testLostRestoreAndExhaustedHalfTileCanStillRecover() throws {
        var f = FakeWindows(), r = TilingRecovery()
        f.open(1); f.open(2); f.rest()
        let half = f.wins[1]!.w.frame
        for t in [0.0, 0.08, 0.48] { r.missed(1, at: t, responsive: true, target: half) }
        var returned = r
        returned.keep([TilingFacts(id: 1, pid: 1, bundle: "", workspace: 1, frame: nil)])
        XCTAssertFalse(returned.waiting(1, at: 0.6), "the same tile gets a fresh budget after hiding")
        f.wins[2] = nil
        let move = try XCTUnwrap(f.engine.plan(f.shot).first)
        XCTAssertFalse(r.deferWrite(move, at: 0.6, responsive: true))
        f.wins[1]!.w.frame = move.to
        _ = f.engine.landed([1: move.to])
        f.engine.apply(TilingOptions())
        let restore = try XCTUnwrap(f.engine.plan(f.shot).first)
        f.engine.unsent(1)
        XCTAssertEqual(f.engine.before[1], restore.to)
        f.look()
        XCTAssertEqual(f.wins[1]!.w.frame, restore.to)
        XCTAssertNil(f.engine.before[1])
    }

    func testReturnDuringLastFlightStartsFreshAfterTheOldSettle() {
        for landed in [true, false] {
            var f = FakeWindows()
            f.open(1)
            for _ in 0..<3 { XCTAssertEqual(f.engine.plan(f.shot).count, 1) }
            f.engine.flying([1])
            f.wins[1]!.w.away = true
            XCTAssertTrue(f.engine.plan(f.shot).isEmpty)
            f.wins[1]!.w.away = false
            XCTAssertTrue(f.engine.plan(f.shot).isEmpty)
            if landed { XCTAssertTrue(f.engine.landed([1: f.wins[1]!.w.frame])) }
            else { f.engine.grounded([1]) }
            f.look()
            XCTAssertEqual(f.wins[1]!.w.frame, f.engine.frames(1)[1])
            XCTAssertTrue(f.engine.plan(f.shot).isEmpty)
        }
    }

    func testSurvivorDrawnLateGetsItsOwnConfirmation() throws {
        var f = FakeWindows(), r = TilingRecovery()
        f.open(1); f.open(2); f.rest()
        f.wins[2] = nil
        f.wins[1]!.w.away = true
        r.transition(at: 0)
        XCTAssertTrue(f.engine.plan(f.shot).isEmpty)
        XCTAssertEqual(try XCTUnwrap(r.next(after: 0.1)), 0.15, accuracy: 0.001)
        f.wins[1]!.w.away = false
        f.look()
        XCTAssertEqual(f.wins[1]!.w.frame.width, 1712)
        XCTAssertNil(r.next(after: 0.7))
    }

    func testCloseAndVideoWakeupsReachTheGuardedLook() throws {
        let spaces = try SourceText.code("Sources/BaneySpaces/Spaces.swift")
        let prune = try XCTUnwrap(SourceText.block(after: "private func prune(alive:", in: spaces))
        XCTAssertTrue(prune.contains("!mayBeTab(id)"))
        XCTAssertLessThan(try XCTUnwrap(prune.range(of: "model.sync(")).lowerBound,
                          try XCTUnwrap(prune.range(of: "onWindowsLeft(lost,")).lowerBound)
        let code = try SourceText.code("Sources/BaneySpaces/Tiling.swift")
        let watch = try XCTUnwrap(SourceText.block(after: "private func watch()", in: code))
        XCTAssertTrue(watch.contains("didChangeOcclusionStateNotification"))
        XCTAssertTrue(watch.contains(".leftMouseUp") && watch.contains("waitingForRelease == true { self?.lookSoon(0) }"))
        XCTAssertTrue(code.contains("if let delay = recovery.next(after: now) { lookSoon(delay) }"))
        XCTAssertTrue(code.contains("self.confirm(ids, pass, serial)"))
        let confirmation = try XCTUnwrap(SourceText.block(after: "private func confirm(", in: code))
        XCTAssertTrue(confirmation.contains("for delay in TilingWrites.checks"))
        XCTAssertTrue(confirmation.contains("asyncAfter(deadline: .now() + delay)"))
        let retry = try XCTUnwrap(SourceText.block(after: "if self.writes.needsLook(", in: confirmation))
        XCTAssertTrue(retry.contains("self.look()"))
        XCTAssertTrue(code.contains("reached: state.reached"))
        XCTAssertTrue(code.contains("if look || !complete { self.look() }"))
    }

    func testSettledPartialWriteIsGradedWithinThreeFrames() {
        XCTAssertEqual((0..<3).map(TilingWrites.settleDelay).reduce(0, +), 0.048, accuracy: 0.0001)
        XCTAssertEqual(TilingWrites.settleDelay(3), 0.035)
    }

    func testUnansweredThenDroppedPositionStillUsesLastTry() throws {
        var f = FakeWindows()
        f.open(1)
        let first = try XCTUnwrap(f.engine.plan(f.shot).first)
        XCTAssertTrue(f.engine.landed([1: first.from]))
        let second = try XCTUnwrap(f.engine.plan(f.shot).first)
        f.wins[1]!.w.frame.size = second.to.size
        XCTAssertTrue(f.engine.landed([1: f.wins[1]!.w.frame]))
        f.look()
        XCTAssertEqual(f.log.count, 1)
        XCTAssertEqual(f.wins[1]!.w.frame, first.to)
        XCTAssertTrue(f.engine.plan(f.shot).isEmpty)
    }

    func testSmallGridLossIsLeftAloneWhenANeighborRollsBack() throws {
        var f = FakeWindows()
        f.open(1); f.open(2); f.rest()
        f.wins[1]!.w.frame.size.width -= 12
        f.wins[2]!.w.frame.size.width -= 150
        f.log = []
        f.look()
        XCTAssertEqual(f.log.map { $0.0.id }, [2])
        XCTAssertTrue(f.engine.plan(f.shot).isEmpty)
        f.wins[2] = nil
        XCTAssertEqual(f.engine.plan(f.shot).map(\.id), [1])
    }

    func testEarlySuccessThenLossWhileSiblingAnimates() throws {
        var f = FakeWindows(), state = TilingWrites.Settle()
        f.open(1); f.open(2)
        let moves = f.engine.plan(f.shot)
        let from = Dictionary(uniqueKeysWithValues: moves.map { ($0.id, $0.from) })
        let targets = Dictionary(uniqueKeysWithValues: moves.map { ($0.id, $0.to) })
        var now = targets
        now[2] = from[2]
        XCTAssertFalse(state.ready(now, complete: true, from: from, targets: targets))
        now[2] = targets[2]
        now[1]!.size.width -= 150
        for i in 0...4 { XCTAssertEqual(state.ready(now, complete: true, from: from, targets: targets), i == 4) }
        for (id, frame) in now { f.wins[id]!.w.frame = frame }
        XCTAssertTrue(f.engine.landed(now, targets: targets, reached: state.reached))
        f.look()
        XCTAssertEqual(f.log.map { $0.0.id }, [1])
        XCTAssertEqual(f.wins[1]!.w.frame, targets[1])
    }

    func testIntermediateAt48msCanStillFinishAndRevert() {
        var state = TilingWrites.Settle(), writes = TilingWrites()
        let start = CGRect(x: 100, y: 100, width: 400, height: 300)
        let mid = CGRect(x: 0, y: 0, width: 650, height: 500)
        let end = CGRect(x: 0, y: 0, width: 800, height: 700)
        for _ in 0..<3 {
            XCTAssertFalse(state.ready([1: mid], complete: true, from: [1: start], targets: [1: end]))
        }
        XCTAssertTrue(state.ready([1: end], complete: true, from: [1: start], targets: [1: end]))
        let serial = writes.wrote([1])
        writes.done([1], serial, confirming: state.reached)
        XCTAssertTrue(writes.needsLook([1], serial, final: false, allowed: true, targets: [1: end]) { _ in [1: mid] })
        var partial = TilingWrites.Settle()
        for i in 1...3 {
            let frame = CGRect(origin: start.origin, size: end.size)
            XCTAssertEqual(partial.ready([1: frame], complete: true, from: [1: start], targets: [1: end]), i == 3)
        }
    }

    func testAcceptedSizeButDroppedMoveOnlyRetriesPosition() throws {
        var f = FakeWindows()
        f.open(1)
        let first = try XCTUnwrap(f.engine.plan(f.shot).first)
        f.wins[1]!.w.frame.size = first.to.size
        XCTAssertTrue(f.engine.landed([1: f.wins[1]!.w.frame]))
        f.look()
        let retry = try XCTUnwrap(f.log.first?.0)
        XCTAssertEqual(FrameSteps.order(from: retry.from, to: retry.to, display: nil), [.position])
        XCTAssertEqual(f.wins[1]!.w.frame, first.to)
        XCTAssertTrue(f.engine.plan(f.shot).isEmpty)
    }

    func testOneRollbackJustBeforeTheLastCheckNeedsOnlyOneMoreWrite() throws {
        var f = FakeWindows(), writes = TilingWrites()
        f.open(1)
        let serial = writes.wrote([1])
        f.look()
        writes.done([1], serial, confirming: [1])
        let tile = try XCTUnwrap(f.engine.frames(1)[1])
        for delay in TilingWrites.checks {
            if delay >= 0.249 { f.wins[1]!.w.frame.size.height -= 150 }
            if writes.needsLook([1], serial, final: delay == TilingWrites.checks.last, allowed: true,
                                targets: f.engine.confirming([1]), read: { _ in [1: f.wins[1]!.w.frame] }) { f.look() }
        }
        XCTAssertEqual(f.wins[1]!.w.frame, tile)
        XCTAssertEqual(f.writes, 2)
        XCTAssertTrue(f.engine.plan(f.shot).isEmpty)
    }

    func testLateShrinkIsRecoveredWithoutEventsAndStopsAtTheLimit() throws {
        XCTAssertEqual(TilingWrites.checks, [0.08, 0.25])
        for loss in [12.0, 260.0] {
            var f = FakeWindows(), writes = TilingWrites()
            f.open(1)
            let ids: Set<WindowID> = [1]
            for attempt in 1...3 {
                let serial = writes.wrote(ids)
                f.look()
                let confirmed = f.engine.confirming(ids)
                writes.done(ids, serial, confirming: Set(confirmed.keys))
                let target = try XCTUnwrap(f.engine.frames(1)[1])
                XCTAssertEqual(f.wins[1]!.w.frame, target)
                XCTAssertFalse(writes.needsLook(ids, serial, final: false, allowed: true, targets: confirmed) { _ in [1: target] })
                f.wins[1]!.w.frame.size.width -= loss
                let retry = writes.needsLook(ids, serial, final: true, allowed: true, targets: confirmed) { _ in [1: f.wins[1]!.w.frame] }
                XCTAssertEqual(retry, loss > 24 && attempt < 3)
                XCTAssertFalse(writes.needsLook(ids, serial, final: true, allowed: true, targets: confirmed) { _ in XCTFail(); return [:] })
                if !retry { break }
            }
            XCTAssertEqual(f.writes, loss > 24 ? 3 : 1)
        }
    }

    func testSmallLossDuringSettleDoesNotHideALaterLargeRollback() throws {
        var f = FakeWindows(), writes = TilingWrites(), state = TilingWrites.Settle()
        f.open(1); f.open(2)
        let moves = f.engine.plan(f.shot)
        let targets = Dictionary(uniqueKeysWithValues: moves.map { ($0.id, $0.to) })
        let from = Dictionary(uniqueKeysWithValues: moves.map { ($0.id, $0.from) })
        let serial = writes.wrote([1, 2])
        var now = targets
        now[2] = from[2]
        XCTAssertFalse(state.ready(now, complete: true, from: from, targets: targets))
        now[2] = targets[2]
        now[1]!.size.width -= 12
        for _ in 0..<5 { _ = state.ready(now, complete: true, from: from, targets: targets) }
        XCTAssertFalse(f.engine.landed(now, reached: state.reached))
        let check = f.engine.confirming([1, 2])
        XCTAssertEqual(check[1], targets[1])
        writes.done([1, 2], serial, confirming: Set(check.keys))
        XCTAssertFalse(writes.needsLook([1, 2], serial, final: false, allowed: true, targets: check) { _ in now })
        now[1]!.size.width -= 150
        XCTAssertTrue(writes.needsLook([1, 2], serial, final: true, allowed: true, targets: check) { _ in now })
        for (id, frame) in now { f.wins[id]!.w.frame = frame }
        f.look()
        XCTAssertEqual(f.log.map { $0.0.id }, [1])
        XCTAssertEqual(f.wins[1]!.w.frame, targets[1])
    }

    func testConfirmedShrinkRecoversEvenWhenItLooksLikeAspectFitOrMixedRounding() throws {
        let target = CGRect(x: 8, y: 8, width: 800, height: 700)
        for size in [CGSize(width: 800, height: 600), CGSize(width: 802, height: 550), CGSize(width: 650, height: 702)] {
            var f = FakeWindows(area: target.insetBy(dx: -8, dy: -8))
            f.open(1, frame: CGRect(x: 30, y: 40, width: 400, height: 300))
            let first = try XCTUnwrap(f.engine.plan(f.shot).first)
            XCTAssertEqual(first.to, target)
            XCTAssertFalse(f.engine.landed([1: target], reached: [1]))
            f.wins[1]!.w.frame = CGRect(origin: target.origin, size: size)
            f.look()
            XCTAssertEqual(f.log.count, 1)
            XCTAssertEqual(f.wins[1]!.w.frame, target)
            XCTAssertEqual(f.engine.asked[1]?.tries, 2)
            XCTAssertTrue(f.engine.plan(f.shot).isEmpty)
        }
    }

    func testConfirmationCannotOutliveADragSwitchOrNewerWrite() {
        for reason in ["pressed", "drag", "switch", "newer", "away"] {
            var writes = TilingWrites()
            let serial = writes.wrote([1])
            if reason == "pressed" { writes.cancelConfirmation(1) }
            writes.done([1], serial, confirming: [1])
            if reason == "drag" { writes.cancelConfirmation(1) }
            if reason == "newer" { _ = writes.wrote([1]) }
            let targets: [WindowID: CGRect] = reason == "away" ? [:] : [1: .zero]
            XCTAssertFalse(writes.needsLook([1], serial, final: false, allowed: reason != "switch", targets: targets) { _ in
                XCTFail(reason); return [:]
            })
        }
    }
}
