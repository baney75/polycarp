import XCTest
@testable import BaneySpacesCore

final class TemporaryPanelTests: XCTestCase {
    func testAccessoryEditorsAreGuestsAndNeverTiles() {
        let owner = "com.baney.yapshot"
        XCTAssertFalse(ScanApps.includes(regular: false, accessory: true, bundleID: owner))
        for title in ["Yapshot 2026-12-27 at 14.45.23", "Yapshot 2026-12-27 at 14.45.23 2", "Capture & Redact"] {
            XCTAssertTrue(TemporaryPanel.isEditor(owner: owner, title: title))
            XCTAssertFalse(TemporaryPanel.isEditor(owner: "other", title: title))
        }
        for title in ["", "Yapshot Settings", "Yapshot Recording 2026-12-27 at 14.45.23", "Yapshot", "Capture"] {
            XCTAssertFalse(TemporaryPanel.isEditor(owner: owner, title: title))
        }
    }

    func testCenterRespectsBarOtherDisplaysAndOversizeEditor() {
        let areas = [CGRect(x: 0, y: 40, width: 1512, height: 934), CGRect(x: -1280, y: -200, width: 1280, height: 800)]
        let frame = CGRect(x: 200, y: 185, width: 1100, height: 620)
        XCTAssertEqual(TemporaryPanel.center(frame, areas: areas), CGPoint(x: 206, y: 197))
        XCTAssertEqual(TemporaryPanel.center(frame.offsetBy(dx: -1230, dy: 0), areas: areas), CGPoint(x: -1190, y: -110))
        XCTAssertEqual(TemporaryPanel.center(CGRect(x: 0, y: 0, width: 1700, height: 1100), areas: areas), CGPoint(x: 0, y: 40))
        XCTAssertNil(TemporaryPanel.center(frame.offsetBy(dx: 1800, dy: 0), areas: areas))
    }

    func testCoverAndReleaseDuringRapidChanges() {
        let editor: WindowID = 77
        let gate = WriteGate()
        var actions = 0
        func event(_ pass: Int, _ stack: [WindowID], modal: Bool = false) {
            if gate.open(pass), TemporaryPanel.mayRaise(editor, stack: stack, ordinary: { $0 == 1 && !modal }) {
                actions += 1
            }
        }
        let old = gate.pass
        event(old, [editor, 1])
        event(old, [1, editor], modal: true)
        event(old, [2, 1, editor])
        event(old, [1, 2, editor])
        event(old, [1])
        XCTAssertEqual(actions, 0)
        event(old, [1, editor])
        XCTAssertEqual(actions, 1)
        gate.cut()
        for _ in 0..<100 { event(old, [1, editor]) }
        XCTAssertEqual(actions, 1)
        event(gate.pass, [1, editor])
        XCTAssertEqual(actions, 2)
    }

    func testFirstTapAfterCloseSkipsTheWindowAlreadyUnderTheEditor() {
        var order = WindowSwitchOrder()
        order.note(2)
        order.note(1)
        let windows = [1, 2].map { WindowSwitchOrder.Window(id: WindowID($0), workspace: 2) }
        func tap(_ at: Double, accessory: Bool) -> WindowID {
            let front = TemporaryPanel.switchFrom(front: nil, accessory: accessory, underneath: 1)
            let list = order.list(front: front, stacking: [1, 2], windows: windows, current: 2, recent: [], at: at)
            return list.ids[SwitcherSelection.first(count: list.ids.count, forward: true, inFront: list.front != nil)]
        }
        XCTAssertEqual(tap(0, accessory: false), 1)
        XCTAssertEqual(tap(0, accessory: true), 2)
        order.pick(2, at: 0.01)
        XCTAssertEqual(tap(0.02, accessory: true), 1)
        XCTAssertNil(TemporaryPanel.switchFrom(front: nil, accessory: true, underneath: nil))
        XCTAssertEqual(TemporaryPanel.switchFrom(front: 2, accessory: true, underneath: 1), 2)
    }
}
