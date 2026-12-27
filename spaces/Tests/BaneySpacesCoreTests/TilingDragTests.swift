import AppKit
import XCTest
@testable import BaneySpacesCore

final class TilingDragTests: XCTestCase {
    private let frame = CGRect(x: 100, y: 100, width: 400, height: 300)
    private let p = CGPoint(x: 700, y: 500)

    private func drag(_ to: CGRect?...) -> TilingDrag {
        var d = TilingDrag(window: 5, press: frame)
        for f in to { d.saw(f) }
        return d
    }

    private func end(_ d: TilingDrag, at point: CGPoint? = CGPoint(x: 700, y: 500), floating: Bool = false, taken: Bool = false,
                     under: DisplayKey? = "main") -> TilingDrag.Release {
        d.release(at: point, floating: floating, taken: taken, under: under, home: "main")
    }

    func testCaptureShortcutDoesNotFloatEvenWhenCommandComesUpFirst() {
        var d = drag(frame.offsetBy(dx: 40, dy: 0))
        XCTAssertTrue(d.wantsFloat(.shift, flags: .shift))
        // No movement between the modifier changes.
        XCTAssertFalse(d.wantsFloat(.shift, flags: [.command, .shift]))
        XCTAssertEqual(end(d, floating: d.wantsFloat(.shift, flags: .shift)), .drop(p))
        XCTAssertFalse(d.wantsFloat(.shift, flags: []))
        XCTAssertTrue(d.wantsFloat(.shift, flags: [.shift, .capsLock, .function]))
        XCTAssertFalse(d.wantsFloat(.shift, flags: [.command, .shift]))
        XCTAssertFalse(d.wantsFloat(.shift, flags: .command))
        XCTAssertTrue(d.wantsFloat(.shift, flags: .shift))
        XCTAssertEqual(end(d, floating: d.wantsFloat(.shift, flags: [.shift, .command])), .drop(p))
        var next = drag(frame.offsetBy(dx: 10, dy: 0))
        let float = next.wantsFloat(.shift, flags: .shift)
        XCTAssertEqual(end(next, floating: float), .float)
    }

    func testStationaryPreviewAndReleaseAgreeAfterShortcut() {
        let moved = frame.offsetBy(dx: 40, dy: 0)
        let ordinary = TileDropTarget(frame: frame, intent: .swap)
        let floating = TileDropTarget(frame: moved, intent: .float)
        var d = drag(moved)
        XCTAssertEqual(d.preview(.shift, flags: .shift, drop: ordinary), floating)
        XCTAssertEqual(d.preview(.shift, flags: [.shift, .command], drop: ordinary), ordinary)
        XCTAssertEqual(d.preview(.shift, flags: .shift, drop: ordinary), ordinary)
        let afterChord = d.wantsFloat(.shift, flags: .shift)
        XCTAssertEqual(end(d, floating: afterChord), .drop(p))
        XCTAssertNil(d.preview(.shift, flags: [], drop: nil))
        XCTAssertEqual(d.preview(.shift, flags: .shift, drop: ordinary), floating)
        d.saw(nil)
        XCTAssertNil(d.preview(.shift, flags: .shift, drop: ordinary))
        d.saw(moved)
        XCTAssertNil(d.preview(.shift, flags: [], drop: ordinary))
        var cancelled = drag(moved)
        cancelled.cancelled = true
        XCTAssertNil(cancelled.preview(.shift, flags: .shift, drop: ordinary))
        var resize = drag(frame.insetBy(dx: 4, dy: 0))
        XCTAssertNil(resize.preview(.shift, flags: .shift, drop: ordinary))
    }

    func testOnlyConfiguredModifierAloneFloats() {
        let keys: [(Surfaces.Tiling.FloatModifier, NSEvent.ModifierFlags)] =
            [(.shift, .shift), (.control, .control), (.option, .option), (.command, .command)]
        for (modifier, key) in keys {
            var d = drag(frame.offsetBy(dx: 40, dy: 0))
            XCTAssertFalse(d.wantsFloat(.none, flags: key))
            XCTAssertTrue(d.wantsFloat(modifier, flags: key))
            for (_, other) in keys where key != other {
                XCTAssertFalse(d.wantsFloat(modifier, flags: key.union(other)))
                XCTAssertFalse(d.wantsFloat(modifier, flags: key))
                XCTAssertFalse(d.wantsFloat(modifier, flags: other))
                XCTAssertTrue(d.wantsFloat(modifier, flags: key))
            }
        }
    }

    func testTheFirstChangeSaysWhatTheDragIs() {
        XCTAssertEqual(drag(frame, nil).phase, .still)
        XCTAssertEqual(drag(frame.offsetBy(dx: 1, dy: 0)).phase, .still, "a point is no drag")
        XCTAssertEqual(drag(frame.offsetBy(dx: 30, dy: 0)).phase, .moving)
        XCTAssertEqual(drag(frame.offsetBy(dx: 0, dy: 30)).phase, .moving, "straight down")
        XCTAssertEqual(drag(CGRect(x: 100, y: 100, width: 400, height: 340)).phase, .resizing, "the bottom edge")
        XCTAssertEqual(drag(CGRect(x: 100, y: 100, width: 401, height: 301)).phase, .still, "an app's own point of rounding is no pull")
        XCTAssertEqual(drag(CGRect(x: 60, y: 100, width: 440, height: 300)).phase, .resizing, "the left edge moves the window too")
        XCTAssertEqual(drag(frame.offsetBy(dx: 30, dy: 0), CGRect(x: 60, y: 100, width: 200, height: 300)).phase, .moving)
        XCTAssertEqual(drag(CGRect(x: 100, y: 100, width: 440, height: 300), frame.offsetBy(dx: 30, dy: 0)).phase, .resizing)
    }

    func testWhatAReleaseDoes() {
        let moving = drag(frame.offsetBy(dx: 30, dy: 0)), pulled = drag(CGRect(x: 100, y: 100, width: 440, height: 300))
        XCTAssertEqual(end(drag(frame)), .nothing, "a click")
        XCTAssertEqual(end(moving), .drop(p))
        XCTAssertEqual(end(moving, floating: true), .float)
        XCTAssertEqual(end(moving, under: "side"), .across("side", p))
        XCTAssertEqual(end(moving, under: nil), .drop(p))
        XCTAssertEqual(end(moving, taken: true), .nothing, "the overview took it")
        XCTAssertEqual(end(moving, at: nil), .back, "nothing says where it was let go")
        XCTAssertEqual(end(pulled), .resize)
        XCTAssertEqual(end(pulled, floating: true), .resize, "the key floats a window that is carried")
        XCTAssertEqual(end(pulled, under: "side"), .resize)
    }

    func testADragTheOverviewCoveredAndDidNotTakeGoesBack() {
        let covered = drag(frame.offsetBy(dx: 0, dy: -30), nil, frame.offsetBy(dx: 200, dy: 0))
        XCTAssertTrue(covered.covered)
        XCTAssertEqual(end(covered), .back, "let go over the overview, over no tile it showed")
        XCTAssertEqual(end(covered, under: "side"), .back)
        XCTAssertEqual(end(covered, taken: true), .nothing, "a workspace took it")
        XCTAssertFalse(drag(frame, nil, frame.offsetBy(dx: 30, dy: 0)).covered, "no frame before it moved is no overview")
    }

    func testEscapeSendsItBack() {
        for var d in [drag(frame.offsetBy(dx: 30, dy: 0)), drag(CGRect(x: 100, y: 100, width: 440, height: 300))] {
            d.cancelled = true
            XCTAssertEqual(end(d), .back)
            XCTAssertEqual(end(d, floating: true), .back)
            XCTAssertEqual(end(d, taken: true), .nothing)
        }
    }

    func testItWaitsUntilTheWindowHoldsStill() {
        var d = drag()
        let looks = (0..<9).map { d.settled(frame.offsetBy(dx: Double(min($0, 3)), dy: 0)) }
        XCTAssertEqual(looks.firstIndex(of: true), 4, "still from the fourth look, confirmed on the fifth")
        var still = drag()
        XCTAssertEqual((0..<9).map { _ in still.settled(frame) }.firstIndex(of: true), 1, "two identical non-nil reads at 10 ms")
        var missing = drag()
        XCTAssertEqual((0..<5).map { _ in missing.settled(nil) }.firstIndex(of: true), nil, "transient nil bounds never settle early")
        var restless = drag()
        XCTAssertEqual((0..<40).map { restless.settled(frame.offsetBy(dx: Double($0), dy: 0)) }.firstIndex(of: true), 24, "nor later than 250 ms")
    }

    func testDropTargetReportsSwapSplitEdgeGroupAndAcrossDisplayWithFrames() throws {
        var e = TilingEngine()
        var o = TilingOptions()
        o.everywhere = true
        e.apply(o)
        let area1 = CGRect(x: 0, y: 25, width: 1600, height: 1000)
        let area2 = CGRect(x: 1600, y: 25, width: 1600, height: 1000)
        let windows = [
            TilingWindow(id: 1, pid: 7, bundle: "app", workspace: 1, frame: CGRect(x: 40, y: 60, width: 700, height: 500)),
            TilingWindow(id: 2, pid: 7, bundle: "app", workspace: 1, frame: CGRect(x: 840, y: 60, width: 700, height: 500)),
            TilingWindow(id: 3, pid: 8, bundle: "app", workspace: 2, frame: CGRect(x: 1640, y: 60, width: 700, height: 500)),
        ]
        let shot = TilingShot(windows: windows, shown: [1: .init(display: "D1", area: area1), 2: .init(display: "D2", area: area2)], focused: 1)
        _ = e.plan(shot)
        let w1 = try XCTUnwrap(e.tile(of: 1))
        let w2 = try XCTUnwrap(e.tile(of: 2))

        // Own tile and off-area points return nil.
        XCTAssertNil(e.dropTarget(1, at: CGPoint(x: w1.midX, y: w1.midY)))
        XCTAssertNil(e.dropTarget(1, at: CGPoint(x: -50, y: -50)))

        // Swap, split, and edge match dropFrame's geometry and report exact intents.
        let swapPt = CGPoint(x: w2.midX, y: w2.midY)
        let swap = try XCTUnwrap(e.dropTarget(1, at: swapPt))
        XCTAssertEqual(swap.intent, .swap)
        XCTAssertEqual(swap.frame, e.dropFrame(1, at: swapPt))
        XCTAssertEqual(swap.frame, w2)

        let splitPt = CGPoint(x: w2.midX, y: w2.minY + 30)
        let split = try XCTUnwrap(e.dropTarget(1, at: splitPt))
        XCTAssertEqual(split.intent, .split(.up))
        XCTAssertEqual(split.frame, e.dropFrame(1, at: splitPt))
        XCTAssertGreaterThan(split.frame.width, 0)

        let edgePt = CGPoint(x: area1.maxX - 4, y: w2.midY)
        let edge = try XCTUnwrap(e.dropTarget(1, at: edgePt))
        XCTAssertEqual(edge.intent, .edge(.right))
        XCTAssertEqual(edge.frame, e.dropFrame(1, at: edgePt))
        XCTAssertGreaterThan(edge.frame.width, 0)

        // Across display reports .acrossDisplay with the landing frame on D2.
        let acrossPt = CGPoint(x: area2.midX, y: area2.midY)
        let across = try XCTUnwrap(e.dropTarget(1, at: acrossPt))
        XCTAssertEqual(across.intent, .acrossDisplay)
        XCTAssertEqual(across.frame, e.dropFrame(1, at: acrossPt))
        XCTAssertTrue(area2.contains(across.frame))

        // Joining a tab group returns full-tile union while dropFrame stays on the tab strip.
        XCTAssertEqual(e.run(.group, on: 1, focused: 2), .changed)
        _ = e.plan(shot)
        let strip = try XCTUnwrap(e.tabs(1).first)
        let stripPt = CGPoint(x: strip.frame.midX, y: strip.frame.midY)
        let join = try XCTUnwrap(e.dropTarget(1, at: stripPt))
        XCTAssertEqual(join.intent, .joinGroup)
        XCTAssertEqual(e.dropFrame(1, at: stripPt), strip.frame)
        XCTAssertGreaterThan(join.frame.height, strip.frame.height, "joinGroup outline covers the group tile plus tab strip")

        // Post-command state accessors reflect toggles on and off for HUD announcements.
        XCTAssertTrue(e.isGrouped(2, on: 1))
        XCTAssertEqual(e.run(.group, on: 1, focused: 2), .changed)
        XCTAssertFalse(e.isGrouped(2, on: 1))

        XCTAssertEqual(e.run(.zoom(.screen), on: 1, focused: 1), .changed)
        XCTAssertEqual(e.zoom(of: 1, on: 1), .screen)
        XCTAssertEqual(e.run(.zoom(.screen), on: 1, focused: 1), .changed)
        XCTAssertNil(e.zoom(of: 1, on: 1))

        XCTAssertEqual(e.run(.float, on: 1, focused: 1), .changed)
        XCTAssertTrue(e.isFloating(1))
        XCTAssertEqual(e.run(.float, on: 1, focused: 1), .changed)
        XCTAssertFalse(e.isFloating(1))
    }
}
