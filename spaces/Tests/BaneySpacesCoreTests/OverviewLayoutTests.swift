@testable import BaneySpacesCore
import XCTest

/// spec/overview.md, "Checks every platform runs": no overlap, nothing lost, every workspace reachable, at every load.
final class OverviewLayoutTests: XCTestCase {
    private let area = CGRect(x: 48, y: 48, width: 1416, height: 800)

    private func assertSound(_ plan: OverviewLayout.Plan, in area: CGRect? = nil, file: StaticString = #filePath, line: UInt = #line) {
        let area = area ?? self.area
        let all = plan.all
        XCTAssertEqual(Set(all.keys), Set(1...9), "every workspace is reachable", file: file, line: line)
        let rects = Array(all.values)
        for (i, a) in rects.enumerated() {
            XCTAssertTrue(area.insetBy(dx: -0.5, dy: -0.5).contains(a), "\(a) stays on screen", file: file, line: line)
            XCTAssertGreaterThan(a.width, 40, file: file, line: line)
            XCTAssertGreaterThan(a.height, 40, file: file, line: line)
            for b in rects[(i + 1)...] {
                XCTAssertFalse(a.insetBy(dx: 0.5, dy: 0.5).intersects(b), "\(a) overlaps \(b)", file: file, line: line)
            }
        }
    }

    func testDragAndCarryKeepActualDestinationReadable() throws {
        let card = CGSize(width: 312, height: 54)
        for size in [CGSize(width: 1512, height: 945), CGSize(width: 800, height: 600)] {
            for windows in [[1: 3, 2: 2, 3: 1, 4: 1], [1: 7], [6: 1], Dictionary(uniqueKeysWithValues: (1...9).map { ($0, 1) })] {
                let plan = OverviewLayout.viewport(windows: windows, current: 1, size: size)
                let source = try XCTUnwrap(ProductRenderPlan.dragSource(in: windows.mapValues { Array(0..<$0) }))
                let target = try XCTUnwrap(OverviewLayout.sampleDestination(from: source.workspace, in: plan))
                XCTAssertEqual(target.workspace, source.workspace == 6 ? 2 : 6)
                XCTAssertEqual(plan.all.filter { $0.value.contains(target.point) }.keys.sorted(), [target.workspace])
                let slot = plan.slots[target.workspace]
                let center = OverviewLayout.previewCenter(pointer: target.point, slot: slot, card: card, in: size)
                if let slot {
                    XCTAssertEqual(center.y + card.height / 2, slot.minY - 10)
                    XCTAssertEqual(center.x, target.point.x)
                } else {
                    XCTAssertEqual(center, target.point)
                }
                for carrying in [true, false] {
                    XCTAssertTrue(OverviewLayout.dragHint(target: target.workspace, carrying: carrying).hasSuffix("workspace \(target.workspace)"))
                    XCTAssertEqual(OverviewLayout.dragHint(target: nil, carrying: carrying),
                                   carrying ? "Let go over a workspace to move the window there  ·  Anywhere else leaves it here"
                                            : "Drop on a workspace to move the window there")
                }
            }
        }
    }

    func testViewerOnlyOffsetsOverACompactDestination() throws {
        let tiles = [1: [Int](), 2: [1, 2]]
        let size = CGSize(width: 1280, height: 800)
        let plan = OverviewLayout.viewport(windows: tiles.mapValues(\.count), current: 1, size: size)
        let slot = try XCTUnwrap(plan.slots[6])
        for target: Int? in [6, 2, 1, nil] {
            let r = target.flatMap { plan.all[$0] } ?? .zero
            let pointer = CGPoint(x: r.midX + 7, y: r.midY + 5)
            let compact = OverviewLayout.previewSlot(target: target, current: 1, tiles: tiles, frames: plan.all)
            let center = OverviewLayout.previewCenter(pointer: pointer, slot: compact, card: CGSize(width: 312, height: 52), in: size)
            XCTAssertEqual(center, target == 6 ? CGPoint(x: pointer.x, y: slot.minY - 36) : pointer)
        }
        let viewer = try Repo.code("Sources/BaneySpaces/Viewer.swift")
        XCTAssertTrue(viewer.contains("OverviewLayout.previewSlot(target: model.dropTarget, current: model.current,"))
        XCTAssertTrue(viewer.contains("LiftedCardLayout(pointer: drag.location, slot: slot,"))
        XCTAssertTrue(viewer.contains("OverviewLayout.previewCenter(pointer: pointer, slot: slot,"))
    }

    func testHighSlotAndScreenEdges() {
        for x: CGFloat in [0, 744] {
            let slot = CGRect(x: x, y: 2, width: 56, height: 56)
            let center = OverviewLayout.previewCenter(pointer: CGPoint(x: slot.midX, y: slot.midY),
                slot: slot, card: CGSize(width: 312, height: 52), in: CGSize(width: 800, height: 600))
            XCTAssertEqual(center.y - 26, slot.maxY + 10)
            XCTAssertEqual(center.x, x == 0 ? 156 : 644)
        }
    }

    func testDonovansLoadGivesTheBusyWorkspaceTheScreen() {
        // His report: workspace 1 holding seven windows, the rest empty.
        let plan = OverviewLayout.plan(windows: [1: 7], current: 1, in: area)
        assertSound(plan)
        XCTAssertEqual(Set(plan.tiles.keys), [1])
        XCTAssertEqual(Set(plan.slots.keys), Set(2...9), "eight empty workspaces no longer take the screen")
        let tile = plan.tiles[1]!
        XCTAssertEqual(tile.width, area.width, accuracy: 0.5)
        XCTAssertGreaterThan(tile.height, area.height * 0.85)
    }

    func testEmptySlotsAreSmallAndInARow() {
        let plan = OverviewLayout.plan(windows: [1: 2], current: 1, in: area)
        let slots = plan.slots.values
        XCTAssertEqual(Set(slots.map(\.minY)).count, 1)
        for s in slots { XCTAssertEqual(s.width, OverviewLayout.slotSize) }
    }

    func testTheCurrentWorkspaceIsATileEvenWhenEmpty() {
        let plan = OverviewLayout.plan(windows: [2: 3], current: 5, in: area)
        XCTAssertNotNil(plan.tiles[5])
        XCTAssertNotNil(plan.tiles[2])
        assertSound(plan)
    }

    func testOneWindowGetsAtLeastAQuarterOfWhatSevenGets() {
        let plan = OverviewLayout.plan(windows: [1: 7, 2: 1], current: 1, in: area)
        let busy = plan.tiles[1]!, quiet = plan.tiles[2]!
        XCTAssertGreaterThan(busy.width, quiet.width)
        XCTAssertGreaterThanOrEqual(quiet.width * quiet.height, busy.width * busy.height / 4 - 1)
    }

    func testAQuietWorkspaceKeepsItsShareAcrossRows() {
        // Review, round 1: a floor that only held inside a row let tile 1 fall under a quarter of tile 3.
        let loads: [[Int: Int]] = [
            [1: 1, 2: 15, 3: 7, 4: 7],
            [1: 1, 2: 60, 3: 60],
            [1: 1, 2: 7, 3: 7, 4: 7, 5: 7, 6: 7, 7: 7, 8: 7],
            [1: 1, 2: 60, 3: 60, 4: 60, 5: 60, 6: 60, 7: 60, 8: 60, 9: 60],
        ]
        for load in loads {
            let plan = OverviewLayout.plan(windows: load, current: 1, in: area)
            assertSound(plan)
            let sizes = plan.tiles.values.map { $0.width * $0.height }
            XCTAssertGreaterThanOrEqual(sizes.min()!, sizes.max()! / 4 - 1, "\(load)")
        }
    }

    func testTheFloorHoldsAtEveryMixOfQuietAndBusy() {
        // Review of #46: rows [4,3] with [1:1, 2:7, 3:7, 4:7, 5:7, 6:1, 7:1] gave one tile 6.9 times the area of another.
        // Gaps make rows of different lengths differ by a little, so this allows 5% under an exact quarter.
        for code in 0..<19683 {
            var windows: [Int: Int] = [:]
            var rest = code
            for n in 1...9 {
                windows[n] = [0, 1, 7][rest % 3]
                rest /= 3
            }
            let plan = OverviewLayout.plan(windows: windows, current: 1, in: area)
            let sizes = plan.tiles.values.map { $0.width * $0.height }
            guard sizes.min()! < sizes.max()! / 4 * 0.95 else { continue }
            XCTFail("\(windows.sorted { $0.key < $1.key }): \(sizes.min()!) against \(sizes.max()!)")
            return
        }
    }

    func testNoSpaceAtAllDrawsNothingRatherThanANegativeSize() {
        var windows: [Int: Int] = [:]
        for n in 1...9 { windows[n] = 2 }
        for tile in OverviewLayout.plan(windows: windows, current: 1, in: .zero).tiles.values {
            XCTAssertGreaterThanOrEqual(tile.width, 0)
            XCTAssertGreaterThanOrEqual(tile.height, 0)
        }
    }

    func testEveryLoadStaysSound() {
        for perWorkspace in [0, 1, 7, 24, 60] {
            for occupied in 0...9 {
                var windows: [Int: Int] = [:]
                for n in 1...9 where n <= occupied { windows[n] = perWorkspace }
                assertSound(OverviewLayout.plan(windows: windows, current: 1, in: area))
            }
        }
    }

    func testCardsFillTheTileAndNothingIsCutOff() {
        let tile = CGSize(width: 1400, height: 700)
        for count in [1, 2, 3, 7, 24, 60] {
            let grid = OverviewLayout.cards(count, in: tile)
            XCTAssertGreaterThanOrEqual(grid.columns * grid.rows, count, "\(count) all have a place")
            let usedWidth = CGFloat(grid.columns) * grid.cardSize.width + CGFloat(grid.columns - 1) * OverviewLayout.cardGap
            let usedHeight = CGFloat(grid.rows) * grid.cardSize.height + CGFloat(grid.rows - 1) * OverviewLayout.cardGap
            XCTAssertLessThanOrEqual(usedWidth, tile.width + 0.5)
            XCTAssertLessThanOrEqual(usedHeight, tile.height + 0.5)
        }
    }

    func testSevenWindowsOnAWideTileIsAGridNotAList() {
        let grid = OverviewLayout.cards(7, in: CGSize(width: 1400, height: 700))
        XCTAssertGreaterThan(grid.columns, 1)
        XCTAssertGreaterThan(grid.cardSize.height, 150, "room for a big icon and a title")
    }

    func testNoWindowsNoCards() {
        XCTAssertEqual(OverviewLayout.cards(0, in: CGSize(width: 100, height: 100)).rows, 0)
    }

    func testASmallScreenStaysSound() {
        let small = CGRect(x: 0, y: 0, width: 1024, height: 640)
        for occupied in 0...9 {
            var windows: [Int: Int] = [:]
            for n in 1...9 where n <= occupied { windows[n] = 3 }
            assertSound(OverviewLayout.plan(windows: windows, current: 1, in: small), in: small)
        }
    }
}
