import BaneySpacesCore
import XCTest
import WindowRecords

/// Silas turns regular when its window opens from the menu bar, with no launch or activation to say so. The cached app
/// list then left it out, every refresh skipped the scan, and its window had no workspace: it stayed in sight on every
/// workspace (2026-11-22).
final class ScanAppsTests: XCTestCase {
    func testSteamWindowOwnerIsScannedButUnrelatedAccessoriesAreLeftAlone() {
        let steam = "com.valvesoftware.steam.helper"
        XCTAssertTrue(ScanApps.includes(regular: false, accessory: true, bundleID: steam))
        XCTAssertFalse(ScanApps.includes(regular: false, accessory: false, bundleID: steam))
        XCTAssertFalse(ScanApps.includes(regular: false, accessory: true, bundleID: steam + ".renderer"))
        XCTAssertFalse(ScanApps.includes(regular: false, accessory: true, bundleID: nil))
        XCTAssertTrue(ScanApps.includes(regular: true, accessory: false, bundleID: nil))
    }

    func testAnAppNewlyDrawingAWindowOutsideTheListMakesTheListStale() {
        // Silas (pid 7) opened its window; the list read before that leaves it out.
        XCTAssertTrue(ScanApps.listStale(outsiders: [7], before: []))
        XCTAssertTrue(ScanApps.listStale(outsiders: [3, 7], before: [3]))
    }

    func testAnOutsiderSeenBeforeDoesNotReadTheListOnEveryRefresh() {
        // A menu bar app's own window, there all along: read once when it appeared, not again.
        XCTAssertFalse(ScanApps.listStale(outsiders: [3], before: [3]))
        XCTAssertFalse(ScanApps.listStale(outsiders: [], before: [3]))
        XCTAssertFalse(ScanApps.listStale(outsiders: [], before: []))
    }

    // Silas closing its window hides it and turns Silas accessory. Asked only as a regular app, Silas was never asked
    // again, and the closed window kept its workspace: Silas stayed on the dock tile and was hidden on every switch.
    func testAnAppThatTurnedAccessoryIsAskedWhileAWorkspaceHoldsItsWindow() {
        let covered = ScanApps.covered(regular: [1, 2], tracked: [2, 7]) { _ in true }
        XCTAssertEqual(covered, [1, 2, 7])
    }

    func testAnAppWithNoWindowOnAWorkspaceIsAskedOnlyIfItIsRegular() {
        // A menu bar app that never had a workspace window isn't asked.
        XCTAssertEqual(ScanApps.covered(regular: [1], tracked: []) { _ in true }, [1])
    }

    func testAnAppThatQuitIsNotAskedAndRegularAppsAreNotLookedUp() {
        var looked: [Int32] = []
        let covered = ScanApps.covered(regular: [1, 2], tracked: [1, 2, 9]) { pid in looked.append(pid); return false }
        XCTAssertEqual(covered, [1, 2])
        XCTAssertEqual(looked, [9], "only apps outside the regular list are looked up")
    }
}

/// Source checks for the wiring: they compile on any build, so they fail on one without it.
final class ScanAppsWiringTests: XCTestCase {
    func testHostSelectionAndOneTargetedReadBeforeTiling() throws {
        let windows = try SourceText.code("Sources/BaneySpaces/Windows.swift")
        let apps = try XCTUnwrap(SourceText.block(after: "static var regular:", in: windows))
        XCTAssertTrue(apps.contains("ScanApps.includes(") && apps.contains("!app.isTerminated") && apps.contains("app.processIdentifier != me"))
        let spaces = try SourceText.code("Sources/BaneySpaces/Spaces.swift")
        let scan = try XCTUnwrap(SourceText.block(after: "private func applyScan(", in: spaces))
        XCTAssertFalse(scan.contains("Windows.serverWindows()"))
        XCTAssertEqual(scan.components(separatedBy: "WindowMoves.bounds(").count - 1, 1)
        XCTAssertTrue(scan.contains(#"Set(list.map(\.id)).union(saved.frames.keys)"#))
        let heal = try XCTUnwrap(SourceText.block(after: "private func scheduleHeal()", in: spaces))
        XCTAssertTrue(heal.contains("UnplacedWindows.timerDelay("))
    }

    private func refreshBody() throws -> String {
        let spaces = try SourceText.code("Sources/BaneySpaces/Spaces.swift")
        return try XCTUnwrap(SourceText.block(after: "private func refresh(full: Bool, asking: Set<pid_t>, then body:", in: spaces))
    }

    func testScansAskTheAppsThatOwnAWorkspaceWindowNotOnlyRegularOnes() throws {
        let spaces = try SourceText.code("Sources/BaneySpaces/Spaces.swift")
        let start = try XCTUnwrap(SourceText.block(after: "private func scanStart(full: Bool, extra: Set<pid_t>)", in: spaces))
        XCTAssertTrue(start.contains("scanApps()"), "a scan must start from scanApps(), which keeps apps that turned accessory")
        XCTAssertFalse(start.contains("RunningApps.regular"), "regular apps alone leave out an app that turned accessory")
        XCTAssertTrue(try refreshBody().contains("scanApps()"), "refresh must compare the same app list the scan uses")
        let apps = try XCTUnwrap(SourceText.block(after: "private func scanApps()", in: spaces))
        XCTAssertTrue(apps.contains("ScanApps.covered(") && apps.contains("model.home"),
                      "the apps owning a window a workspace holds stay asked")
    }

    func testTheSnapshotNamesTheAppsOutsideTheList() throws {
        let outsider: [String: Any] = [kCGWindowNumber as String: 3, kCGWindowLayer as String: 0,
            kCGWindowOwnerPID as String: 88, kCGWindowIsOnscreen as String: true,
            kCGWindowBounds as String: CGRect.zero.dictionaryRepresentation]
        let snap = WindowRecords.snapshot([outsider] as CFArray, apps: [])
        XCTAssertTrue(snap.complete)
        XCTAssertEqual(snap.outsiders, [88])
        XCTAssertTrue(snap.appWindows.isEmpty)
    }

    func testARefreshReadsTheAppListAgainBeforeItSkipsTheScan() throws {
        let body = try refreshBody()
        let check = try XCTUnwrap(body.range(of: "listStale("), "refresh must ask whether the cached app list is stale")
        let reread = try XCTUnwrap(body.range(of: "RunningApps.invalidate()"), "a stale list must be read again")
        let skip = try XCTUnwrap(body.range(of: "clock.scan = \"skip\""))
        XCTAssertLessThan(check.lowerBound, skip.lowerBound, "the list is checked before the refresh decides nothing changed")
        XCTAssertLessThan(reread.lowerBound, skip.lowerBound)
    }
}
