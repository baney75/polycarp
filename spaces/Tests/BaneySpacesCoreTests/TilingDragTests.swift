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

    func testDropTargetReportsSwapSplitAndEdgeIntents() throws {
        var e = TilingEngine()
        var o = TilingOptions()
        o.everywhere = true
        e.apply(o)
        let area = CGRect(x: 0, y: 25, width: 1600, height: 1000)
        let windows = [1, 2].map { TilingWindow(id: WindowID($0), pid: 7, bundle: "app", workspace: 1, frame: CGRect(x: 40, y: 60, width: 700, height: 500)) }
        _ = e.plan(TilingShot(windows: windows, shown: [1: .init(display: "D1", area: area)], focused: 1))
        let w2 = try XCTUnwrap(e.tile(of: 2))
        XCTAssertEqual(e.dropTarget(1, at: CGPoint(x: w2.midX, y: w2.midY))?.intent, .swap)
        XCTAssertEqual(e.dropTarget(1, at: CGPoint(x: w2.midX, y: w2.minY + 30))?.intent, .split(.up))
        XCTAssertEqual(e.dropTarget(1, at: CGPoint(x: area.maxX - 4, y: w2.midY))?.intent, .edge(.right))
    }
}
