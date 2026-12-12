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

    func testAnOldButtonCannotPressTheNextItemOrSurviveDisableAndReopen() {
        for replacement in [[20, 10], [20], [30, 20], []] {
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
        let button = try XCTUnwrap(SourceText.block(after: "private func item(_ i: Int)", in: modules))
        XCTAssertTrue(button.contains("model.statusTargets.button(i)"))
        XCTAssertTrue(button.contains("model.onStatus(press)") && button.contains(".id(press)"))
        let bar = try SourceText.code("Sources/BaneySpaces/TopBar.swift")
        let action = try XCTUnwrap(SourceText.block(after: "model.onStatus =", in: bar))
        XCTAssertTrue(action.contains("statusTargets.perform(press, enabled: self.wants(.status)"))
        XCTAssertTrue(action.contains("dismiss: self.hidePanels, send: BarReader.press"))
        let reader = try SourceText.code("Sources/BaneySpaces/TopBarMenus.swift")
        let dispatch = try XCTUnwrap(SourceText.block(after: "static func press(", in: reader))
        XCTAssertTrue(dispatch.contains("DispatchQueue.global") && dispatch.contains("AXUIElementPerformAction"))
    }
}
