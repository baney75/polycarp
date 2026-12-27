import XCTest
@testable import BaneySpacesCore

final class HideVerificationTests: XCTestCase {
    private let screens = [CGRect(x: 0, y: 0, width: 1512, height: 982)]
    private let home = CGRect(x: 8, y: 40, width: 1496, height: 934)
    private var check = HideVerification()
    private var model = Workspaces()
    private var owner: [WindowID: Int32] = [11: 101, 12: 102]
    private var candidates: [WindowID: Int32] = [:]

    override func setUp() {
        super.setUp()
        model.sync(seen: [11, 12], alive: [11, 12])
        model.assign(11, to: 3)
        model.assign(12, to: 2)
        _ = model.switchTo(2)
        _ = model.switchTo(3)
        let plan = model.switchTo(2)
        let how = Concealment(plan: plan, owner: owner, neverHidden: [102])
        XCTAssertEqual(how.hideApps, [101])
        how.hideApps.forEach { check.request($0) }
        candidates = check.candidates(plan.hide) { owner[$0] }
    }

    private func leaks(front: Int32? = 102, visible: Bool = true, serverPID: Int32? = 101,
                       frame: CGRect? = nil, hidden: Set<Int32> = [101]) -> [WindowID: CGRect] {
        check.leaks(candidates, model: model, hidden: hidden, front: front, screens: screens,
                    owner: { owner[$0] }) { _ in (serverPID, frame ?? home, visible) }
    }

    func testAReportedHideCanRemainVisibleOrRedrawBeforeTheCheck() {
        XCTAssertEqual(candidates, [11: 101])
        XCTAssertEqual(leaks(), [11: home])
        XCTAssertTrue(leaks(visible: false).isEmpty)
        XCTAssertEqual(leaks(), [11: home])
        XCTAssertTrue(leaks(frame: CGRect(origin: Geometry.hidingSpot(screens: screens), size: home.size)).isEmpty)
        XCTAssertTrue(leaks(frame: .zero).isEmpty)
    }

    func testActivationDuringTheWriteWinsEvenAfterFocusMovedAgain() {
        XCTAssertTrue(leaks(front: 101).isEmpty)
        XCTAssertTrue(leaks(front: nil).isEmpty)
        XCTAssertEqual(leaks(), [11: home])
        check.cancel(101)
        XCTAssertTrue(leaks().isEmpty)
        check.request(101)
        XCTAssertTrue(check.candidates([11]) { owner[$0] }.isEmpty)
    }

    func testSplitOwnersMissingOwnersAndReversalsStayPut() {
        XCTAssertTrue(leaks(serverPID: nil).isEmpty)
        XCTAssertTrue(leaks(serverPID: 999).isEmpty)
        XCTAssertTrue(leaks(hidden: []).isEmpty)
        owner[12] = nil
        XCTAssertTrue(leaks().isEmpty)
        owner[12] = 101
        XCTAssertTrue(leaks().isEmpty)
        owner[12] = 102
        owner[11] = 999
        XCTAssertTrue(leaks().isEmpty)
        owner[11] = 101
        _ = model.switchTo(3)
        XCTAssertTrue(leaks().isEmpty)
    }

    func testAWindowNeverSentToHideCannotBeMoved() {
        let fresh = HideVerification()
        XCTAssertTrue(fresh.candidates([11]) { owner[$0] }.isEmpty)
        XCTAssertTrue(fresh.leaks(candidates, model: model, hidden: [101], front: 102, screens: screens,
                                  owner: { owner[$0] }) { _ in (101, self.home, true) }.isEmpty)
    }

    func testActivationBeforeDeferredConcealCancelsHideAndParking() {
        var pending = HideVerification()
        pending.cancel(101)
        XCTAssertEqual(Set<Int32>([101, 102]).filter(pending.mayHide), [102])
        XCTAssertTrue(pending.candidates([11]) { owner[$0] }.isEmpty)
        XCTAssertTrue(HideVerification().mayHide(101), "the next switch has its own intent")
    }

    func testSchedulerChecksLateRedrawOnceAndHonorsInterveningCancellation() {
        for action in ["redraw", "activated", "stale", "hidden"] {
            var queued: [(Double, () -> Void)] = []
            var now = 0.0, current = true
            var observations: [Double] = []
            var moves: [WindowID] = []
            let local = self.check
            HideVerification.schedule(candidates, enqueue: { delay, work in
                queued.append((now + delay, work))
            }) { [self] group, complete in
                guard current else { return }
                observations.append(now)
                let visible = check.leaks(group, model: model, hidden: [101], front: 102, screens: screens,
                                          owner: { owner[$0] }) { _ in (101, home, now > 0.12 && action != "hidden") }
                moves.append(contentsOf: visible.keys)
                complete(Set(visible.keys))
            }
            for _ in 0..<2 {
                guard !queued.isEmpty else { return XCTFail("a redraw check was lost") }
                let event = queued.removeFirst()
                now = event.0
                event.1()
                if action == "activated" { check.cancel(101) }
                if action == "stale" { current = false }
            }
            XCTAssertTrue(queued.isEmpty)
            XCTAssertEqual(observations, action == "stale" ? [0.12] : [0.12, 0.25])
            XCTAssertEqual(moves, action == "redraw" ? [11] : [])
            check = local
        }
    }

    func testRedrawAfterCheckpointCancellationIsStillChecked() {
        var queue: [() -> Void] = []
        var decision: ((Set<WindowID>) -> Void)?
        var calls: [[WindowID: Int32]] = []
        HideVerification.schedule([11: 101, 12: 102], enqueue: { _, work in queue.append(work) }) { group, done in
            calls.append(group)
            decision = done
        }
        queue.removeFirst()()
        XCTAssertTrue(queue.isEmpty, "Never overlap checkpoints")
        decision?([12]) // 11 briefly disappeared during the checkpoint, then returned.
        guard queue.count == 1 else { return XCTFail("Second observation missing") }
        queue.removeFirst()()
        XCTAssertEqual(calls, [[11: 101, 12: 102], [11: 101]])
        decision?([])
        XCTAssertTrue(queue.isEmpty)
    }

    func testUnexpectedActivationSuppressesAllDelayedFocus() {
        for target: Int32 in [102, 999] { // ordinary target or the empty workspace holder
            var intent = HideVerification()
            XCTAssertTrue(intent.mayFocus(target))
            intent.cancel(target)
            XCTAssertTrue(intent.mayFocus(target))
            intent.cancel(101) // an immediately hidden browser, no deferred hide
            XCTAssertFalse(intent.mayFocus(target))
            intent.cancel(target)
            XCTAssertFalse(intent.mayFocus(target))
        }
    }

    func testConsecutiveSwitchesCannotClaimAUserHiddenApp() {
        var saved = SavedFrames()
        for _ in 0..<2 {
            if HideVerification().mayConceal(101, hidden: true, owned: saved.hiddenApps) { saved.hiddenApps.insert(101) }
            XCTAssertFalse(saved.hiddenApps.contains(101))
        }
        XCTAssertTrue(check.mayConceal(101, hidden: false, owned: []))
        XCTAssertTrue(check.mayConceal(101, hidden: true, owned: [101]))
    }

    func testCheckpointCommitsOnlyUnchangedHomesOnTheSameActiveSwitch() {
        var saved = SavedFrames()
        let earlier = home.offsetBy(dx: 8, dy: 0)
        saved.frames[11] = earlier
        func commit(_ frame: CGRect, durable: Bool = true, active: Int? = 3) -> [WindowID] {
            HideVerification.commit([11: home, 12: home], fresh: [11: frame, 12: frame], durable: durable,
                                    generation: 3, activeGeneration: active, saved: &saved)
        }
        XCTAssertTrue(commit(earlier).isEmpty)
        XCTAssertTrue(commit(home, durable: false).isEmpty)
        XCTAssertTrue(commit(home, active: nil).isEmpty)
        XCTAssertTrue(commit(home, active: 4).isEmpty)
        XCTAssertEqual(saved.frames, [11: earlier])
        XCTAssertEqual(Set(commit(home)), [11, 12])
        XCTAssertEqual(saved.frames, [11: earlier, 12: home])
    }

    func testFallbackAndHiddenRestorationAreWiredToFreshVisibility() throws {
        let source = try SourceText.code("Sources/BaneySpaces/Spaces.swift")
        let apply = try XCTUnwrap(SourceText.block(after: "private func apply(", in: source))
        XCTAssertTrue(apply.contains("verifyHidden(plan.hide, gen: gen)"))
        let activation = try XCTUnwrap(SourceText.block(after: "func appActivated(", in: source))
        XCTAssertTrue(activation.contains("hiddenCheck.cancel(pid)"))
        let verify = try XCTUnwrap(SourceText.block(after: "private func verifyHidden(", in: source))
        XCTAssertTrue(verify.contains("guard active, gen == generation") && verify.contains("HideVerification.schedule("))
        XCTAssertLessThan(try XCTUnwrap(verify.range(of: "guard !visible.isEmpty")).lowerBound,
                          try XCTUnwrap(verify.range(of: "checkpointParking(")).lowerBound)
        XCTAssertLessThan(try XCTUnwrap(verify.range(of: "HideVerification.commit(")).lowerBound,
                          try XCTUnwrap(verify.range(of: "WindowMoves.move(")).lowerBound)
        let hide = try XCTUnwrap(SourceText.block(after: "private func conceal(", in: source))
        XCTAssertTrue(hide.contains("hiddenCheck.request(pid)") && hide.contains("Windows.allOffscreen(Set(stillHiddenTargets.map"))
        XCTAssertLessThan(try XCTUnwrap(hide.range(of: "apps.filter(hiddenCheck.mayHide)")).lowerBound,
                          try XCTUnwrap(hide.range(of: "app.hide()")).lowerBound)
        let checkpoint = try XCTUnwrap(SourceText.block(after: "private func checkpointParking(", in: source))
        let stale = try XCTUnwrap(SourceText.block(after: "guard self.active, self.generation == gen else", in: checkpoint))
        XCTAssertTrue(stale.contains("self.recoverySnapshot") && stale.contains("current.save(to: Spaces.framesURL)"))
    }
}
