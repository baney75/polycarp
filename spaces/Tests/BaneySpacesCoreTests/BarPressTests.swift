import XCTest
import BaneySpacesCore

final class BarPressTests: XCTestCase {
    private typealias Targets = BarTargets<Int>

    private func events(_ row: Targets, _ button: Targets.Press, enabled: Bool = true) -> [String] {
        var log: [String] = []
        row.perform(button, enabled: enabled, dismiss: { log.append("dismiss") }, send: { log.append("send \($0)") })
        return log
    }

    func testIdenticalLabelsCanHaveDifferentTargetsButADuplicateHandleIsAmbiguous() {
        var row = Targets()
        let labels = [BarStatus.Item(owner: "a", label: "Status"), BarStatus.Item(owner: "a", label: "Status")]
        XCTAssertEqual(labels[0], labels[1])
        XCTAssertTrue(row.replace([10, 20]))
        let press = row.button(1)
        XCTAssertFalse(row.replace([10, 20]))
        XCTAssertEqual(press, row.button(1))
        XCTAssertEqual(events(row, press), ["dismiss", "send 20"])
        XCTAssertEqual(events(row, press, enabled: false), [])
        XCTAssertTrue(row.replace([20, 20]))
        XCTAssertEqual(events(row, row.button(1)), [])
        XCTAssertEqual(events(row, row.button(0)), [])
    }

    func testUniqueTargetsKeepTheirButtonsWhenNeighborsChangeOrMove() throws {
        var row = Targets()
        _ = row.replace([10, 20])
        let press = row.button(0)
        for replacement in [[10, 30], [20, 10], [10], [30, 30, 10], [10, 20, 30]] {
            XCTAssertTrue(row.replace(replacement))
            XCTAssertEqual(press, row.button(try XCTUnwrap(replacement.firstIndex(of: 10))))
            XCTAssertEqual(events(row, press), ["dismiss", "send 10"])
        }
        _ = row.replace([10, 10])
        let ambiguous = row.button(0)
        _ = row.replace([10])
        XCTAssertEqual(events(row, ambiguous), [])
        XCTAssertEqual(events(row, press), [])
        XCTAssertEqual(events(row, row.button(0)), ["dismiss", "send 10"])
    }

    func testAnOldButtonCannotPressTheNextItemOrSurviveDisableAndReopen() {
        for replacement in [[20], [30, 20], [10, 10], []] {
            var row = Targets()
            XCTAssertTrue(row.replace([10, 20]))
            let original = row.button(0)
            XCTAssertTrue(row.replace(replacement))
            XCTAssertNotEqual(original, row.button(0))
            XCTAssertEqual(events(row, original), [])
            XCTAssertEqual(events(row, row.button(-1)), [])
            XCTAssertEqual(events(row, row.button(2)), [])
            XCTAssertTrue(row.replace([10, 20]))
            XCTAssertEqual(events(row, original), [])
            XCTAssertEqual(events(row, row.button(0)), ["dismiss", "send 10"])
        }
    }

    func testTheButtonAndItsActionShareOneIdentityAndPressOffMain() throws {
        let modules = try SourceText.code("Sources/BaneySpaces/BarModules.swift")
        let list = try XCTUnwrap(SourceText.block(after: "private func items<", in: modules))
        XCTAssertTrue(list.contains("model.statusTargets.button("))
        XCTAssertTrue(list.contains(#"ForEach(rows, id: \.press)"#) && list.contains("press: $0.press"))
        let button = try XCTUnwrap(SourceText.block(after: "private func item(_ i: Int,", in: modules))
        XCTAssertTrue(button.contains("model.onStatus(press)"))
        let bar = try SourceText.code("Sources/BaneySpaces/TopBar.swift")
        let action = try XCTUnwrap(SourceText.block(after: "model.onStatus =", in: bar))
        XCTAssertTrue(action.contains("statusTargets.perform(press, enabled: self.wants(.status)"))
        XCTAssertTrue(action.contains("dismiss: self.hidePanels, send: BarReader.press"))
        let refresh = try XCTUnwrap(SourceText.block(after: "private func readStatus()", in: bar))
        XCTAssertTrue(refresh.contains(#"self.model.setStatus(items, targets: kept.map(\.element))"#))
        let publish = try XCTUnwrap(SourceText.block(after: "func setStatus(", in: bar))
        XCTAssertTrue(publish.contains("if statusTargets.replace(targets) || status != items { status = items }"))
        let reader = try SourceText.code("Sources/BaneySpaces/TopBarMenus.swift")
        let dispatch = try XCTUnwrap(SourceText.block(after: "static func press(", in: reader))
        let background = try XCTUnwrap(SourceText.block(after: "DispatchQueue.global(qos: .userInitiated).async", in: dispatch))
        XCTAssertTrue(background.contains("AXUIElementPerformAction(element, kAXPressAction as CFString)"))
        XCTAssertEqual(dispatch.components(separatedBy: "AXUIElementPerformAction").count, 2)
    }
}
