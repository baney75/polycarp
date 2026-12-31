import XCTest
@testable import BaneySpacesCore

final class WindowCoverageTests: XCTestCase {
    typealias Row = WindowCoverage.Row
    let area = CGRect(x: -900, y: 40, width: 900, height: 700)

    func row(_ id: WindowID?, pid: Int32? = 20, alpha: Double? = 1, layer: Int? = 0, bounds: CGRect? = nil) -> Row? {
        Row(id: id, pid: pid, frame: bounds ?? area, layer: layer, alpha: alpha)
    }

    func testOneReadPerPhaseAndNoneForHiddenTargets() {
        var reads = 0
        var stack = [row(4), row(2, pid: 10), row(3, pid: 10)].compactMap { $0 }
        func sample() -> WindowCoverage {
            WindowCoverage(screens: [area], usable: [area]) { reads += 1; return stack }
        }
        let batch = sample()
        for hidden in [true, true] { XCTAssertTrue(hidden || batch.inSight.contains(10)) }
        XCTAssertEqual(reads, 0)
        XCTAssertTrue(batch.inSight.contains(10))
        for id: WindowID in [2, 3] { XCTAssertTrue(batch.covers(id, ignoring: [2, 3], apps: [], path: area)) }
        XCTAssertEqual(reads, 1)
        stack.reverse()
        XCTAssertFalse(sample().covers(3, ignoring: [2, 3], apps: [], path: area))
        XCTAssertEqual(reads, 2)
    }

    func testVisibleSiblingWithoutANumberPreventsHidingButCannotCover() {
        for number: WindowID? in [nil, 0] {
            let rows = [row(number, pid: 51), row(8, pid: 51, bounds: CGRect(x: 2000, y: 0, width: 500, height: 500))]
                .compactMap { $0 }
            let snapshot = WindowCoverage(screens: [area], usable: [area]) { rows }
            XCTAssertTrue(snapshot.inSight.contains(51))
            XCTAssertFalse(snapshot.covers(8, ignoring: [8], apps: [], path: area))
            XCTAssertFalse(snapshot.covers(0, ignoring: [], apps: [], path: area))
        }
    }

    func testBothMoveBatchesShareTheSampleOutsideTheFilter() throws {
        let code = try SourceText.code("Sources/BaneySpaces/Spaces.swift")
        for name in ["park", "bringHome"] {
            let body = try XCTUnwrap(SourceText.block(after: "private func " + name + "(", in: code))
            XCTAssertEqual(body.components(separatedBy: "Windows.coverage(").count, 2)
            let sample = try XCTUnwrap(body.range(of: "lazy var coverage = Windows.coverage("))
            let filter = try XCTUnwrap(body.range(of: "let exposed = "))
            XCTAssertLessThan(sample.lowerBound, filter.lowerBound)
            XCTAssertTrue(body[filter.upperBound...].contains("coverage.covers("))
        }
    }

    func testMissingTargetOrIneligibleCoverLeavesPathExposed() {
        let target = row(9, pid: 31)
        func covered(_ rows: [Row?], moving: Set<WindowID> = [], leaving: Set<Int32> = []) -> Bool {
            WindowCoverage(screens: [area], usable: [area]) { rows.compactMap { $0 } }
                .covers(9, ignoring: moving, apps: leaving, path: area)
        }
        XCTAssertTrue(covered([row(1), target]))
        XCTAssertFalse(covered([]))
        XCTAssertFalse(covered([row(1)]))
        XCTAssertFalse(covered([target, row(1)]))
        XCTAssertFalse(covered([row(1), target], moving: [1]))
        XCTAssertFalse(covered([row(1), target], leaving: [20]))
        for invalid in [row(nil), row(0), row(1, pid: nil), row(1, pid: -1), row(1, alpha: nil),
                        row(1, alpha: 0.99), row(1, layer: 1), row(1, layer: nil), row(1, bounds: .null),
                        row(1, bounds: .infinite), row(1, bounds: .zero)] {
            XCTAssertFalse(covered([invalid, target]))
        }
    }

    func testCoverageMatchesExactReferenceAcrossOnePointGaps() {
        for cut in stride(from: 10, through: 890, by: 10) {
            for gap in [0.0, 1.0] {
                let (left, right) = area.divided(atDistance: CGFloat(cut), from: .minXEdge)
                let shifted = right.offsetBy(dx: gap, dy: 0)
                let rows = [row(1, bounds: left), row(2, bounds: shifted), row(3)].compactMap { $0 }
                let batch = WindowCoverage(screens: [area], usable: [area]) { rows }
                let covered = batch.covers(3, ignoring: [3], apps: [], path: area)
                XCTAssertEqual(covered, gap == 0)
                XCTAssertEqual(covered, Geometry.covers([left, shifted], area: area))
            }
        }
    }

    func testOldCompletionCannotMoveShowOrFocusAfterSuspendOrNewSwitch() throws {
        for successor in [Set<Int32>(), [1, 2], [2, 3], [3, 4]] {
            var saved: Set<Int32> = [1, 2], history = ["hide A"]
            if successor.isEmpty { saved.removeAll(); history.append("restore all") }
            else { saved.formUnion(successor); history.append("hide B") }
            HiddenMove.finish(1, current: 2, active: !successor.isEmpty,
                              move: { history.append("move A") }, then: { XCTFail("stale show or focus") })
            XCTAssertEqual(history.count, 2)
            if successor.isEmpty { XCTAssertTrue(saved.isEmpty); continue }
            HiddenMove.finish(2, current: 2, active: true, move: { history.append("move B") }) {
                saved.subtract(successor)
                history += ["show B", "focus B"]
            }
            XCTAssertEqual(saved, Set<Int32>([1, 2]).subtracting(successor))
            XCTAssertEqual(history, ["hide A", "hide B", "move B", "show B", "focus B"])
        }
        HiddenMove.finish(3, current: 3, active: false, move: { XCTFail() }, then: { XCTFail() })
        let code = try SourceText.code("Sources/BaneySpaces/Spaces.swift")
        let wait = try XCTUnwrap(SourceText.block(after: "private func whileHidden(", in: code))
        let record = try XCTUnwrap(wait.range(of: "saved.hiddenApps.formUnion(hid)"))
        let hide = try XCTUnwrap(wait.range(of: "apps.forEach { $0.hide() }"))
        let finish = try XCTUnwrap(wait.range(of: "HiddenMove.finish("))
        XCTAssertLessThan(record.lowerBound, hide.lowerBound)
        XCTAssertLessThan(hide.lowerBound, finish.lowerBound)
        XCTAssertTrue(wait.contains("HiddenMove.finish(gen, current: generation, active: active, move: move)"))
        let restore = try XCTUnwrap(SourceText.block(after: "func restoreAll()", in: code))
        XCTAssertTrue(restore.contains("generation += 1") && restore.contains("for pid in saved.hiddenApps"))
    }
}
