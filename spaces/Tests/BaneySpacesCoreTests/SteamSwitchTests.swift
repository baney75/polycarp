import XCTest
@testable import BaneySpacesCore

final class SteamSwitchTests: XCTestCase {
    /// Only the window server and clock are simulated. Queue the entire switch's job
    /// before changing what the server reports, just as the app does.
    private final class Desktop {
        let screens = [CGRect(x: 0, y: 0, width: 1512, height: 982)]
        let home = CGRect(x: 8, y: 40, width: 1496, height: 934)
        var model = Workspaces(), saved = SavedFrames()
        var owner: [WindowID: Int32] = [11: 101, 12: 102, 13: 103]
        var library: DirectParking.Observation
        var queue: [DirectParking] = []
        var generation = 0, moves = 0, timeoutOnWrite = false

        init() {
            library = (101, home, true, false, false, true)
            model.sync(seen: [11, 12, 13], alive: [11, 12, 13])
            model.assign(12, to: 2)
        }

        @discardableResult func go(_ n: Int) -> Concealment {
            generation += 1
            let bundles = [Int32(101): Catalog.steamHost, 102: "editor", 103: "com.valvesoftware.steam"]
            let direct = Set(bundles.compactMap { ScanApps.movesDirectly($0.value) ? $0.key : nil })
            let how = Concealment(plan: model.switchTo(n), owner: owner, direct: direct)
            let job = DirectParking(how, generation: generation) { owner[$0] }
            let going = Set(model.windows(on: n).compactMap { owner[$0] })
            _ = run(job, waking: how.waking(going: going, hiddenApps: saved.hiddenApps))
            if !job.owners.isEmpty { queue.append(job) }
            return how
        }

        func tick() {
            let ready = queue
            queue = ready.compactMap { run($0) }
        }

        private func run(_ job: DirectParking, waking: Set<Int32> = []) -> DirectParking? {
            let result = job.moves(generation: generation, model: model, screens: screens, waking: waking, saved: &saved) {
                $0 == 11 ? library : nil
            }
            if timeoutOnWrite && !result.ids.isEmpty {
                library.responsive = false
            } else {
                moves += result.ids.count
                if result.ids.contains(11) { library.bounds?.origin = Geometry.hidingSpot(screens: screens) }
            }
            return job.waiting(after: result) { _ in library.responsive }
        }
    }

    func testHiddenSplitHelperParksBeforeUnhide() {
        let d = Desktop()
        d.owner[12] = 101
        d.library.hidden = true
        d.library.onScreen = false
        let how = d.go(2)
        XCTAssertEqual(how.park, [11])
        XCTAssertEqual(how.hideApps, [103])
        XCTAssertEqual(d.saved.frames, [11: d.home])
        XCTAssertEqual(d.moves, 1)
        XCTAssertEqual(how.waking(going: [], hiddenApps: []), [])
        XCTAssertEqual(how.waking(going: [], hiddenApps: [101]), [101])
        d.library.hidden = false
        d.library.onScreen = true
        d.tick()
        XCTAssertEqual(d.moves, 1)
    }

    func testBusyHelperRecoversOnEitherRecheckAndOnlyWhileAway() {
        for (wait, back) in [(false, false), (true, false), (false, true), (true, true)] {
            let d = Desktop()
            d.library.responsive = false
            d.go(2)
            if wait { d.tick() }
            XCTAssertEqual(d.moves, 0)
            XCTAssertTrue(d.saved.frames.isEmpty)
            if back { XCTAssertEqual(d.go(1).hideApps, [102]) }
            d.library.responsive = true
            d.tick()
            XCTAssertEqual(d.moves, back ? 0 : 1)
            XCTAssertEqual(d.saved.frames[11], back ? nil : d.home)
            XCTAssertTrue(d.queue.isEmpty)
        }
    }

    func testHelperThatTimesOutOnTheMoveIsRetriedWithItsOriginalFrame() {
        let d = Desktop()
        d.library.responsive = false
        d.go(2)
        d.library.responsive = true
        d.timeoutOnWrite = true
        d.tick()
        XCTAssertEqual(d.moves, 0)
        XCTAssertEqual(d.saved.frames[11], d.home)
        d.timeoutOnWrite = false
        d.library.responsive = true
        d.library.bounds = d.home.offsetBy(dx: 20, dy: 10)
        d.tick()
        XCTAssertEqual(d.moves, 1)
        XCTAssertEqual(d.saved.frames[11], d.home)
        XCTAssertTrue(d.queue.isEmpty)
    }

    func testSecondSwitchOwnsLateReturnAndKeepsOriginalHome() throws {
        let d = Desktop()
        d.go(2)
        d.go(3)
        XCTAssertEqual(d.moves, 1)
        XCTAssertEqual(d.queue.map(\.generation), [1, 2])
        d.library.bounds = d.home.offsetBy(dx: 20, dy: 10)
        let current = d.queue.removeLast()
        d.tick()
        XCTAssertEqual(d.moves, 1, "the old switch can no longer move a window, even when still away")
        d.queue.append(current)
        d.tick()
        XCTAssertEqual(d.moves, 2)
        let saved = try XCTUnwrap(d.saved.frames[11])
        let back = d.go(1)
        XCTAssertEqual(back.showApps, [101, 103])
        XCTAssertEqual(Geometry.restoreFrame(saved: saved, size: try XCTUnwrap(d.library.bounds).size, screens: d.screens), d.home)
    }

    func testFreshObservationProtectsHiddenMinimizedReplacedAndStrandedWindows() {
        for state in ["hidden", "minimized", "replaced", "corner", "missing", "offscreen", "reassigned"] {
            let d = Desktop()
            d.library.responsive = false
            d.go(2)
            d.library.responsive = true
            switch state {
            case "hidden": d.library.hidden = true
            case "minimized": d.library.minimized = true
            case "replaced": d.library.pid = 104
            case "corner": d.library.bounds?.origin = Geometry.hidingSpot(screens: d.screens)
            case "missing": d.library.bounds = nil
            case "offscreen": d.library.onScreen = false
            default: d.model.assign(11, to: 2)
            }
            d.tick()
            XCTAssertEqual(d.moves, 0, state)
            XCTAssertTrue(d.saved.frames.isEmpty, state)
        }
    }

    func testMenuHandoffStopsAtTheNextIntentionalActivation() {
        let d = Desktop()
        d.go(2)
        d.go(1)
        let menu = "com.valvesoftware.steam"
        XCTAssertEqual(d.model.windows(on: 1).first, 11)
        XCTAssertTrue(ScanApps.menuHandoff(frontBundle: menu, target: 11, top: 11))
        XCTAssertFalse(ScanApps.menuHandoff(frontBundle: menu, target: 11, top: 13))
        XCTAssertFalse(ScanApps.menuHandoff(frontBundle: "editor", target: 11, top: 11))
        XCTAssertFalse(ScanApps.menuHandoff(frontBundle: menu, target: 11, top: nil))
    }

    func testSwitchWiresDirectRecheckAndFocusWithoutHidingTheHelper() throws {
        let code = try SourceText.code("Sources/BaneySpaces/Spaces.swift")
        let apply = try XCTUnwrap(SourceText.block(after: "private func apply(", in: code))
        XCTAssertTrue(apply.contains("ScanApps.movesDirectly("))
        XCTAssertLessThan(try XCTUnwrap(apply.range(of: "parkAlongside(how, screens: screens, waking: waking)")).lowerBound,
                          try XCTUnwrap(apply.range(of: "for pid in waking")).lowerBound)
        let focus = try XCTUnwrap(SourceText.block(after: "func focused()", in: apply))
        XCTAssertTrue(focus.contains("direct.contains(target.pid)") && focus.contains("return ScanApps.menuHandoff("))
        let park = try XCTUnwrap(SourceText.block(after: "private func parkAlongside(", in: code))
        XCTAssertTrue(park.contains("afterUnhide(job.generation)") && park.contains("recheckDirect(job)"))
        XCTAssertFalse(park.contains("whileHidden("))
        let retry = try XCTUnwrap(SourceText.block(after: "private func scheduleRetry(", in: code))
        XCTAssertTrue(retry.contains("self.recheckDirect(job)"))
        let home = try XCTUnwrap(SourceText.block(after: "private func bringHome(", in: code))
        XCTAssertTrue(home.contains("if direct.contains(w.pid) { return false }"))
    }
}
