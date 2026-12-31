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

    func testEveryDroppedMessageReplansFromTheActualFrame() throws {
        let d = r(0, 0, 1000, 1000), a = r(700, 0, 300, 800), b = r(0, 700, 800, 300)
        for drop in 0...3 {
            var f = FakeWindows(area: b.insetBy(dx: -8, dy: -8))
            f.open(1, frame: a)
            var frame = a, history: [CGRect] = []
            func send(_ next: CGRect) -> Bool {
                if history.count + 1 != drop { frame = next }
                history.append(frame)
                return true
            }
            let attempts = drop == 0 ? 1 : 2
            for attempt in 1...attempts {
                let m = try XCTUnwrap(f.engine.plan(f.shot).first)
                XCTAssertEqual(m.from, frame)
                XCTAssertEqual(m.to, b)
                if drop == 3 && attempt == 2 { XCTAssertEqual(FrameSteps.order(from: m.from, to: b, display: d), [.size]) }
                let result = FrameSteps.deliver(from: m.from, to: m.to, display: d, origin: { frame.origin }, size: { frame.size },
                    move: { send(CGRect(origin: $0, size: frame.size)) }, resize: { send(CGRect(origin: frame.origin, size: $0)) })
                if attempt == 1 {
                    XCTAssertEqual(result, drop == 1 || drop == 2 ? .incomplete : .staged)
                    XCTAssertEqual(history.count, drop == 0 ? 3 : drop)
                }
                f.engine.flying([1], incomplete: result == .incomplete ? [1] : [], staged: result == .staged ? [1] : [])
                f.wins[1]!.w.frame = frame
                XCTAssertEqual(f.engine.landed([1: frame]), attempt < attempts)
                XCTAssertNil(f.engine.minimums[1])
            }
            XCTAssertEqual(frame, b)
            XCTAssertTrue(history.allSatisfy { d.contains($0) })
            if drop == 0 { XCTAssertEqual(history, [r(700, 0, 300, 300), r(0, 700, 300, 300), b]) }
            XCTAssertTrue(f.engine.plan(f.shot).isEmpty)
        }
    }

    func testRoundedStageOnlyRetriesSubstantialMissingGrowth() throws {
        let d = r(0, 0, 1000, 1000), a = r(700, 0, 300, 800)
        for width: CGFloat in [310, 324, 800] {
            let target = r(0, 700, width, 300)
            var f = FakeWindows(area: target)
            f.engine.apply(FakeWindows.options { $0.gaps = TileGaps(inner: 0, outer: 0) })
            f.open(1, frame: a)
            let first = try XCTUnwrap(f.engine.plan(f.shot).first)
            XCTAssertEqual(first.to, target)
            var frame = a
            let result = FrameSteps.deliver(from: a, to: target, display: d, origin: { frame.origin }, size: { frame.size },
                move: { frame.origin = $0; return true }, resize: { _ in
                    // Width stays on a 300-point cell boundary or the last size message is lost.
                    frame.size = CGSize(width: 300, height: width == 800 ? 296 : 300)
                    return true
                })
            XCTAssertEqual(result, .staged)
            f.engine.flying([1], staged: [1])
            f.wins[1]!.w.frame = frame
            XCTAssertEqual(f.engine.landed([1: frame]), width == 800)
            f.look()
            XCTAssertEqual(f.log.count, width == 800 ? 1 : 0)
            if width == 800 {
                let retry = try XCTUnwrap(f.log.first?.0)
                XCTAssertEqual(FrameSteps.order(from: retry.from, to: retry.to, display: d), [.size])
                XCTAssertEqual(f.wins[1]!.w.frame, target)
            }
            XCTAssertTrue(f.engine.plan(f.shot).isEmpty)
        }
    }

    func testAdjustmentCanInvalidateEvenWhenBothPlannedIntermediatesFit() {
        let d = r(0, 0, 1000, 1000), b = r(600, 0, 400, 300)
        for a in [r(0, 0, 400, 500), r(0, 0, 300, 300)] {
            var frame = a, history: [CGRect] = []
            let result = FrameSteps.deliver(from: a, to: b, display: d, origin: { frame.origin }, size: { frame.size },
                move: { p in
                    frame.origin = CGPoint(x: p.x + 8, y: p.y)
                    history.append(frame)
                    return true
                }, resize: { size in
                    frame.size = CGSize(width: size.width + 8, height: size.height)
                    history.append(frame)
                    return true
                })
            XCTAssertEqual(result, .incomplete)
            XCTAssertEqual(history, [a.width == 400 ? r(0, 0, 408, 300) : r(608, 0, 300, 300)])
            XCTAssertTrue(history.allSatisfy { d.contains($0) })
        }
    }

    func testOutlyingEndpointsRetainHalfPointTolerance() {
        let d = r(0, 0, 1000, 1000), a = r(700, 0, 300.5, 800), b = r(0, 200.5, 800, 799.5)
        XCTAssertEqual(FrameSteps.order(from: a, to: b, display: d), [.position, .size])
        XCTAssertEqual(FrameSteps.order(from: b, to: a, display: d), [.size, .position])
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
                XCTAssertNil(f.engine.minimums[1])
            }
            XCTAssertTrue(f.engine.plan(f.shot).isEmpty)
        }
    }

    func testMissingOrFractionallyUnsafeReadStopsBeforeTheDependentMessage() {
        let d = r(0, 0, 1000, 1000), a = r(700, 0, 300, 800), b = r(0, 700, 800, 300)
        for height: CGFloat? in [nil, 300.5, 300] {
            var sent = 0
            let result = FrameSteps.deliver(from: a, to: b, display: d,
                origin: { CGPoint(x: 0, y: 700.5) }, size: { height.map { CGSize(width: 300, height: $0) } },
                move: { _ in sent += 1; return true }, resize: { _ in sent += 1; return true })
            XCTAssertEqual(result, .incomplete)
            XCTAssertEqual(sent, height == 300 ? 2 : 1)
        }
        XCTAssertEqual(FrameSteps.order(from: r(700, 0, 300, 300.5), to: b, display: d), [.stage, .position, .size])
    }

    func testProductionDispatchAndTrappedOrUnknownResults() throws {
        let source = try SourceText.code("Sources/BaneySpacesCore/FrameSteps.swift")
        let entry = try XCTUnwrap(SourceText.block(after: "public static func order(", in: source))
        XCTAssertTrue(entry.contains("select(from: from, to: to, display: display, native: bloodPlan)"))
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
