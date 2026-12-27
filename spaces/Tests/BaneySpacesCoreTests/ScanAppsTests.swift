import BaneySpacesCore
import XCTest
import WindowRecords
@testable import BaneySpaces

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

final class FailedWindowReadTests: XCTestCase {
    func testTargetedReadsPreserveFailureUntilTheConsumerDecides() throws {
        let frame = CGRect(x: 7, y: 9, width: 30, height: 45)
        let row: [String: Any] = [kCGWindowNumber as String: 1, kCGWindowOwnerPID as String: 88,
            kCGWindowLayer as String: 0, kCGWindowBounds as String: frame.dictionaryRepresentation]
        for bad: CFArray? in [nil, [row, NSNull()] as CFArray] {
            let read = WindowMoves.bounds(of: [1, 2]) { _ in bad }
            XCTAssertNil(read)
            XCTAssertNil(WindowMoves.places(of: [1, 2]) { _ in bad })
            XCTAssertEqual(Tiling.observation(read, looks: 0), .retry)
            XCTAssertEqual(Tiling.observation(read, looks: 10), .abandon)
            XCTAssertThrowsError(try TilingTiming.sample(read, for: [1, 2]))
        }
        let empty = WindowMoves.bounds(of: [1]) { _ in [] as CFArray }
        XCTAssertEqual(Tiling.observation(empty, looks: 0), .frames([:]))
        XCTAssertTrue(WindowMoves.places(of: [1]) { _ in [] as CFArray }?.isEmpty == true)
        XCTAssertThrowsError(try TilingTiming.sample(empty, for: [1]))
        let valid = WindowMoves.bounds(of: [1]) { _ in [row] as CFArray }
        XCTAssertEqual(Tiling.observation(valid, looks: 1), .frames([1: frame]))
        XCTAssertEqual(try TilingTiming.sample(valid, for: [1]), [1: frame])
        XCTAssertEqual(WindowMoves.places(of: [1]) { _ in [row] as CFArray }?[1]?.bounds, frame)
        XCTAssertEqual(WindowMoves.bounds(of: []) { _ in XCTFail("no request needed"); return nil }, [:])
    }

    func testDisplayTransferCommitsOnlyAfterRequiredRead() {
        var writes = 0, changes = 0, reads = 0, placements = 0
        let hooks = Spaces.Startup(layout: { nil }, resume: { _ in })
        let spaces = Spaces(saved: SavedFrames(), startup: hooks, store: { _, _, _ in writes += 1 }) { _ in
            WindowRecords.snapshot([] as CFArray, apps: [])
        }
        spaces.start()
        spaces.model.sync(seen: [1], alive: [1])
        spaces.model.displays(["main", "second"])
        spaces.onChange = { changes += 1 }
        func send(_ target: DisplayKey, placing: Bool, frame: CGRect?) -> Bool {
            spaces.send(1, to: target, placing: placing, appName: "Fixture", frame: { reads += 1; return frame }) { _, _ in
                placements += 1
            }
        }
        XCTAssertFalse(send("second", placing: true, frame: nil))
        XCTAssertEqual(spaces.model.workspace(of: 1), 1)
        XCTAssertEqual([reads, placements, writes, changes], [1, 0, 1, 0])
        XCTAssertTrue(send("second", placing: true, frame: CGRect(x: 1, y: 2, width: 400, height: 300)))
        XCTAssertEqual(spaces.model.workspace(of: 1), 2)
        XCTAssertTrue(send("main", placing: false, frame: nil))
        XCTAssertEqual(spaces.model.workspace(of: 1), 1)
        XCTAssertEqual([reads, placements, writes, changes], [2, 1, 3, 2])
    }

    func testPermanentOutageStopsRetryingUntilWake() throws {
        var saved = SavedFrames()
        saved.hiddenApps = [42]
        saved.frames[1] = CGRect(x: 3, y: 5, width: 100, height: 90)
        var queue = [DispatchWorkItem](), reads = 0, writes = 0, unhides = 0, resumes = 0
        var available = false
        let hooks = Spaces.Startup(unhide: { _ in unhides += 1 }, retry: { queue.append($0) },
                                   layout: { nil }, resume: { _ in resumes += 1 })
        let spaces = Spaces(saved: saved, startup: hooks, store: { _, _, _ in writes += 1 }) { _ in
            reads += 1
            return WindowRecords.snapshot(available ? [] as CFArray : nil, apps: [])
        }
        spaces.start()
        for _ in 0..<3 { try XCTUnwrap(queue.popLast()).perform() }
        XCTAssertEqual(reads, 4)
        XCTAssertTrue(queue.isEmpty)
        XCTAssertFalse(spaces.active)
        spaces.persist()
        XCTAssertEqual(writes, 0)
        XCTAssertEqual(unhides, 1)
        XCTAssertEqual(spaces.saved, saved)
        available = true
        spaces.didWake()
        XCTAssertTrue(spaces.active)
        XCTAssertEqual(reads, 5)
        XCTAssertEqual(writes, 1)
        XCTAssertEqual(resumes, 1)
        XCTAssertEqual(unhides, 1)
        XCTAssertTrue(queue.isEmpty)
    }

    func testStartupRecoversOnceAndNeverPersistsTheOutage() throws {
        var saved = SavedFrames()
        saved.hiddenApps = [42]
        saved.frames[1] = CGRect(x: 3, y: 5, width: 100, height: 90)
        var unhidden = [pid_t](), retries = [DispatchWorkItem](), resumed = 0, reads = 0
        var written = [SavedFrames]()
        let hooks = Spaces.Startup(unhide: { unhidden.append($0) }, retry: { retries.append($0) },
                                   layout: { nil }, resume: { _ in resumed += 1 })
        let spaces = Spaces(saved: saved, startup: hooks, store: { frames, _, _ in written.append(frames) }) { _ in
            reads += 1
            return WindowRecords.snapshot(reads == 3 ? [] as CFArray : nil, apps: [])
        }
        spaces.start()
        for attempt in 1...2 {
            XCTAssertFalse(spaces.active)
            spaces.persist()
            XCTAssertTrue(written.isEmpty)
            XCTAssertEqual(spaces.saved, saved)
            XCTAssertEqual(unhidden, [42])
            XCTAssertEqual(resumed, 0)
            XCTAssertEqual(reads, attempt)
            XCTAssertEqual(retries.count, 1)
            try XCTUnwrap(retries.popLast()).perform()
        }
        XCTAssertTrue(spaces.active)
        XCTAssertEqual(unhidden, [42])
        XCTAssertEqual(written, [SavedFrames()])
        XCTAssertEqual(resumed, 1)
        XCTAssertTrue(retries.isEmpty)

        let suspended = Spaces(saved: saved, startup: hooks, store: { _, _, _ in XCTFail("unexpected write") }) { _ in
            reads += 1
            return WindowRecords.snapshot(nil, apps: [])
        }
        suspended.start()
        suspended.suspend()
        let cancelled = try XCTUnwrap(retries.popLast())
        XCTAssertTrue(cancelled.isCancelled)
        cancelled.perform()
        suspended.persist()
        suspended.restoreAll()
        suspended.didWake()
        XCTAssertTrue(retries.isEmpty)
        XCTAssertEqual(reads, 4)
        XCTAssertEqual(suspended.saved, saved)
        XCTAssertFalse(suspended.active)
        XCTAssertEqual(resumed, 1)
    }
}
