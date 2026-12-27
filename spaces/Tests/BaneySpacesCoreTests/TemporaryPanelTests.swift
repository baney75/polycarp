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

    func testDiscoverySkipsSettingsAndChecksEachCoverIndependentlyOfFocus() {
        let visible = ["Yapshot Settings", "Capture & Redact"]
        XCTAssertEqual(TemporaryPanel.editor(in: visible, owner: TemporaryPanel.bundle, title: { $0 }), visible.last)
        var focuses = [Int32]()
        func mayRaise(_ stack: [WindowID], focus: WindowID? = 1, modal: WindowID? = nil) -> Bool {
            TemporaryPanel.mayRaise(77, stack: stack, tile: { $0 <= 2 ? (42, $0) : nil },
                                    focus: { pid in focuses.append(pid); return focus }, ordinary: { $0 != modal })
        }
        XCTAssertTrue(mayRaise([1, 2, 77])) // Only 1 is focused, both belong to the same app.
        XCTAssertEqual(focuses, [42])
        XCTAssertFalse(mayRaise([1, 2, 77], modal: 2))
        XCTAssertFalse(mayRaise([1, 2, 77], focus: 3, modal: 3))
        XCTAssertFalse(mayRaise([1, 2, 77], focus: nil))
        for stack: [WindowID] in [[77, 1], [1], [3, 77], [1, 3, 77]] { XCTAssertFalse(mayRaise(stack)) }
    }

    typealias Session = TemporaryPanel.Session<Int>

    func testSwitchDuringStartupRejectsDelayedActivationAndSettingsUntilANewEditorOpens() throws {
        let session = Session(same: ==)
        let lookup = try XCTUnwrap(session.begin())
        session.clear()
        XCTAssertFalse(lookup.valid)
        XCTAssertNil(session.accept(77, foremost: true, for: lookup))
        session.focusChanged()
        XCTAssertNil(session.begin())
        session.opened(12) // Settings appeared. A lookup can still see the old editor below it.
        XCTAssertNil(session.accept(77, foremost: false, for: try XCTUnwrap(session.begin())))
        session.opened(78)
        XCTAssertNotNil(session.accept(78, foremost: true, for: try XCTUnwrap(session.begin())))
        let spaces = try SourceText.code("Sources/BaneySpaces/Spaces.swift")
        let change = try XCTUnwrap(SourceText.block(after: "func switchTo(", in: spaces))
        XCTAssertTrue(change.contains("panels.clear()"))
        let panels = try SourceText.code("Sources/BaneySpaces/TemporaryPanels.swift")
        XCTAssertTrue(try XCTUnwrap(SourceText.block(after: "func clear()", in: panels)).contains("session.clear()"))
    }

    func testReplacementDiscoverySurvivesTheOlderEditorsDestruction() throws {
        let session = Session(same: ==)
        let old = try XCTUnwrap(session.begin())
        XCTAssertNotNil(session.accept(77, foremost: true, for: old))
        session.opened(78)
        let new = try XCTUnwrap(session.begin())
        XCTAssertTrue(session.removed(77, closed: true, at: 1))
        XCTAssertFalse(old.valid)
        XCTAssertTrue(new.valid)
        XCTAssertNotNil(session.accept(78, foremost: true, for: new))
        XCTAssertFalse(session.removed(77, closed: true, at: 2))
        XCTAssertTrue(session.holding)
    }

    func testSuccessfulWriteSurvivesAnInterleavedInspectionAndDrag() throws {
        let session = Session(same: ==)
        let pass = try XCTUnwrap(session.begin())
        let placement = try XCTUnwrap(session.accept(77, foremost: true, for: pass))
        var next: Session.Inspection?
        placement.centerOnce {
            next = session.begin() // Focus changed while the write was returning.
            return true
        }
        XCTAssertFalse(pass.valid)
        let afterDrag = try XCTUnwrap(session.accept(77, foremost: true, for: try XCTUnwrap(next)))
        afterDrag.centerOnce { XCTFail("A drag must not be recentered"); return true }
        session.removed(77, closed: false, at: 2)
        XCTAssertFalse(try XCTUnwrap(next).valid)
        XCTAssertNil(session.begin())
        session.opened(77) // Restored.
        let restored = try XCTUnwrap(session.accept(77, foremost: true, for: try XCTUnwrap(session.begin())))
        XCTAssertFalse(restored === afterDrag)
        session.clear() // Hidden or quit.
        XCTAssertFalse(session.holding)
        XCTAssertNil(session.begin())
        session.clear(restart: true)
        XCTAssertNotNil(session.accept(77, foremost: true, for: try XCTUnwrap(session.begin())))
        XCTAssertNil(session.accept(nil, foremost: false, for: try XCTUnwrap(session.begin())))
        XCTAssertFalse(session.holding)
    }

    func testFirstTapOnlySkipsTheUnderlyingTileForARecentEditor() throws {
        let session = Session(same: ==)
        var order = WindowSwitchOrder()
        order.note(2)
        order.note(1)
        let windows = [1, 2].map { WindowSwitchOrder.Window(id: WindowID($0), workspace: 2) }
        func tap(_ at: Double) -> WindowID {
            let front = session.switchFrom(front: nil, ownerActive: true, underneath: 1, at: at)
            let list = order.list(front: front, stacking: [1, 2], windows: windows, current: 2, recent: [], at: at)
            return list.ids[SwitcherSelection.first(count: list.ids.count, forward: true, inFront: list.front != nil)]
        }
        XCTAssertEqual(tap(0), 1) // Only Settings was ever active.
        func close(at time: Double) throws {
            session.opened(77)
            let inspection = try XCTUnwrap(session.begin())
            XCTAssertNotNil(session.accept(77, foremost: true, for: inspection))
            session.removed(77, closed: true, at: time)
            XCTAssertFalse(inspection.valid)
        }
        try close(at: 1)
        XCTAssertEqual(tap(1.01), 2)
        XCTAssertEqual(tap(1.02), 1) // Consumed.
        order.pick(2, at: 1.03)
        XCTAssertEqual(tap(1.04), 1)
        order.note(1) // The second tap landed back on the first tile.
        try close(at: 4)
        XCTAssertEqual(tap(5), 1) // Expired.
        try close(at: 6)
        session.focusChanged()
        XCTAssertEqual(tap(6.01), 1)
        try close(at: 7)
        session.clear()
        XCTAssertEqual(tap(7.01), 1)
        try close(at: 8)
        session.opened(12)
        XCTAssertEqual(tap(8.01), 1)
    }
}
