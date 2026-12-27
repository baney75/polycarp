import XCTest
@testable import BaneySpacesCore

final class SteamSwitchTests: XCTestCase {
    func testMenuHandoffRequiresTheActualTargetInFront() {
        XCTAssertTrue(ScanApps.menuHandoff(frontBundle: "com.valvesoftware.steam", target: 11, top: 11))
        XCTAssertFalse(ScanApps.menuHandoff(frontBundle: "com.valvesoftware.steam", target: 11, top: 12))
        XCTAssertFalse(ScanApps.menuHandoff(frontBundle: "editor", target: 11, top: 11))
        XCTAssertFalse(ScanApps.menuHandoff(frontBundle: "com.valvesoftware.steam", target: 11, top: nil))
    }

    func testSwitchRestoresEachWindowOnceAndKeepsTheRealOwner() {
        let display = CGRect(x: 0, y: 0, width: 1512, height: 982)
        let home = CGRect(x: 8, y: 40, width: 1496, height: 934)
        let away = CGRect(origin: Geometry.hidingSpot(screens: [display]), size: home.size)
        var model = Workspaces()
        model.sync(seen: [11, 12], alive: [11, 12])
        model.restore(current: 2, home: [11: 1, 12: 2], lastFocused: [1: 11, 2: 12])
        let owner: [WindowID: Int32] = [11: 101, 12: 102]
        let there = Concealment(plan: model.switchTo(2), owner: owner, direct: [101])
        XCTAssertEqual(there.park, [11])
        XCTAssertTrue(there.hideApps.isEmpty)
        XCTAssertTrue(Geometry.isStranded(away, screens: [display]))
        let back = model.switchTo(1)
        XCTAssertEqual(back.focus, 11)
        let restored = Geometry.restoreFrame(saved: home, size: away.size, screens: [display])
        XCTAssertEqual(restored, home)
        XCTAssertFalse(ParkRecheck.cameBack(restored, screens: [display], wantedAway: !model.isShown(1)))
    }

    func testDirectParkingCannotWaitForHideOrRestoreTheCorner() throws {
        let code = try SourceText.code("Sources/BaneySpaces/Spaces.swift")
        let park = try XCTUnwrap(SourceText.block(after: "private func parkAlongside(", in: code))
        XCTAssertLessThan(try XCTUnwrap(park.range(of: "!place.onScreen || Geometry.isStranded")).lowerBound,
                          try XCTUnwrap(park.range(of: "saved.frames[w.id] = f")).lowerBound)
        XCTAssertFalse(park.contains("whileHidden("))
        let home = try XCTUnwrap(SourceText.block(after: "private func bringHome(", in: code))
        XCTAssertTrue(home.contains("if direct.contains(w.pid) { return false }"))
        let later = try XCTUnwrap(SourceText.block(after: "private func recheckParked(", in: code))
        XCTAssertLessThan(try XCTUnwrap(later.range(of: "guard gen == generation, active")).lowerBound,
                          try XCTUnwrap(later.range(of: "WindowMoves.move(")).lowerBound)
    }

    func testRapidReversalKeepsTheLibraryOutOfOtherWorkspaces() {
        var model = Workspaces()
        model.sync(seen: [11, 12, 13], alive: [11, 12, 13])
        model.assign(12, to: 2)
        let owner: [WindowID: Int32] = [11: 101, 12: 102, 13: 103]
        let bundles = [Int32(101): Catalog.steamHost, 102: "editor", 103: "com.valvesoftware.steam"]
        let separate = Set(bundles.compactMap { pid, id in ScanApps.movesDirectly(id) ? pid : nil })
        for _ in 0..<10 {
            let out = Concealment(plan: model.switchTo(2), owner: owner, direct: separate)
            XCTAssertEqual(out.park, [11])
            XCTAssertEqual(out.hideApps, [103])
            let back = Concealment(plan: model.switchTo(1), owner: owner, direct: separate)
            XCTAssertTrue(back.park.isEmpty)
            XCTAssertEqual(back.showApps, [101, 103])
            XCTAssertEqual(back.hideApps, [102])
            // An earlier switch's recheck now finds the library right where it belongs.
            let frame = CGRect(x: 8, y: 40, width: 1496, height: 934)
            XCTAssertFalse(ParkRecheck.cameBack(frame, screens: [CGRect(x: 0, y: 0, width: 1512, height: 982)],
                                               wantedAway: !model.isShown(model.workspace(of: 11)!)))
        }
    }
}
