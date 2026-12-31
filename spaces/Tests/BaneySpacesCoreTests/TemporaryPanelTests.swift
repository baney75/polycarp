import XCTest
@testable import BaneySpacesCore

final class TemporaryPanelTests: XCTestCase {
    func testRestorationCanPrecedeTheMinimizedFlagClearing() throws {
        for cancel in [false, true] {
            let session = TemporaryPanel.Session<Int>(same: ==)
            session.clear()
            session.opened(78)
            let lookup = try XCTUnwrap(session.begin())
            XCTAssertNil(session.observed(visible: [78], editors: [], for: lookup, minimized: [78]))
            if cancel { session.removed(78, closed: false, at: 1) }
            let next = session.focusChanged()
            if cancel { XCTAssertNil(next) } else {
                let ready = try XCTUnwrap(next)
                XCTAssertEqual(session.observed(visible: [78], editors: [78], for: ready)?.count, 1)
            }
        }
    }

    func testDisappearanceFollowedByMinimizeDoesNotSkipFirstTile() throws {
        for closed in [true, false] {
            for before in [true, false] {
                let session = TemporaryPanel.Session<Int>(same: ==)
                let lookup = try XCTUnwrap(session.begin())
                _ = session.observed(visible: [77], editors: [77], for: lookup, at: 1)
                if before { session.removed(77, closed: closed, at: 2) }
                if let next = session.focusChanged() {
                    _ = session.observed(visible: [], editors: [], for: next, at: 2)
                }
                if !before { session.removed(77, closed: closed, at: 2.01) }
                XCTAssertEqual(session.switchFrom(front: nil, ownerActive: true, underneath: 1, at: 2.02), closed ? 1 : nil)
                XCTAssertNil(session.switchFrom(front: nil, ownerActive: true, underneath: 1, at: 2.03))
            }
        }
    }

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

    func testDiscoverySkipsSettingsAndChecksEachCoverIndependentlyOfFocus() throws {
        let session = Session(same: ==)
        XCTAssertNotNil(session.observed(visible: [12, 77], editors: [77], for: try XCTUnwrap(session.begin())))
        XCTAssertNil(session.switchFrom(front: nil, ownerActive: true, underneath: 1, at: 0))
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

    func testOwnerListedWindowCanAppearAfterRegularRetriesStop() throws {
        for startup in [true, false] {
            for incomplete in [true, false] {
                let s = Session(same: ==)
                if !startup {
                    s.clear()
                    s.opened(78)
                }
                func waiting(_ lookup: Session.Inspection) {
                    XCTAssertNil(s.observed(visible: [], editors: [], for: lookup, listed: [78],
                                            unresolved: incomplete ? [78] : []))
                    XCTAssertFalse(s.holding)
                }
                waiting(try XCTUnwrap(s.begin()))
                for _ in 0..<4 { waiting(try XCTUnwrap(s.focusChanged(owner: false))) }
                XCTAssertNil(s.focusChanged(owner: false))
                for _ in 0..<8 { waiting(try XCTUnwrap(s.focusChanged())) }
                XCTAssertNil(s.focusChanged(owner: false))
                let drawn = try XCTUnwrap(s.focusChanged())
                XCTAssertNotNil(s.observed(visible: [78], editors: [78], for: drawn, listed: [78]))
                XCTAssertTrue(s.holding)
            }
        }
    }

    func testConfirmedOwnerAbsenceExpiresOnlyTheMissingCandidate() throws {
        let s = Session(same: ==)
        s.clear()
        s.opened(77)
        s.opened(78, restored: true)
        for _ in 0..<4 {
            _ = s.observed(visible: [], editors: [], for: try XCTUnwrap(s.focusChanged()), listed: [78])
        }
        let drawn = try XCTUnwrap(s.focusChanged())
        let result = try XCTUnwrap(s.observed(visible: [77, 78], editors: [77, 78], for: drawn, listed: [77, 78]))
        XCTAssertEqual(result.map(\.index), [1])
    }

    func testRetiredEditorStillListedOffscreenCannotBeRediscoveredAtStartup() throws {
        let s = Session(same: ==)
        let startup = try XCTUnwrap(s.begin())
        s.removed(77, closed: true, at: 1)
        _ = s.observed(visible: [], editors: [], for: startup, listed: [77])
        for _ in 0..<5 {
            _ = s.observed(visible: [], editors: [], for: try XCTUnwrap(s.focusChanged()), listed: [77])
        }
        XCTAssertNil(s.observed(visible: [77], editors: [77], for: try XCTUnwrap(s.focusChanged()), listed: [77]))
        s.opened(77)
        XCTAssertNotNil(s.observed(visible: [77], editors: [77], for: try XCTUnwrap(s.begin()), listed: [77]))
    }

    func testChangingFocusToAnotherEditorWithMissingDetailsHonorsItsModalState() throws {
        for missingID in [false, true] {
            for modal in [false, true] {
                let s = Session(same: ==)
                let first = try XCTUnwrap(s.observed(visible: [77, 78], editors: [77, 78],
                                                     for: XCTUnwrap(s.begin()), focused: 77))
                let change = try XCTUnwrap(s.focusChanged())
                XCTAssertEqual(change.switchSource, 77)
                XCTAssertEqual(change.tracked, [77, 78])
                _ = s.observed(visible: missingID ? [77] : [77, 78], editors: [77], for: change,
                               unresolved: [78], excludedSources: modal ? [78] : [], focused: 78)
                XCTAssertTrue(first[0].placement.valid)
                XCTAssertEqual(first[1].placement.valid, !modal)
                XCTAssertEqual(s.switchFrom(front: nil, ownerActive: true, underneath: 1, at: 1), modal ? nil : 1)
            }
        }
    }

    func testVanishedCandidateStopsRegularFocusReadsButFailedReadsDoNotAgeIt() throws {
        for restore in [false, true] {
            let s = Session(same: ==)
            if restore { s.clear(); s.opened(78, restored: true) }
            _ = s.observed(visible: [], editors: [], for: try XCTUnwrap(s.begin()), unresolved: [78])
            for _ in 0..<5 {
                _ = s.observed(visible: nil, editors: [], for: try XCTUnwrap(s.focusChanged(owner: false)))
            }
            for _ in 0..<4 {
                _ = s.observed(visible: [], editors: [], for: try XCTUnwrap(s.focusChanged(owner: false)))
            }
            for _ in 0..<32 { XCTAssertNil(s.focusChanged(owner: false)) }
            s.opened(78)
            XCTAssertNotNil(s.observed(visible: [78], editors: [78], for: try XCTUnwrap(s.begin())))
        }
    }

    func testSuspendedEditorStopsWakingOnOtherAppsButRetainsItsDrag() throws {
        let s = Session(same: ==)
        s.clear()
        s.opened(78)
        let original = try XCTUnwrap(s.accept(78, foremost: true, for: XCTUnwrap(s.begin())))
        original.centerOnce { true }
        for _ in 0..<4 {
            _ = s.observed(visible: [], editors: [], for: try XCTUnwrap(s.focusChanged(owner: false)))
        }
        XCTAssertNil(s.focusChanged(owner: false))
        let back = try XCTUnwrap(s.observed(visible: [78], editors: [78], for: XCTUnwrap(s.focusChanged())))
        back[0].placement.centerOnce { XCTFail("a quiet interval must preserve the drag"); return true }
        XCTAssertNotNil(s.focusChanged(owner: false))
    }

    func testDefiniteExclusionsWinOverOtherMissingFlags() {
        typealias State = TemporaryPanel.PresentationState
        for missing: Bool? in [nil, false] {
            XCTAssertEqual(State(minimized: missing, modal: true, fullScreen: false), .excluded)
            XCTAssertEqual(State(minimized: missing, modal: nil, fullScreen: true), .excluded)
            XCTAssertEqual(State(minimized: true, modal: missing, fullScreen: true), .minimized)
        }
        XCTAssertEqual(State(minimized: false, modal: nil, fullScreen: false), .unresolved)
        XCTAssertEqual(State(minimized: nil, modal: false, fullScreen: false), .unresolved)
        XCTAssertEqual(State(minimized: false, modal: false, fullScreen: false), .eligible)
    }

    func testModalOrFullScreenSourceWithMissingTitleOrIDCannotSkipATile() throws {
        for gap in [false, true] {
            for shown in [false, true] {
                for excluded: Int? in [77, nil] {
                    let s = Session(same: ==)
                    let first = try XCTUnwrap(s.accept(77, foremost: true, for: XCTUnwrap(s.begin())))
                    if gap {
                        _ = s.observed(visible: [], editors: [], for: try XCTUnwrap(s.begin()), at: 1)
                    }
                    let lookup = try XCTUnwrap(s.begin())
                    XCTAssertEqual(lookup.switchSource, 77)
                    XCTAssertNil(s.observed(visible: shown ? [77] : [], editors: [], for: lookup,
                                            unresolved: [77], excludedSources: [excluded].compactMap { $0 }, focused: 77, at: 1.01))
                    XCTAssertEqual(first.valid, !gap && excluded == nil)
                    let tap = s.switchFrom(front: nil, ownerActive: true, underneath: 1, at: 1.02)
                    XCTAssertEqual(tap, excluded == nil ? 1 : nil)
                    XCTAssertNil(s.switchFrom(front: nil, ownerActive: true, underneath: 1, at: 1.03))
                }
            }
        }
    }

    func testVisibleIneligibleEditorDoesNotCountAsClosed() throws {
        for gap in [false, true] {
            for focused: Int? in [77, nil] {
                for destroyed in [false, true] {
                    let s = Session(same: ==)
                    let first = try XCTUnwrap(s.accept(77, foremost: true, for: XCTUnwrap(s.begin())))
                    if gap {
                        _ = s.observed(visible: [], editors: [], for: try XCTUnwrap(s.begin()), at: 1)
                    }
                    if destroyed { s.removed(77, closed: true, at: 1.01) }
                    let change = try XCTUnwrap(s.focusChanged())
                    XCTAssertNil(s.observed(visible: [77], editors: [], for: change, focused: focused, at: 1.02))
                    XCTAssertFalse(first.valid)
                    XCTAssertFalse(s.holding)
                    let tap = s.switchFrom(front: nil, ownerActive: true, underneath: 1, at: 1.03)
                    XCTAssertEqual(tap, destroyed ? 1 : nil, "a stale list cannot undo a confirmed destruction")
                    XCTAssertNil(s.switchFrom(front: nil, ownerActive: true, underneath: 1, at: 1.04))
                }
            }
        }
    }

    func testReturningFromModalStatePreservesDragAndAllowsAnActualClose() throws {
        let s = Session(same: ==)
        let first = try XCTUnwrap(s.accept(77, foremost: true, for: XCTUnwrap(s.begin())))
        first.centerOnce { true }
        _ = s.observed(visible: [77], editors: [], for: try XCTUnwrap(s.begin()), focused: 77, at: 1)
        XCTAssertNil(s.switchFrom(front: nil, ownerActive: true, underneath: 1, at: 1.01))
        let back = try XCTUnwrap(s.observed(visible: [77], editors: [77], for: XCTUnwrap(s.begin()), focused: 77))
        back[0].placement.centerOnce { XCTFail("leaving a modal state must preserve a drag"); return true }
        s.removed(77, closed: true, at: 2)
        XCTAssertEqual(s.switchFrom(front: nil, ownerActive: true, underneath: 1, at: 2.01), 1)
    }

    func testStartupFailureAndForegroundActivationAllowOneRetryInEitherOrder() throws {
        for early in [true, false] {
            for failsAgain in [true, false] {
                let s = Session(same: ==)
                let first = try XCTUnwrap(s.begin())
                XCTAssertNil(s.focusChanged(owner: false, frontmost: false))
                if early {
                    XCTAssertNil(s.focusChanged(owner: false))
                    XCTAssertNil(s.focusChanged(owner: false))
                    XCTAssertTrue(first.valid)
                }
                XCTAssertNil(s.observed(visible: nil, editors: [], for: first))
                if !early {
                    XCTAssertNil(s.retryAfterFailure())
                    XCTAssertNil(s.focusChanged(owner: false, frontmost: false))
                }
                let retry = try XCTUnwrap(early ? s.retryAfterFailure() : s.focusChanged(owner: false))
                XCTAssertNil(s.retryAfterFailure())
                XCTAssertNil(s.focusChanged(owner: false))
                if failsAgain {
                    XCTAssertNil(s.observed(visible: nil, editors: [], for: retry))
                    XCTAssertNil(s.retryAfterFailure())
                    XCTAssertNil(s.focusChanged(owner: false))
                    XCTAssertNotNil(s.focusChanged(), "a real owner event still works")
                } else {
                    XCTAssertNotNil(s.observed(visible: [77], editors: [77], for: retry))
                    XCTAssertTrue(s.holding)
                }
            }
        }
    }

    func testStartupRetryRespectsClearAndRemovalBeforeTheFirstSuccessfulList() throws {
        for clear in [false, true] {
            let s = Session(same: ==)
            let first = try XCTUnwrap(s.begin())
            _ = s.observed(visible: nil, editors: [], for: first)
            if clear {
                s.clear()
                XCTAssertNil(s.focusChanged(owner: false))
                XCTAssertNil(s.retryAfterFailure())
            } else {
                s.removed(77, closed: true, at: 1)
                let retry = try XCTUnwrap(s.focusChanged(owner: false))
                let found = try XCTUnwrap(s.observed(visible: [77, 78], editors: [77, 78], for: retry))
                XCTAssertEqual(found.map(\.index), [1])
            }
        }
    }

    func testRegularActivationRetriesOnlyLivePendingEditors() throws {
        for cancel in 0...3 {
            let s = Session(same: ==)
            s.clear()
            s.opened(78)
            let initial = try XCTUnwrap(s.begin())
            XCTAssertNil(s.observed(visible: [78], editors: [], for: initial, unresolved: [78]))
            switch cancel {
            case 1: s.clear()
            case 2: s.removed(78, closed: true, at: 1)
            case 3: s.removed(78, closed: false, at: 1)
            default: break
            }
            let retry = s.focusChanged(owner: false)
            if cancel != 0 {
                XCTAssertNil(retry)
                continue
            }
            let match = try XCTUnwrap(s.observed(visible: [78, 77], editors: [78, 77], for: XCTUnwrap(retry)))
            XCTAssertEqual(match.map(\.index), [0])
            s.removed(78, closed: true, at: 2)
            XCTAssertNil(s.focusChanged(owner: false))
        }
    }

    func testOffscreenMinimizeBeforeNotificationCannotBecomeAClose() throws {
        for gap in [false, true] {
            for minimized in [77, 78] {
                let s = Session(same: ==)
                let first = try XCTUnwrap(s.begin())
                XCTAssertNil(first.switchSource)
                let placement = try XCTUnwrap(s.accept(77, foremost: true, for: first))
                if gap {
                    _ = s.observed(visible: [], editors: [], for: try XCTUnwrap(s.begin()), at: 1)
                }
                let next = try XCTUnwrap(s.begin())
                XCTAssertEqual(next.switchSource, 77)
                XCTAssertNil(s.observed(visible: [], editors: [], for: next, minimized: [minimized], at: 1.01))
                XCTAssertFalse(placement.valid)
                XCTAssertFalse(s.holding)
                XCTAssertEqual(s.switchFrom(front: nil, ownerActive: true, underneath: 1, at: 1.02), minimized == 77 ? nil : 1)
                XCTAssertNil(try XCTUnwrap(s.begin()).switchSource)
                s.removed(minimized, closed: false, at: 1.03)
                XCTAssertNil(s.switchFrom(front: nil, ownerActive: true, underneath: 1, at: 1.04))
            }
        }
    }

    func testRemovalRefreshChecksOnlyTheSurvivingSwitchSource() throws {
        let s = Session(same: ==)
        let first = try XCTUnwrap(s.begin())
        _ = try XCTUnwrap(s.observed(visible: [77, 78], editors: [77, 78], for: first, focused: 77))
        let refresh = try XCTUnwrap(s.refreshAfterRemoval(78, closed: true, at: 1))
        XCTAssertEqual(refresh.switchSource, 77)
        s.removed(77, closed: true, at: 1.01)
        XCTAssertNil(try XCTUnwrap(s.begin()).switchSource)
    }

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
        XCTAssertNil(session.observed(visible: [], editors: [], for: try XCTUnwrap(session.begin())))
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
        session.focusChanged(owner: false)
        XCTAssertEqual(tap(6.01), 1)
        try close(at: 7)
        session.clear()
        XCTAssertEqual(tap(7.01), 1)
        try close(at: 8)
        session.opened(12)
        session.removed(12, closed: true, at: 8.005)
        XCTAssertEqual(tap(8.01), 2, "A toast never took focus")
        XCTAssertEqual(tap(8.02), 1, "Consumed")
        try close(at: 9)
        // Settings is a different AX element from the toast destroyed above.
        let note = try XCTUnwrap(session.focusChanged())
        XCTAssertNil(session.observed(visible: [13], editors: [], for: note, focused: 13, at: 9.005))
        XCTAssertEqual(tap(9.01), 1, "Settings actually took focus")
    }

    func testOwnerFocusNoteOnEitherSideOfDestructionKeepsTheFirstTap() throws {
        for focusFirst in [true, false] {
            let session = Session(same: ==)
            XCTAssertNotNil(session.accept(77, foremost: true, for: try XCTUnwrap(session.begin())))
            if focusFirst {
                let note = try XCTUnwrap(session.focusChanged())
                XCTAssertNil(session.observed(visible: [], editors: [], for: note, at: 1))
            }
            session.removed(77, closed: true, at: 1)
            if !focusFirst {
                let note = try XCTUnwrap(session.focusChanged())
                XCTAssertNil(session.observed(visible: [], editors: [], for: note, at: 1))
            }
            XCTAssertEqual(session.switchFrom(front: nil, ownerActive: true, underneath: 1, at: 1.01), 1)
        }
    }

    func testClosingOlderEditorDoesNotCancelReplacementPresentation() throws {
        let session = Session(same: ==)
        XCTAssertNotNil(session.accept(77, foremost: true, for: try XCTUnwrap(session.begin())))
        session.opened(78)
        let pass = try XCTUnwrap(session.begin())
        XCTAssertNotNil(session.observed(visible: [78, 77], editors: [78, 77], for: pass))
        XCTAssertTrue(session.removed(77, closed: true, at: 1))
        XCTAssertTrue(pass.valid)
        XCTAssertEqual(session.switchFrom(front: nil, ownerActive: true, underneath: 1, at: 2), 1)
    }

    func testTapBetweenDisappearanceAndDestructionIsConsumedOnlyOnce() throws {
        let session = Session(same: ==)
        XCTAssertNotNil(session.accept(77, foremost: true, for: try XCTUnwrap(session.begin())))
        XCTAssertNil(session.observed(visible: [], editors: [], for: try XCTUnwrap(session.focusChanged())))
        let now = ProcessInfo.processInfo.systemUptime
        XCTAssertEqual(session.switchFrom(front: nil, ownerActive: true, underneath: 1, at: now), 1)
        session.removed(77, closed: true, at: now + 0.01)
        XCTAssertNil(session.switchFrom(front: nil, ownerActive: true, underneath: 1, at: now + 0.02))
    }

    func testPartialOwnerListKeepsIndependentPlacementsAndCancelsOnlyTheClosedEditor() throws {
        let session = Session(same: ==)
        let first = try XCTUnwrap(session.observed(visible: [77, 78], editors: [77, 78], for: try XCTUnwrap(session.begin())))
        XCTAssertEqual(first.map(\.index), [0, 1])
        for item in first { item.placement.centerOnce { true } }
        let partial = try XCTUnwrap(session.observed(visible: [77, 79], editors: [77, 79],
                                                     for: try XCTUnwrap(session.begin()), unresolved: [78, 80]))
        XCTAssertEqual(partial.map(\.index), [0, 1])
        let pass = try XCTUnwrap(session.begin())
        let next = try XCTUnwrap(session.observed(visible: [78, 77], editors: [78, 77], for: pass))
        XCTAssertFalse(partial[1].placement.valid)
        for item in next { item.placement.centerOnce { XCTFail("A drag must persist on either display"); return true } }
        session.removed(77, closed: true, at: 1)
        XCTAssertTrue(pass.valid)
        XCTAssertTrue(next[0].placement.valid)
        XCTAssertFalse(next[1].placement.valid)
    }

    func testObservedToastRemovalRefreshesTheBlockedEditorOnlyOnce() throws {
        for closed in [true, false] {
            let s = Session(same: ==)
            let first = try XCTUnwrap(s.observed(visible: [12, 77, 13], editors: [77], for: try XCTUnwrap(s.begin())))
            first[0].placement.centerOnce { true }
            XCTAssertTrue(s.watches(12) && s.watches(77))
            XCTAssertFalse(s.watches(13), "the trailing surface cannot cover the editor")
            XCTAssertNil(s.refreshAfterRemoval(13, closed: closed, at: 1))
            let refresh = try XCTUnwrap(s.refreshAfterRemoval(12, closed: closed, at: 1.01))
            XCTAssertFalse(s.watches(12))
            XCTAssertNil(s.refreshAfterRemoval(12, closed: closed, at: 1.02))
            let next = try XCTUnwrap(s.observed(visible: [77], editors: [77], for: refresh))
            XCTAssertTrue(next[0].placement === first[0].placement)
            next[0].placement.centerOnce { XCTFail("uncovering never recenters a drag"); return true }
            s.clear()
            XCTAssertNil(s.refreshAfterRemoval(12, closed: true, at: 2))
            XCTAssertFalse(refresh.valid)
        }
    }

    func testLateTitleUsesOnlyTheVisibleCandidateAndHonorsDismissal() throws {
        for cancel in [false, true] {
            let s = Session(same: ==)
            s.clear()
            s.opened(78)
            for _ in 0..<4 {
                let retry = try XCTUnwrap(s.focusChanged(owner: false))
                XCTAssertTrue(retry.titles.isEmpty)
                _ = s.observed(visible: [78], editors: [], for: retry, listed: [78], unresolved: [78], untitled: [78])
            }
            XCTAssertNil(s.focusChanged(owner: false, frontmost: false))
            for _ in 0..<3 { _ = s.observed(visible: nil, editors: [], for: try XCTUnwrap(s.focusChanged(owner: false))) }
            let probe = try XCTUnwrap(s.focusChanged(owner: false))
            XCTAssertEqual(probe.titles, [78])
            XCTAssertNil(s.focusChanged(owner: false))
            if cancel {
                _ = s.observed(visible: nil, editors: [], for: probe)
                XCTAssertNil(s.focusChanged(owner: false))
                s.clear()
            }
            let result = s.observed(visible: [78], editors: [78], for: probe)
            XCTAssertEqual(result?.count, cancel ? nil : 1)
        }
    }

    func testQueuedPlacementSurvivesCreationTimeoutButNotClear() throws {
        let s = Session(same: ==)
        let initial = try XCTUnwrap(s.begin())
        let editor = try XCTUnwrap(s.observed(visible: [77], editors: [77], for: initial)?.first)
        s.opened(12)
        let next = try XCTUnwrap(s.creation(presentationQueued: true))
        _ = s.observed(visible: nil, editors: [], for: next)
        XCTAssertTrue(initial.valid && editor.placement.valid)
        s.clear()
        XCTAssertFalse(initial.valid || editor.placement.valid)
    }

    func testRapidTapAdvancesPastTheActualOutstandingPick() throws {
        let s = Session(same: ==)
        var order = WindowSwitchOrder()
        let windows = [1, 2, 3].map { WindowSwitchOrder.Window(id: WindowID($0), workspace: 2) }
        [3, 1].forEach { order.note($0) }
        func next(_ at: Double) -> WindowID {
            let front = s.switchFrom(front: nil, ownerActive: true, underneath: 1, at: at)
            let list = order.list(front: front, stacking: [1, 2, 3], windows: windows, current: 2, recent: [], at: at)
            return list.ids[SwitcherSelection.first(count: list.ids.count, forward: true, inFront: list.front != nil)]
        }
        _ = try XCTUnwrap(s.accept(77, foremost: true, for: XCTUnwrap(s.begin())))
        s.removed(77, closed: true, at: 1)
        let first = next(1.01)
        XCTAssertEqual(first, 3)
        order.pick(first, at: 1.01)
        XCTAssertEqual(next(1.02), 1)
        XCTAssertEqual(next(4), 3, "without an outstanding pick the first MRU window wins")
    }

    func testClosingFocusedEditorHandsTheNextCloseToTheSurvivor() throws {
        for queued in [true, false] {
            for focus in [77, 78] {
                for closed in [true, false] {
                    for clear in [true, false] {
                        let s = Session(same: ==)
                        let lookup = try XCTUnwrap(s.begin())
                        let pair = try XCTUnwrap(s.observed(visible: [77, 78], editors: [77, 78], for: lookup, focused: focus))
                        let other = focus == 77 ? 78 : 77
                        let survivor = pair[focus == 77 ? 1 : 0].placement
                        let refresh = s.refreshAfterRemoval(focus, closed: closed, at: 1, presentationQueued: queued)
                        if let refresh { _ = s.observed(visible: nil, editors: [], for: refresh) }
                        XCTAssertTrue(lookup.valid && survivor.valid)
                        survivor.centerOnce { true }
                        if clear { s.clear() }
                        s.removed(other, closed: true, at: 5)
                        XCTAssertEqual(s.switchFrom(front: nil, ownerActive: true, underneath: 1, at: 5.01), clear ? nil : 1)
                        XCTAssertNil(s.switchFrom(front: nil, ownerActive: true, underneath: 1, at: 5.02))
                        XCTAssertFalse(survivor.valid)
                    }
                }
            }
        }
    }

    func testSettingsCanTakeFocusBeforeItAppearsInTheWindowStack() throws {
        let s = Session(same: ==)
        _ = try XCTUnwrap(s.accept(77, foremost: true, for: XCTUnwrap(s.begin())))
        s.removed(77, closed: true, at: 1)
        s.opened(12)
        let lookup = try XCTUnwrap(s.begin())
        XCTAssertNil(s.observed(visible: [], editors: [], for: lookup, listed: [12], focused: 12))
        XCTAssertNil(s.switchFrom(front: nil, ownerActive: true, underneath: 1, at: 1.01))
    }

    func testModalEditorRetainsAdmissionWithoutContinualRegularReads() throws {
        for initial in [true, false] {
            let s = Session(same: ==)
            s.clear()
            s.opened(77)
            if !initial { _ = s.observed(visible: [77], editors: [77], for: try XCTUnwrap(s.begin())) }
            XCTAssertNil(s.observed(visible: [77], editors: [], for: try XCTUnwrap(s.begin()), excludedSources: [77]))
            XCTAssertFalse(s.holding)
            var reads = 0
            for _ in 0..<32 {
                if let lookup = s.focusChanged(owner: false) {
                    reads += 1
                    _ = s.observed(visible: [77], editors: [], for: lookup, excludedSources: [77])
                }
            }
            XCTAssertLessThanOrEqual(reads, 4)
            let ready = try XCTUnwrap(s.focusChanged())
            XCTAssertNotNil(s.observed(visible: [77], editors: [77], for: ready))
        }
    }

    func testQueuedPresentationAbsorbsRemovalAndStillHonorsWorkspaceClear() throws {
        let s = Session(same: ==)
        let accepted = try XCTUnwrap(s.begin())
        let pair = try XCTUnwrap(s.observed(visible: [77, 78], editors: [77, 78], for: accepted))
        XCTAssertNil(s.refreshAfterRemoval(77, closed: true, at: 1, presentationQueued: true))
        XCTAssertFalse(pair[0].placement.valid)
        XCTAssertTrue(accepted.valid && pair[1].placement.valid)
        s.clear()
        XCTAssertFalse(s.watches(78))
        XCTAssertFalse(accepted.valid)
        XCTAssertNil(s.focusChanged())
    }

    func testRemovalRefreshTimeoutKeepsTheAcceptedReplacementUntilSuperseded() throws {
        for close in [true, false] {
            let s = Session(same: ==)
            let accepted = try XCTUnwrap(s.begin())
            let pair = try XCTUnwrap(s.observed(visible: [77, 78], editors: [77, 78], for: accepted))
            let refresh = try XCTUnwrap(s.refreshAfterRemoval(77, closed: close, at: 1))
            XCTAssertFalse(pair[0].placement.valid)
            XCTAssertTrue(accepted.valid && pair[1].placement.valid)
            XCTAssertNil(s.observed(visible: nil, editors: [], for: refresh))
            XCTAssertTrue(accepted.valid && pair[1].placement.valid)
            if close { s.clear() } else { XCTAssertNotNil(s.focusChanged()) }
            XCTAssertFalse(accepted.valid)
            XCTAssertFalse(refresh.valid)
        }
    }

    func testRemovingAnOverlappingEditorRefreshesOnlyTheSurvivor() throws {
        for closed in [true, false] {
            let s = Session(same: ==)
            let first = try XCTUnwrap(s.observed(visible: [77, 78], editors: [77, 78], for: try XCTUnwrap(s.begin())))
            for item in first { item.placement.centerOnce { true } }
            let refresh = try XCTUnwrap(s.refreshAfterRemoval(77, closed: closed, at: 1))
            XCTAssertFalse(first[0].placement.valid)
            XCTAssertNil(s.refreshAfterRemoval(77, closed: closed, at: 1.001))
            let next = try XCTUnwrap(s.observed(visible: [77, 78], editors: [77, 78], for: refresh))
            XCTAssertEqual(next.map(\.index), [1], "the old snapshot still lists the removed editor")
            XCTAssertTrue(next[0].placement === first[1].placement)
            next[0].placement.centerOnce { XCTFail("do not undo a drag"); return true }
            XCTAssertNil(s.refreshAfterRemoval(78, closed: closed, at: 1.01))
            XCTAssertFalse(refresh.valid)
        }
    }

    func testUnidentifiedStartupEditorSurvivesMinimizationButNotDismissal() throws {
        for clear in [false, true] {
            let s = Session(same: ==)
            let first = try XCTUnwrap(s.begin())
            XCTAssertNotNil(s.observed(visible: [77, 78], editors: [77], for: first, unresolved: [78]))
            s.removed(77, closed: false, at: 1)
            XCTAssertFalse(first.valid)
            if clear {
                s.clear()
                XCTAssertNil(s.focusChanged())
                s.opened(12)
                let toast = try XCTUnwrap(s.begin())
                XCTAssertNil(s.observed(visible: [78, 12], editors: [], for: toast, unresolved: [78]))
                XCTAssertNil(s.focusChanged(), "a dismissed editor cannot requalify through an incomplete read")
            } else {
                let retry = try XCTUnwrap(s.focusChanged())
                let found = try XCTUnwrap(s.observed(visible: [77, 78], editors: [77, 78], for: retry))
                XCTAssertEqual(found.map(\.index), [1])
            }
        }
    }

    func testStartupDiscoveryLastsUntilTheRemainingCandidatesResolve() throws {
        let s = Session(same: ==)
        for old in [77, 78] {
            let lookup = try XCTUnwrap(s.focusChanged())
            let visible = [old, old + 1]
            XCTAssertNotNil(s.observed(visible: visible, editors: [old], for: lookup, unresolved: [old + 1]))
            XCTAssertNil(s.refreshAfterRemoval(old, closed: false, at: 1))
        }
        let final = try XCTUnwrap(s.focusChanged())
        XCTAssertNotNil(s.observed(visible: [79], editors: [79], for: final))
        XCTAssertNil(s.refreshAfterRemoval(79, closed: false, at: 2))
        XCTAssertNil(s.focusChanged(), "no startup discovery is still pending")
    }

    func testFinishedStartupCandidatesCannotReopenRetiredEditors() throws {
        for destroyed in [true, false] {
            let s = Session(same: ==)
            let startup = try XCTUnwrap(s.begin())
            XCTAssertNotNil(s.observed(visible: [77, 78], editors: [77], for: startup, unresolved: [78]))
            XCTAssertNil(s.refreshAfterRemoval(77, closed: false, at: 1))
            if destroyed {
                XCTAssertNil(s.refreshAfterRemoval(78, closed: true, at: 2))
            } else {
                let settings = try XCTUnwrap(s.focusChanged())
                XCTAssertNil(s.observed(visible: [78], editors: [], for: settings))
            }
            XCTAssertNil(s.focusChanged())
        }
    }

    func testAllEditorsHavePlacementsBeforeAnotherFocusNote() throws {
        let session = Session(same: ==)
        let pass = try XCTUnwrap(session.begin())
        XCTAssertNotNil(session.observed(visible: [77, 78], editors: [77, 78], for: pass))
        XCTAssertTrue(session.removed(78, closed: true, at: 1))
        XCTAssertTrue(pass.valid)
        XCTAssertTrue(session.holding)
    }

    func testEditorAndToastCanArriveInEitherOrderAfterSwitch() throws {
        for events in [[78, 12], [12, 78]] {
            let session = Session(same: ==)
            session.clear()
            session.opened(events[0])
            let first = try XCTUnwrap(session.begin())
            session.opened(events[1])
            let second = try XCTUnwrap(session.begin())
            XCTAssertFalse(first.valid)
            XCTAssertNotNil(session.observed(visible: [12, 78], editors: [78], for: second))
            session.removed(78, closed: true, at: 1)
            XCTAssertNil(session.begin(), "The unrelated toast must have been classified and discarded")
        }
    }

    func testFailedReadBetweenSuccessfulInspectionsPreservesADrag() throws {
        let session = Session(same: ==)
        let original = try XCTUnwrap(session.accept(77, foremost: true, for: try XCTUnwrap(session.begin())))
        original.centerOnce { true }
        XCTAssertNil(session.observed(visible: nil, editors: [], for: try XCTUnwrap(session.begin())))
        XCTAssertTrue(session.holding)
        let retry = try XCTUnwrap(session.accept(77, foremost: true, for: try XCTUnwrap(session.begin())))
        XCTAssertTrue(original === retry)
        retry.centerOnce { XCTFail("Temporary read failure must not undo a drag"); return true }
    }

    func testSwitchKeepsADismissedAfterBArrivesAndRemembersEachDrag() throws {
        let session = Session(same: ==)
        func inspect(_ id: Int) throws -> TemporaryPanel.Placement? {
            session.accept(id, foremost: true, for: try XCTUnwrap(session.begin()))
        }
        XCTAssertNotNil(try inspect(77))
        session.clear()
        session.opened(78)
        let b = try XCTUnwrap(inspect(78))
        XCTAssertNil(try inspect(77))
        session.opened(79)
        let c = try XCTUnwrap(inspect(79))
        XCTAssertTrue(try inspect(78) === b)
        XCTAssertTrue(try inspect(79) === c)
        XCTAssertNil(try inspect(77))
        session.opened(77)
        XCTAssertNil(try inspect(77), "a duplicate creation cannot reverse a workspace choice")
        session.removed(77, closed: true, at: 1)
        session.opened(77)
        XCTAssertNotNil(try inspect(77))
    }

    func testMinimizeDuringDiscoveryDoesNotReadmitPendingEditor() throws {
        let session = Session(same: ==)
        XCTAssertNotNil(session.accept(77, foremost: true, for: try XCTUnwrap(session.begin())))
        session.opened(78)
        let old = try XCTUnwrap(session.begin())
        session.removed(78, closed: false, at: 1)
        let observed = try XCTUnwrap(session.observed(visible: [78, 77], editors: [78, 77], for: old))
        XCTAssertEqual(observed.map(\.index), [1])
        XCTAssertNil(session.accept(78, foremost: true, for: try XCTUnwrap(session.begin())))
        session.opened(78)
        XCTAssertNotNil(session.accept(78, foremost: true, for: try XCTUnwrap(session.begin())))
    }

    func testStartupEditorSurvivesTransientRemovalAndAStaleWindowList() throws {
        for closed in [true, false] {
            let session = Session(same: ==)
            let startup = try XCTUnwrap(session.begin())
            session.opened(12)
            let replacement = try XCTUnwrap(session.begin())
            session.removed(12, closed: closed, at: 1)
            XCTAssertFalse(startup.valid)
            XCTAssertTrue(replacement.valid)
            XCTAssertNil(session.accept(12, foremost: true, for: replacement))
            let visible = closed ? [77] : [12, 77]
            let found = try XCTUnwrap(session.observed(visible: visible, editors: visible, for: replacement))
            XCTAssertEqual(found.map { visible[$0.index] }, [77])
            let retry = try XCTUnwrap(session.focusChanged())
            XCTAssertNotNil(session.observed(visible: [77], editors: [77], for: retry))
            session.opened(12)
            XCTAssertNotNil(session.accept(12, foremost: true, for: try XCTUnwrap(session.begin())))
            session.clear()
            XCTAssertFalse(retry.valid)
            XCTAssertNil(session.begin())
        }
    }

    func testStartupLookupCanRecoverAfterToastAndFailedRead() throws {
        let session = Session(same: ==)
        _ = session.begin()
        session.opened(12)
        let lookup = try XCTUnwrap(session.begin())
        session.removed(12, closed: true, at: 1)
        XCTAssertNil(session.observed(visible: nil, editors: [], for: lookup))
        let retry = try XCTUnwrap(session.focusChanged())
        XCTAssertNotNil(session.observed(visible: [77], editors: [77], for: retry))
    }

    func testTransientCreationAndDelayedObservationDoNotConsumeCloseTap() throws {
        for visible in [[], [12]] {
            let session = Session(same: ==)
            XCTAssertNotNil(session.accept(77, foremost: true, for: try XCTUnwrap(session.begin())))
            session.removed(77, closed: true, at: 1)
            session.opened(12)
            let lookup = try XCTUnwrap(session.begin())
            session.removed(12, closed: true, at: 1.002)
            XCTAssertNil(session.observed(visible: visible, editors: [], for: lookup, focused: 12, at: 1.005))
            XCTAssertEqual(session.switchFrom(front: nil, ownerActive: true, underneath: 1, at: 1.01), 1)
            XCTAssertNil(session.switchFrom(front: nil, ownerActive: true, underneath: 1, at: 1.02))
        }
    }

    func testIncompleteEditorAfterSwitchWaitsForAnIdentifyingTitle() throws {
        for text: String? in [nil, "", " \t\n"] { XCTAssertNil(TemporaryPanel.identifyingText(text)) }
        XCTAssertEqual(TemporaryPanel.identifyingText("Settings"), "Settings")
        XCTAssertEqual(TemporaryPanel.identifyingText("Capture & Redact"), "Capture & Redact")
        let s = Session(same: ==)
        s.clear()
        s.opened(78)
        let first = try XCTUnwrap(s.begin())
        XCTAssertNil(s.observed(visible: [78, 77], editors: [77], for: first, unresolved: [78], focused: 78))
        XCTAssertFalse(s.holding)
        let retry = try XCTUnwrap(s.focusChanged())
        let found = try XCTUnwrap(s.observed(visible: [78, 77], editors: [78, 77], for: retry, focused: 78))
        XCTAssertEqual(found.map(\.index), [0], "the previously dismissed editor stays dismissed")
        s.removed(78, closed: true, at: 1)
        let focused = try XCTUnwrap(s.focusChanged())
        XCTAssertNil(s.observed(visible: [77, 12], editors: [77], for: focused, focused: 77, at: 1.005))
        XCTAssertNil(s.switchFrom(front: nil, ownerActive: true, underneath: 1, at: 1.01),
                     "choosing the dismissed editor ends the fallback without reopening it")
        s.clear()
        XCTAssertNil(s.focusChanged())
    }

    func testVisibleCompetingFocusOutweighsAnIncompleteClassification() throws {
        for focused: Int? in [12, nil, 77] {
            for retired in [false, true] {
                let s = Session(same: ==)
                XCTAssertNotNil(s.accept(77, foremost: true, for: try XCTUnwrap(s.begin())))
                s.removed(77, closed: true, at: 1)
                s.opened(12)
                let note = try XCTUnwrap(s.focusChanged())
                if retired { s.removed(12, closed: true, at: 1.001) }
                XCTAssertNil(s.observed(visible: [12], editors: [], for: note, unresolved: [12], focused: focused, at: 1.005))
                let first = s.switchFrom(front: nil, ownerActive: true, underneath: 1, at: 1.01)
                XCTAssertEqual(first, focused == 12 && !retired ? nil : 1)
                XCTAssertNil(s.switchFrom(front: nil, ownerActive: true, underneath: 1, at: 1.02))
            }
        }
    }

    func testRetiredToastInAnotherIncompleteSnapshotDoesNotTakeFocus() throws {
        let s = Session(same: ==)
        XCTAssertNotNil(s.accept(77, foremost: true, for: try XCTUnwrap(s.begin())))
        s.removed(77, closed: true, at: 1)
        s.opened(12)
        s.removed(12, closed: true, at: 1.001)
        let note = try XCTUnwrap(s.focusChanged())
        XCTAssertNil(s.observed(visible: [12], editors: [], for: note, unresolved: [12], focused: 12, at: 1.005))
        XCTAssertEqual(s.switchFrom(front: nil, ownerActive: true, underneath: 1, at: 1.01), 1)
    }

    func testPartialFocusedEditorKeepsItsPlacementAndItsOwnCloseTap() throws {
        for focused in [77, 78] {
            let s = Session(same: ==)
            let first = try XCTUnwrap(s.observed(visible: [77, 78], editors: [77, 78], for: try XCTUnwrap(s.begin()), focused: 77))
            let other = focused == 77 ? 78 : 77
            let next = try XCTUnwrap(s.observed(visible: [other, focused], editors: [other],
                                               for: try XCTUnwrap(s.focusChanged()), unresolved: [focused], focused: focused))
            XCTAssertTrue(next[0].placement === first[other == 77 ? 0 : 1].placement)
            s.removed(other, closed: true, at: 1)
            XCTAssertEqual(s.switchFrom(front: nil, ownerActive: true, underneath: 1, at: 2), 1)
        }
    }

    func testSoleDismissedEditorCanTakeFocusWithoutBeingPresentedAgain() throws {
        for focused in [77, nil] {
            let s = Session(same: ==)
            let initial = try XCTUnwrap(s.begin())
            XCTAssertFalse(initial.needsFocus(visible: 1, editors: 1))
            XCTAssertTrue(initial.needsFocus(visible: 2, editors: 2))
            XCTAssertNotNil(s.accept(77, foremost: true, for: initial))
            s.clear()
            s.opened(78)
            XCTAssertNotNil(s.accept(78, foremost: true, for: try XCTUnwrap(s.begin())))
            XCTAssertTrue(s.removed(78, closed: true, at: 1))
            let note = try XCTUnwrap(s.focusChanged())
            XCTAssertFalse(note.needsFocus(visible: 0, editors: 0))
            XCTAssertTrue(note.needsFocus(visible: 1, editors: 1))
            XCTAssertNil(s.observed(visible: [77], editors: [77], for: note, focused: focused, at: 1.005))
            XCTAssertEqual(s.switchFrom(front: nil, ownerActive: true, underneath: 1, at: 1.01), focused == nil ? 1 : nil)
            XCTAssertNil(s.switchFrom(front: nil, ownerActive: true, underneath: 1, at: 1.02))
            XCTAssertFalse(s.holding)
        }
    }

    func testOnlyConfirmedCompetingFocusCancelsAnEditorClose() throws {
        for competing in [true, false] {
            let session = Session(same: ==)
            XCTAssertNotNil(session.accept(77, foremost: true, for: try XCTUnwrap(session.begin())))
            session.removed(77, closed: true, at: 1)
            session.opened(12)
            let note = try XCTUnwrap(session.focusChanged())
            XCTAssertNil(session.observed(visible: [12], editors: [], for: note, focused: competing ? 12 : nil, at: 1.005))
            XCTAssertEqual(session.switchFrom(front: nil, ownerActive: true, underneath: 1, at: 1.01), competing ? nil : 1)
        }
    }

    func testTapDuringReplacementInspectionConsumesOnlyItsPredecessor() throws {
        for inferred in [false, true] {
            for focus: Int? in [78, nil] {
                let s = Session(same: ==)
                _ = try XCTUnwrap(s.accept(77, foremost: true, for: XCTUnwrap(s.begin())))
                if inferred {
                    _ = s.observed(visible: [], editors: [], for: try XCTUnwrap(s.begin()), at: 1)
                } else {
                    s.removed(77, closed: true, at: 1)
                }
                s.opened(78)
                let pending = try XCTUnwrap(s.begin())
                XCTAssertEqual(s.switchFrom(front: nil, ownerActive: true, underneath: 1, at: 1.01), 1)
                XCTAssertNil(s.switchFrom(front: nil, ownerActive: true, underneath: 1, at: 1.02))
                XCTAssertNotNil(s.observed(visible: [78], editors: [78], for: pending, focused: focus, at: 1.03))
                s.removed(78, closed: true, at: 5)
                XCTAssertEqual(s.switchFrom(front: nil, ownerActive: true, underneath: 2, at: 5.01), 2)
                XCTAssertNil(s.switchFrom(front: nil, ownerActive: true, underneath: 2, at: 5.02))
            }
        }
    }

    func testMinimizedSnapshotCancelsOnlyMatchingProvisionalClose() throws {
        for minimized in [77, 78] {
            for delayedNote in [false, true] {
                for destroyed in [false, true] {
                    let s = Session(same: ==)
                    _ = try XCTUnwrap(s.accept(77, foremost: true, for: XCTUnwrap(s.begin())))
                    _ = s.observed(visible: [], editors: [], for: try XCTUnwrap(s.begin()), at: 2)
                    if destroyed { s.removed(77, closed: true, at: 2.005) }
                    let update = try XCTUnwrap(s.begin())
                    _ = s.observed(visible: [minimized], editors: [], for: update, minimized: [minimized], at: 2.01)
                    if delayedNote { s.removed(minimized, closed: false, at: 2.015) }
                    let tap = s.switchFrom(front: nil, ownerActive: true, underneath: 1, at: 2.02)
                    XCTAssertEqual(tap, destroyed || minimized != 77 ? 1 : nil)
                    XCTAssertNil(s.switchFrom(front: nil, ownerActive: true, underneath: 1, at: 2.03))
                }
            }
        }
    }

    func testToastAndRepeatedOwnerSnapshotsDoNotRearmConsumedEditor() throws {
        for focus: Int? in [nil, 77] {
            for order in [[12, 77], [77, 12]] {
                let s = Session(same: ==)
                let placement = try XCTUnwrap(s.accept(77, foremost: true, for: XCTUnwrap(s.begin())))
                XCTAssertEqual(s.switchFrom(front: nil, ownerActive: true, underneath: 1, at: 1), 1)
                s.opened(12)
                for _ in 0..<3 {
                    let lookup = try XCTUnwrap(s.focusChanged())
                    let rows = try XCTUnwrap(s.observed(visible: order, editors: [77], for: lookup, focused: focus))
                    XCTAssertTrue(rows.first?.placement === placement)
                }
                s.removed(77, closed: true, at: 1.02)
                XCTAssertNil(s.switchFrom(front: nil, ownerActive: true, underneath: 1, at: 1.03))
            }
        }
    }

    func testConsumedEditorCanEarnAnotherSwitchInANewLifetime() throws {
        for closeBeforeTap in [false, true] {
            for destroy in [false, true] {
                let s = Session(same: ==)
                let original = try XCTUnwrap(s.accept(77, foremost: true, for: XCTUnwrap(s.begin())))
                if closeBeforeTap { s.removed(77, closed: destroy, at: 1) }
                let first = s.switchFrom(front: nil, ownerActive: true, underneath: 1, at: 1.01)
                XCTAssertEqual(first, closeBeforeTap && !destroy ? nil : 1)
                if !closeBeforeTap { s.removed(77, closed: destroy, at: 1.02) }
                s.opened(77)
                let restored = try XCTUnwrap(s.accept(77, foremost: true, for: XCTUnwrap(s.begin())))
                XCTAssertFalse(restored === original)
                s.removed(77, closed: true, at: 5)
                XCTAssertEqual(s.switchFrom(front: nil, ownerActive: true, underneath: 2, at: 5.01), 2)
                XCTAssertNil(s.switchFrom(front: nil, ownerActive: true, underneath: 2, at: 5.02))
            }
        }
    }

    func testConfirmedCompetingFocusAllowsReturnToConsumedEditor() throws {
        let s = Session(same: ==)
        _ = try XCTUnwrap(s.accept(77, foremost: true, for: XCTUnwrap(s.begin())))
        XCTAssertEqual(s.switchFrom(front: nil, ownerActive: true, underneath: 1, at: 1), 1)
        for focus in [12, 77] {
            let lookup = try XCTUnwrap(s.focusChanged())
            _ = s.observed(visible: [12, 77], editors: [77], for: lookup, focused: focus)
        }
        s.removed(77, closed: true, at: 5)
        XCTAssertEqual(s.switchFrom(front: nil, ownerActive: true, underneath: 2, at: 5.01), 2)
        XCTAssertNil(s.switchFrom(front: nil, ownerActive: true, underneath: 2, at: 5.02))
    }

    func testOnlyFrontmostRegularFocusCancelsARecentClose() throws {
        for inferred in [false, true] {
            for frontmost in [false, true] {
                let s = Session(same: ==)
                _ = try XCTUnwrap(s.accept(77, foremost: true, for: XCTUnwrap(s.begin())))
                if inferred {
                    _ = s.observed(visible: [], editors: [], for: try XCTUnwrap(s.begin()), at: 1)
                } else {
                    s.removed(77, closed: true, at: 1)
                }
                for _ in 0..<3 {
                    if let lookup = s.focusChanged(owner: false, frontmost: frontmost) {
                        _ = s.observed(visible: [], editors: [], for: lookup, at: 1.01)
                    }
                }
                XCTAssertEqual(s.switchFrom(front: nil, ownerActive: true, underneath: 1, at: 1.02), frontmost ? nil : 1)
                XCTAssertNil(s.switchFrom(front: nil, ownerActive: true, underneath: 1, at: 1.03))
            }
        }
    }

    func testBackgroundFocusStillInspectsStackAndSkipsUnneededWorkspaceReads() throws {
        let s = Session(same: ==)
        var reads = 0
        func check() -> Bool { reads += 1; return false }
        XCTAssertNil(s.focusChanged(owner: false, frontmost: check()))
        let first = try XCTUnwrap(s.focusChanged(owner: true, frontmost: check()))
        _ = try XCTUnwrap(s.accept(77, foremost: true, for: first))
        XCTAssertEqual(reads, 0)
        let pending = try XCTUnwrap(s.focusChanged(owner: false, frontmost: check()))
        XCTAssertEqual(reads, 1)
        XCTAssertFalse(first.valid)
        XCTAssertNotNil(s.observed(visible: [77], editors: [77], for: pending))
    }

    func testDuplicateCreationDuringStackGapPreservesDragAndConsumedTap() throws {
        for restored in [false, true] {
            let s = Session(same: ==)
            s.clear()
            s.opened(78)
            let original = try XCTUnwrap(s.accept(78, foremost: true, for: XCTUnwrap(s.begin())))
            var writes = 0
            original.centerOnce { writes += 1; return true }
            XCTAssertEqual(s.switchFrom(front: nil, ownerActive: true, underneath: 1, at: 1), 1)
            _ = s.observed(visible: [], editors: [], for: try XCTUnwrap(s.begin()), at: 1.01)
            s.opened(78, restored: restored)
            s.opened(78)
            let placement = try XCTUnwrap(s.accept(78, foremost: true, for: XCTUnwrap(s.begin())))
            XCTAssertFalse(original.valid)
            placement.centerOnce { writes += 1; return true }
            XCTAssertEqual(writes, restored ? 2 : 1)
            s.removed(78, closed: true, at: 2)
            XCTAssertEqual(s.switchFrom(front: nil, ownerActive: true, underneath: 1, at: 2.01), restored ? 1 : nil)
            XCTAssertNil(s.switchFrom(front: nil, ownerActive: true, underneath: 1, at: 2.02))
        }
    }

    func testMissingStackSuspendsOnlyWritesAndPreservesTheDrag() throws {
        for tap in [false, true] {
            let s = Session(same: ==)
            s.clear()
            s.opened(78)
            let initial = try XCTUnwrap(s.observed(visible: [78, 77], editors: [78, 77],
                                                    for: XCTUnwrap(s.begin()), focused: 78))
            XCTAssertEqual(initial.map(\.index), [0])
            let first = initial[0].placement
            first.centerOnce { true }
            for _ in 0..<3 {
                _ = s.observed(visible: [], editors: [], for: try XCTUnwrap(s.focusChanged()), at: 1)
                XCTAssertFalse(first.valid)
                XCTAssertFalse(s.holding)
            }
            if tap { XCTAssertEqual(s.switchFrom(front: nil, ownerActive: true, underneath: 1, at: 1.01), 1) }
            let result = try XCTUnwrap(s.observed(visible: [77, 78], editors: [77, 78],
                                                   for: XCTUnwrap(s.focusChanged()), focused: 78))
            XCTAssertEqual(result.map(\.index), [1], "a dismissed predecessor must stay dismissed")
            XCTAssertFalse(first.valid)
            XCTAssertTrue(result[0].placement.valid)
            result[0].placement.centerOnce { XCTFail("reappearance must preserve a drag"); return true }
            s.removed(78, closed: true, at: 5)
            XCTAssertEqual(s.switchFrom(front: nil, ownerActive: true, underneath: 2, at: 5.01), tap ? nil : 2)
        }
    }

    func testDismissalSurvivesDelayedCreationUntilTheLifetimeEnds() throws {
        for pending in [false, true] {
            for boundary in 0...3 {
                let s = Session(same: ==)
                s.opened(77)
                let first = try XCTUnwrap(s.begin())
                if !pending {
                    let placement = try XCTUnwrap(s.accept(77, foremost: true, for: first))
                    placement.centerOnce { true }
                }
                for _ in 0..<3 {
                    s.clear()
                    s.opened(77)
                    XCTAssertNil(s.begin())
                    XCTAssertFalse(s.holding)
                }
                XCTAssertFalse(first.valid)
                switch boundary {
                case 0: s.removed(77, closed: true, at: 1)
                case 1: s.removed(77, closed: false, at: 1)
                case 2: s.opened(77, restored: true)
                default: s.clear(restart: true)
                }
                s.opened(77)
                let reopened = try XCTUnwrap(s.accept(77, foremost: true, for: XCTUnwrap(s.begin())))
                var writes = 0
                reopened.centerOnce { writes += 1; return true }
                XCTAssertEqual(writes, 1)
            }
        }
    }

    func testTapDuringSameIdentityReopenBelongsToPreviousClose() throws {
        for restored in [true, false] {
            for duplicate in [true, false] {
                let s = Session(same: ==)
                _ = try XCTUnwrap(s.accept(77, foremost: true, for: XCTUnwrap(s.begin())))
                s.removed(77, closed: true, at: 1)
                s.opened(77, restored: restored)
                let next = try XCTUnwrap(s.begin())
                XCTAssertEqual(s.switchFrom(front: nil, ownerActive: true, underneath: 1, at: 1.01), 1)
                XCTAssertNil(s.switchFrom(front: nil, ownerActive: true, underneath: 1, at: 1.02))
                if duplicate { s.opened(77) }
                XCTAssertNotNil(s.observed(visible: [77], editors: [77], for: next, focused: 77, at: 1.03))
                s.removed(77, closed: true, at: 5)
                XCTAssertEqual(s.switchFrom(front: nil, ownerActive: true, underneath: 2, at: 5.01), 2)
                XCTAssertNil(s.switchFrom(front: nil, ownerActive: true, underneath: 2, at: 5.02))
            }
        }
    }

    func testRemovalOrClearRevokesSuspendedAdmission() throws {
        for closed: Bool? in [true, false, nil] {
            let s = Session(same: ==)
            s.clear()
            s.opened(78)
            let first = try XCTUnwrap(s.accept(78, foremost: true, for: XCTUnwrap(s.begin())))
            _ = s.observed(visible: [], editors: [], for: try XCTUnwrap(s.begin()), at: 1)
            if let closed { s.removed(78, closed: closed, at: 1.01) } else { s.clear() }
            s.opened(12)
            let retry = try XCTUnwrap(s.begin())
            XCTAssertNil(s.observed(visible: [78, 12], editors: [78], for: retry, focused: 78))
            XCTAssertFalse(first.valid)
            XCTAssertFalse(s.holding)
            if closed == nil {
                s.opened(78)
                XCTAssertNil(s.begin(), "still dismissed until a genuine restore")
                s.opened(78, restored: true)
            }
            s.opened(78)
            let reopened = try XCTUnwrap(s.accept(78, foremost: true, for: XCTUnwrap(s.begin())))
            var writes = 0
            reopened.centerOnce { writes += 1; return true }
            XCTAssertEqual(writes, 1)
        }
    }

    func testFocusWithoutWindowIDDoesNotRequirePresentation() throws {
        for focused: Int? in [12, nil, 77, 99] {
            for retired in [false, true] {
                let s = Session(same: ==)
                _ = try XCTUnwrap(s.accept(77, foremost: true, for: XCTUnwrap(s.begin())))
                s.removed(77, closed: true, at: 1)
                s.opened(12)
                let note = try XCTUnwrap(s.focusChanged())
                if retired { s.removed(12, closed: true, at: 1.001) }
                XCTAssertTrue(note.needsFocus(visible: 0, editors: 0, unresolved: 1))
                XCTAssertTrue(note.needsFocus(visible: 1, editors: 1, unresolved: 1))
                XCTAssertNil(s.observed(visible: [], editors: [], for: note, unresolved: [12], focused: focused, at: 1.005))
                XCTAssertFalse(s.holding)
                let tap = s.switchFrom(front: nil, ownerActive: true, underneath: 1, at: 1.01)
                XCTAssertEqual(tap, focused == 12 && !retired ? nil : 1)
                XCTAssertNil(s.switchFrom(front: nil, ownerActive: true, underneath: 1, at: 1.02))
            }
        }
    }

    func testTapBeforeDelayedSnapshotCannotRearmTheSameClose() throws {
        for focus: Int? in [nil, 77] {
            let s = Session(same: ==)
            let original = try XCTUnwrap(s.accept(77, foremost: true, for: XCTUnwrap(s.begin())))
            let pending = try XCTUnwrap(s.focusChanged())
            XCTAssertEqual(s.switchFrom(front: nil, ownerActive: true, underneath: 1, at: 1), 1)
            let late = try XCTUnwrap(s.observed(visible: [77], editors: [77], for: pending, focused: focus))
            XCTAssertTrue(late[0].placement === original)
            XCTAssertTrue(s.removed(77, closed: true, at: 1.01))
            XCTAssertNil(s.switchFrom(front: nil, ownerActive: true, underneath: 1, at: 1.02))
            s.opened(78)
            let next = try XCTUnwrap(s.begin())
            XCTAssertNotNil(s.observed(visible: [78], editors: [78], for: next))
            XCTAssertEqual(s.switchFrom(front: nil, ownerActive: true, underneath: 1, at: 1.03), 1)
        }
    }

    func testDestroyedToastCannotClaimFocusInLaterCompleteSnapshots() throws {
        for reopen in [false, true] {
            let s = Session(same: ==)
            XCTAssertNotNil(s.accept(77, foremost: true, for: try XCTUnwrap(s.begin())))
            s.removed(77, closed: true, at: 1)
            s.opened(12)
            s.removed(12, closed: true, at: 1.001)
            if reopen { s.opened(12) }
            let late = try XCTUnwrap(s.focusChanged())
            XCTAssertNil(s.observed(visible: [12], editors: [], for: late, focused: 12, at: 1.002))
            XCTAssertEqual(s.switchFrom(front: nil, ownerActive: true, underneath: 1, at: 1.01), reopen ? nil : 1)
            XCTAssertNil(s.switchFrom(front: nil, ownerActive: true, underneath: 1, at: 1.02))
        }
    }

    func testFocusedEditorBehindToastOrAnotherEditorOwnsOnlyTheFirstCloseTap() throws {
        for (front, focused, tap, expected): (Int, Int, Double, WindowID?) in [
            (12, 77, 1.01, 1), (12, 12, 1.01, nil), // Toast or focused Settings.
            (78, 77, 1.01, 1), (78, 77, 2, nil), (78, 78, 2, 1) // Closed or still focused.
        ] {
            let session = Session(same: ==)
            let editors = front == 12 ? [77] : [78, 77]
            let note = try XCTUnwrap(session.begin())
            XCTAssertNotNil(session.observed(visible: [front, 77], editors: editors, for: note, focused: focused))
            XCTAssertTrue(session.removed(77, closed: true, at: 1))
            XCTAssertEqual(session.switchFrom(front: nil, ownerActive: true, underneath: 1, at: tap), expected)
            XCTAssertNil(session.switchFrom(front: nil, ownerActive: true, underneath: 1, at: tap + 0.01))
        }
    }

    func testStartupRemovalBeforeClassificationRejectsOnlyThatEditorUntilRestored() throws {
        for closed in [false, true] {
            let session = Session(same: ==)
            let lookup = try XCTUnwrap(session.begin())
            XCTAssertFalse(session.removed(77, closed: closed, at: 1))
            XCTAssertFalse(session.removed(77, closed: closed, at: 1.001))
            let stale = try XCTUnwrap(session.observed(visible: [77, 78], editors: [77, 78], for: lookup, focused: 77))
            XCTAssertEqual(stale.map(\.index), [1])
            let retry = try XCTUnwrap(session.focusChanged())
            XCTAssertFalse(lookup.valid)
            XCTAssertNil(session.observed(visible: [77], editors: [77], for: lookup))
            let next = try XCTUnwrap(session.observed(visible: [78, 77], editors: [78, 77], for: retry, focused: 78))
            XCTAssertEqual(next.map(\.index), [0])
            XCTAssertTrue(stale.last?.placement === next.first?.placement)
            session.opened(77)
            let restored = try XCTUnwrap(session.observed(visible: [77, 78], editors: [77, 78], for: try XCTUnwrap(session.begin())))
            XCTAssertEqual(restored.map(\.index), [0, 1])
            XCTAssertTrue(next.first?.placement === restored.last?.placement)
        }
    }

    func testSeparateDisplaysRaiseOnlyEditorsCoveredByAnOrdinaryTile() {
        let left = CGRect(x: -1100, y: 50, width: 900, height: 700)
        let right = CGRect(x: 100, y: 50, width: 900, height: 700)
        var frames: [WindowID: CGRect] = [77: left, 1: right, 78: right]
        func raise(_ id: WindowID, modal: Bool = false) -> Bool {
            let visible = TemporaryPanel.covering(id, stack: [77, 1, 78], bounds: frames)
            return TemporaryPanel.mayRaise(id, stack: visible, tile: { $0 == 1 ? (42, $0) : nil },
                                           focus: { _ in 1 }, ordinary: { _ in !modal })
        }
        XCTAssertFalse(raise(77))
        XCTAssertTrue(raise(78))
        XCTAssertFalse(raise(78, modal: true))
        frames[77] = right
        XCTAssertFalse(raise(78), "Overlapping editors keep their order")
        frames[77] = nil
        XCTAssertFalse(raise(78), "An unknown surface may be a sheet")
        frames[78] = nil
        XCTAssertFalse(raise(78))
    }

    func testCoverHasNoArbitraryThirtyTwoChildLimit() throws {
        for count in [32, 33] {
            let children = Array(repeating: "AXButton", count: count)
            XCTAssertTrue(TemporaryPanel.ordinaryChildren(children) { $0 })
            for forbidden in ["AXSheet", "AXWindow"] {
                XCTAssertFalse(TemporaryPanel.ordinaryChildren(children + [forbidden]) { $0 })
            }
        }
    }
}
