import XCTest
@testable import BaneySpacesCore

/// spec/tiling-speed.md R-TS9, cases 31 to 35: a frame is sent so the window never shows one in between that the
/// display clamps or that lies outside both frames.
final class FrameStepsTests: XCTestCase {
    private let display = CGRect(x: 0, y: 0, width: 1512, height: 982)

    private func r(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> CGRect { CGRect(x: x, y: y, width: w, height: h) }

    /// The trace of 2026-11-26: sized first, the window was clamped to 1512 - 92 = 1420 wide on its way.
    func testCase31AWindowGrowingLeftMovesFirst() {
        XCTAssertEqual(FrameSteps.order(from: r(92, 40, 744, 934), to: r(8, 40, 1496, 934), display: display), [.position, .size])
    }

    func testCase32TheSameSizeIsOnlyMoved() {
        XCTAssertEqual(FrameSteps.order(from: r(8, 40, 744, 934), to: r(760, 40, 744, 934), display: display), [.position])
    }

    func testCase33TheSamePlaceIsOnlySized() {
        XCTAssertEqual(FrameSteps.order(from: r(8, 40, 744, 934), to: r(8, 40, 1496, 934), display: display), [.size])
    }

    func testCase34AWindowShrinkingRightIsSizedFirst() {
        XCTAssertEqual(FrameSteps.order(from: r(8, 40, 1496, 934), to: r(760, 40, 744, 934), display: display), [.size, .position])
    }

    /// Off the display's right edge moved first, off its bottom sized first: shrink just the width first.
    func testCase35NeitherFitsStagesThenMoves() {
        let d = r(0, 40, 1512, 985)
        XCTAssertEqual(FrameSteps.order(from: r(700, 600, 800, 300), to: r(750, 40, 760, 985), display: d), [.stage, .position, .size])
        XCTAssertEqual(FrameSteps.order(from: r(92, 40, 744, 934), to: r(8, 40, 1496, 934), display: nil), [.size, .position, .size])
    }

    /// Whichever two messages are chosen, the window between them stays on the display, so it is never clamped.
    func testNothingInBetweenLeavesTheDisplay() {
        var seed: UInt64 = 7
        func next(_ n: CGFloat) -> CGFloat {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return CGFloat((seed >> 33) % UInt64(n))
        }
        for _ in 0..<2000 {
            let a = r(next(700), 40 + next(400), 100 + next(800), 100 + next(500))
            let b = r(next(700), 40 + next(400), 100 + next(800), 100 + next(500))
            let steps = FrameSteps.order(from: a, to: b, display: display)
            guard steps.count == 2 else { continue }
            let mid = steps[0] == .position ? CGRect(origin: b.origin, size: a.size) : CGRect(origin: a.origin, size: b.size)
            XCTAssertTrue(display.insetBy(dx: -0.5, dy: -0.5).contains(mid), "\(a) to \(b): \(mid)")
        }
    }

    func testNoWorkAndConservativeFallbacks() {
        let a = r(700, 0, 300, 800), b = r(0, 700, 800, 300)
        XCTAssertEqual(FrameSteps.order(from: a, to: a, display: display), [])
        for d: CGRect? in [nil, .zero, .null, .infinite, r(0, 0, 900, 900)] {
            XCTAssertEqual(FrameSteps.order(from: a, to: b, display: d), [.size, .position, .size])
        }
    }

    func testDroppedStageOrMoveNeverExposesAnOverflowAndReplans() {
        let d = r(0, 0, 1000, 1000), a = r(700, 0, 300, 800), b = r(0, 700, 800, 300)
        for drop in [0, 1, 2] {
            var frame = a, history: [CGRect] = [], sent = 0
            func attempt() -> FrameSteps.Delivery {
                FrameSteps.deliver(from: frame, to: b, display: d, origin: { frame.origin }, size: { frame.size },
                    move: { p in
                        sent += 1
                        if sent != drop { frame.origin = p }
                        history.append(frame)
                        return true
                    }, resize: { size in
                        sent += 1
                        if sent != drop { frame.size = size }
                        history.append(frame)
                        return true
                    })
            }
            if drop != 0 { XCTAssertEqual(attempt(), .incomplete); XCTAssertEqual(sent, drop) }
            XCTAssertEqual(attempt(), drop == 2 ? .complete : .staged)
            XCTAssertEqual(frame, b)
            XCTAssertTrue(history.allSatisfy { d.contains($0) })
            if drop == 0 { XCTAssertEqual(history, [r(700, 0, 300, 300), r(0, 700, 300, 300), b]) }
        }
    }

    func testNoUnsafeSecondMessageOnMissingRead() {
        let a = r(700, 0, 300, 800), b = r(0, 700, 800, 300)
        var sent = 0
        XCTAssertEqual(FrameSteps.deliver(from: a, to: b, display: r(0, 0, 1000, 1000),
            origin: { nil }, size: { nil }, move: { _ in XCTFail(); return true },
            resize: { _ in sent += 1; return true }), .incomplete)
        XCTAssertEqual(sent, 1)
    }

    func testIncompleteFramesConsumeTheirAttemptWithoutLearningAFalseFloor() throws {
        var f = FakeWindows()
        f.open(1)
        for i in 1...3 {
            _ = try XCTUnwrap(f.engine.plan(f.shot).first)
            f.engine.flying([1], incomplete: [1])
            f.wins[1]!.w.frame.size.width += 33
            XCTAssertEqual(f.engine.landed([1: f.wins[1]!.w.frame]), i < 3)
            XCTAssertNil(f.engine.minimums[1])
        }
        XCTAssertTrue(f.engine.plan(f.shot).isEmpty)
    }

    func testFinalStagedGrowthDroppedOnlyRetriesSize() throws {
        let d = r(0, 0, 1000, 1000), a = r(700, 0, 300, 800), b = r(0, 700, 800, 300)
        var f = FakeWindows(area: b.insetBy(dx: -8, dy: -8))
        f.open(1, frame: a)
        let first = try XCTUnwrap(f.engine.plan(f.shot).first)
        XCTAssertEqual(first.to, b)
        var frame = first.from, count = 0
        let result = FrameSteps.deliver(from: a, to: b, display: d, origin: { frame.origin }, size: { frame.size },
            move: { p in count += 1; frame.origin = p; return true },
            resize: { size in count += 1; if count != 3 { frame.size = size }; return true })
        XCTAssertEqual(result, .staged)
        f.engine.flying([1], staged: [1])
        f.wins[1]!.w.frame = frame
        XCTAssertTrue(f.engine.landed([1: frame]))
        f.look()
        let retry = try XCTUnwrap(f.log.first?.0)
        XCTAssertEqual(FrameSteps.order(from: retry.from, to: retry.to, display: d), [.size])
        XCTAssertEqual(f.log.count, 1)
        XCTAssertEqual(f.wins[1]!.w.frame, b)
        XCTAssertTrue(f.engine.plan(f.shot).isEmpty)
    }

    func testDispatchedFailuresCountEvenIfAXTimesOut() {
        XCTAssertEqual(FrameSteps.Delivery.interrupted.accounting(dispatched: false), .interrupted)
        let a = r(700, 0, 300, 800), b = r(0, 700, 800, 300)
        for failAt in [1, 2] {
            var f = FakeWindows(area: b.insetBy(dx: -8, dy: -8))
            f.open(1, frame: a)
            for i in 1...3 {
                XCTAssertEqual(f.engine.plan(f.shot).count, 1)
                var sent = 0
                let result = FrameSteps.deliver(from: a, to: b, display: r(0, 0, 1000, 1000),
                    origin: { nil }, size: { CGSize(width: 300, height: 300) },
                    move: { _ in sent += 1; return false }, resize: { _ in sent += 1; return failAt != 1 })
                XCTAssertEqual(sent, failAt)
                XCTAssertEqual(result.accounting(dispatched: sent > 0), .incomplete)
                f.engine.flying([1], incomplete: [1])
                XCTAssertEqual(f.engine.landed([1: a]), i < 3)
            }
            XCTAssertTrue(f.engine.plan(f.shot).isEmpty)
        }
    }

    func testFractionalOverflowStopsBeforeTheDependentMessage() {
        let d = r(0, 0, 1000, 1000), a = r(700, 0, 300, 800), b = r(0, 700, 800, 300)
        for first in [true, false] {
            var sent = 0
            let result = FrameSteps.deliver(from: a, to: b, display: d,
                origin: { CGPoint(x: 0, y: 700.5) }, size: { CGSize(width: 300, height: first ? 300.5 : 300) },
                move: { _ in sent += 1; return true }, resize: { _ in sent += 1; return true })
            XCTAssertEqual(result, .incomplete)
            XCTAssertEqual(sent, first ? 1 : 2)
        }
        XCTAssertEqual(FrameSteps.order(from: r(700, 0, 300, 300.5), to: b, display: d), [.stage, .position, .size])
    }

    func testProductionDispatchAndTrappedOrUnknownResults() {
        let a = r(0, 0, 500, 300), b = r(100, 0, 500, 300)
        var invoked = 0
        let chosen = FrameSteps.select(from: a, to: b, display: display) { _, _, _ in invoked += 1; return .resize }
        #if BLOOD_LAUNCHER
        XCTAssertEqual(invoked, 1)
        XCTAssertEqual(chosen, [.size])
        #else
        XCTAssertEqual(invoked, 0)
        XCTAssertEqual(chosen, [.position])
        #endif
        for (code, trap): (Int32, Int32) in [(0, 1), (99, 0)] {
            XCTAssertEqual(FrameSteps.select(from: a, to: b, display: display) { _, _, _ in
                FrameSteps.decode(code, trap: trap)
            }, [.position])
        }
    }

    func testOffsetDisplaysMatchTheReference() {
        var state: UInt64 = 11
        func next(_ bound: Int) -> CGFloat {
            state = state &* 6364136223846793005 &+ 1
            return CGFloat((state >> 32) % UInt64(bound))
        }
        for _ in 0..<3000 {
            let d = r(next(4000) - 2000, next(2000) - 1000, 1200, 900)
            func frame() -> CGRect {
                let w = next(1100) + 100, h = next(800) + 100
                return r(d.minX + next(Int(1201 - w)), d.minY + next(Int(901 - h)), w, h)
            }
            let a = frame(), b = frame()
            let expected = FrameSteps.swiftPlan(a, b, d)
            #if BLOOD_LAUNCHER
            XCTAssertEqual(FrameSteps.bloodPlan(a, b, d), expected)
            #endif
            XCTAssertEqual(FrameSteps.order(from: a, to: b, display: d), expected.steps)
        }
    }
}
