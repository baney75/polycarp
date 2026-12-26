import XCTest
@testable import BaneySpacesCore

final class TilingOrderTests: XCTestCase {
    private func windows(_ style: TileStyle = .dwindle, count: WindowID = 4) -> FakeWindows {
        var f = FakeWindows()
        f.engine.apply(FakeWindows.options { $0.style = style })
        for id in 1...count {
            f.open(id, frame: CGRect(x: 700 - Int(id) * 40, y: 30, width: 800, height: 600))
        }
        f.focused = 2
        return f
    }

    func testSameAppWritesFrontFirstThenVisualOrderAndRetriesOnlyRefusals() {
        let f = windows()
        for reversed in [true, false] {
            var shot = f.shot, e = f.engine
            if reversed { shot.windows.reverse() }
            let first = e.plan(shot)
            XCTAssertEqual(e.windows(of: 1), [4, 3, 2, 1])
            XCTAssertEqual(first.map(\.id), [2, 4, 3, 1])
            let targets = Dictionary(uniqueKeysWithValues: first.map { ($0.id, $0.to) })
            for i in shot.windows.indices where shot.windows[i].id != 2 && shot.windows[i].id != 3 {
                shot.windows[i].frame = targets[shot.windows[i].id]!
            }
            XCTAssertTrue(e.landed(Dictionary(uniqueKeysWithValues: shot.windows.map { ($0.id, $0.frame) })))
            XCTAssertEqual(e.plan(shot).map(\.id), [2, 3])
            for i in shot.windows.indices { shot.windows[i].frame = targets[shot.windows[i].id]! }
            _ = e.landed(targets)
            XCTAssertTrue(e.plan(shot).isEmpty)
            e.apply(TilingOptions())
            let restore = e.plan(shot)
            XCTAssertEqual(restore.map(\.id), [1, 2, 3, 4])
            XCTAssertEqual(restore.map(\.to), f.shot.windows.map(\.frame))
        }
    }

    func testMainSwapUsesTheSameNeighborAsFocus() {
        for portrait in [false, true] {
            var f = windows(.main)
            if portrait { f.shown[1]!.area.size = CGSize(width: 920, height: 1500) }
            f.rest()
            f.engine.focused(1)
            f.engine.focused(4)
            let way: TileDirection = portrait ? .down : .right
            XCTAssertEqual(f.engine.run(.focus(way), on: 1, focused: 4), .focus(1))
            XCTAssertEqual(f.engine.run(.move(way), on: 1, focused: 4), .changed)
            XCTAssertEqual(f.tiled(1), [1, 3, 2, 4])
            XCTAssertEqual(f.engine.run(.move(way), on: 1, focused: 4), .cross(way, carrying: 4))
        }
    }

    func testSimultaneousReturnAfterAChangeIgnoresWindowServerOrder() {
        var f = windows(count: 6)
        f.rest()
        for id in [WindowID(3), 4, 5] { f.wins[id]!.w.away = true }
        f.rest()
        f.open(7)
        f.rest()
        for id in [WindowID(3), 4, 5] { f.wins[id]!.w.away = false }
        var a = f.engine, b = f.engine, other = f.shot
        other.windows.reverse()
        let first = a.plan(f.shot), second = b.plan(other)
        XCTAssertEqual(a.windows(of: 1), b.windows(of: 1))
        XCTAssertEqual(a.frames(1), b.frames(1))
        XCTAssertEqual(first, second)
        XCTAssertEqual(a.windows(of: 1), [6, 5, 4, 3, 2, 7, 1])
    }

    func testReturningTogetherRestoresExactSlotsWhenNothingElseChanged() {
        for style in [TileStyle.dwindle, .columns, .main, .scrolling] {
            var f = windows(style, count: 6)
            f.rest()
            let before = f.engine.frames(1)
            for id in [WindowID(2), 4, 5] { f.wins[id]!.w.away = true }
            f.rest()
            XCTAssertEqual(f.tiled(1), [6, 3, 1])
            for id in [WindowID(2), 4, 5] { f.wins[id]!.w.away = false }
            f.rest()
            XCTAssertEqual(f.tiled(1), [6, 5, 4, 3, 2, 1])
            XCTAssertEqual(f.engine.frames(1), before)
            XCTAssertEqual(f.rest(), 0)
        }
    }

    func testOverflowKeepsRecentTilesAndTheOriginalTree() {
        var f = windows(.columns, count: 12)
        _ = f.engine.plan(f.shot)
        for id in WindowID(1)...12 { f.engine.minimums[id] = CGSize(width: 500, height: 200) }
        f.engine.focused(8)
        f.engine.focused(1)
        let solved = f.engine.tiles(1)
        XCTAssertEqual(solved.stacked, [3, 4, 5, 6, 7, 9, 10, 11, 12])
        XCTAssertEqual(solved.own.keys.sorted(), [1, 2, 8])
        XCTAssertEqual(solved.own[8]?.minX, 8)
        XCTAssertEqual(solved.own[1]?.maxX, 1720)
        XCTAssertEqual(f.tiled(1), Array((WindowID(1)...12).reversed()))
    }
}
