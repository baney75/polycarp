import XCTest
@testable import BaneySpacesCore

final class SteamSwitchTests: XCTestCase {
    /// WindowServer observations and recheck scheduling are controlled by each test.
    private final class Desktop {
        let screens = [CGRect(x: 0, y: 0, width: 1512, height: 982)]
        let home = CGRect(x: 8, y: 40, width: 1496, height: 934)
        var model = Workspaces(), saved = SavedFrames()
        var owner: [WindowID: Int32] = [11: 101, 12: 102, 13: 103]
        var library: DirectParking.Observation
        var queue: [DirectParking] = []
        var generation = 0, moves = 0, ignore = 0, attempts = 0
        var missHome = false, timeoutOnWrite = false

        init(split: Bool = false) {
            library = (101, home, !split, split, false, true)
            if split { owner[12] = 101 }
            model.sync(seen: [11, 12, 13], alive: [11, 12, 13])
            model.assign(12, to: 2)
        }

        @discardableResult func go(_ n: Int) -> Concealment {
            generation += 1
            let plan = model.switchTo(n)
            let bundles = [Int32(101): Catalog.steamHost, 102: "editor", 103: "com.valvesoftware.steam"]
            let direct = Set(bundles.compactMap { ScanApps.movesDirectly($0.value) ? $0.key : nil })
            let how = Concealment(plan: plan, owner: owner, direct: direct)
            if plan.show.contains(11), let frame = saved.frames[11], !library.minimized {
                if !missHome { library.bounds = Geometry.restoreFrame(saved: frame, size: home.size, screens: screens) }
                DirectParking.restored(11, frame: library.bounds, minimized: library.minimized, screens: screens, saved: &saved)
            }
            let going = Set(model.windows(on: n).compactMap { owner[$0] })
            let waking = how.waking(going: going, hiddenApps: saved.hiddenApps)
            let job = DirectParking(how, generation: generation, waking: library.hidden ? waking : []) { owner[$0] }
            run(job, first: true)
            return how
        }

        func tick() {
            let ready = queue
            queue = []
            for job in ready { run(job, first: false) }
        }

        private func run(_ job: DirectParking, first: Bool) {
            guard job.generation == generation else { return }
            func inspect() -> DirectParking.Decision {
                job.inspect(generation: generation, model: model, screens: screens) { $0 == 11 ? library : nil }
            }
            if let f = inspect().homes[11] {
                if saved.frames[11] == nil { saved.frames[11] = f }
                attempts += 1
                if timeoutOnWrite { library.responsive = false }
                else if ignore > 0 { ignore -= 1 }
                else { moves += 1; library.bounds?.origin = Geometry.hidingSpot(screens: screens) }
            }
            let result = inspect()
            if job.waking.subtracting(result.blocked).contains(101) { library.hidden = false; library.onScreen = true }
            if let next = job.next(result, first: first) { queue.append(next) }
        }
    }

    func testSplitOwnerWaitsForActualParkingBeforeItWakes() {
        for busy in [false, true] {
            let d = Desktop(split: true)
            d.library.responsive = !busy
            let how = d.go(2)
            XCTAssertEqual(how.park, [11])
            XCTAssertEqual(how.hideApps, [103])
            XCTAssertEqual(d.library.hidden, busy)
            XCTAssertEqual(how.waking(going: [], hiddenApps: []), [])
            d.library.responsive = true
            d.tick()
            XCTAssertFalse(d.library.hidden)
            XCTAssertEqual(d.saved.frames, [11: d.home])
            XCTAssertEqual(d.moves, 1)
            if busy {
                d.library.bounds = d.home.offsetBy(dx: 5, dy: 0)
                d.tick()
                XCTAssertEqual(d.moves, 2)
                XCTAssertEqual(d.saved.frames[11], d.home)
            }
        }
    }

    func testBusyHelpersAndTimedOutWritesRetryOnlyWhileAway() {
        for (wait, back) in [(false, false), (true, false), (false, true), (true, true)] {
            let d = Desktop()
            d.library.responsive = false
            d.go(2)
            if wait { d.tick() }
            XCTAssertTrue(d.saved.frames.isEmpty)
            if back { XCTAssertEqual(d.go(1).hideApps, [102]) }
            d.library.responsive = true
            d.timeoutOnWrite = true
            d.tick()
            XCTAssertEqual(d.moves, 0)
            d.timeoutOnWrite = false
            d.library.responsive = true
            d.tick()
            XCTAssertEqual(d.moves, back ? 0 : 1)
            XCTAssertEqual(d.saved.frames[11], back ? nil : d.home)
            XCTAssertTrue(d.queue.isEmpty)
        }
    }

    func testResponsiveIgnoredWritesAreVerifiedAndBounded() {
        for ignored in [2, 99] {
            let d = Desktop(split: true)
            d.ignore = ignored
            d.go(2)
            d.tick()
            XCTAssertTrue(d.library.hidden)
            for _ in 0..<10 { d.tick() }
            XCTAssertEqual(d.moves, ignored == 2 ? 1 : 0)
            XCTAssertEqual(d.library.hidden, ignored != 2)
            XCTAssertLessThanOrEqual(d.attempts, 4)
            XCTAssertTrue(d.queue.isEmpty)
        }
    }

    func testLatestSwitchOwnsTheSnapbackAndSuccessfulReturnClearsHome() {
        let d = Desktop()
        d.go(2)
        d.go(3)
        XCTAssertEqual(d.moves, 1)
        XCTAssertEqual(d.queue.map(\.generation), [1, 2])
        d.library.bounds = d.home.offsetBy(dx: 20, dy: 10)
        let current = d.queue.removeLast()
        d.tick()
        XCTAssertEqual(d.moves, 1)
        d.queue.append(current)
        d.tick()
        XCTAssertEqual(d.moves, 2)
        XCTAssertEqual(d.saved.frames[11], d.home)
        for minimized in [false, true] {
            d.library.minimized = minimized
            d.missHome = !minimized
            d.go(1)
            XCTAssertEqual(d.saved.frames[11], d.home)
        }
        d.library.minimized = false
        XCTAssertEqual(d.go(1).showApps, [101, 103])
        XCTAssertEqual(d.library.bounds, d.home)
        XCTAssertNil(d.saved.frames[11])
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
        let menu = "com.valvesoftware.steam"
        XCTAssertTrue(ScanApps.menuHandoff(frontBundle: menu, target: 11, top: 11))
        XCTAssertFalse(ScanApps.menuHandoff(frontBundle: menu, target: 11, top: 13))
        XCTAssertFalse(ScanApps.menuHandoff(frontBundle: "editor", target: 11, top: 11))
        XCTAssertFalse(ScanApps.menuHandoff(frontBundle: menu, target: 11, top: nil))
    }

    func testProductionUsesOneRecheckAndVerifiesPendingMenuFocusEvenWithoutAWait() throws {
        let code = try SourceText.code("Sources/BaneySpaces/Spaces.swift")
        func body(_ name: String) throws -> String { try XCTUnwrap(SourceText.block(after: "func " + name + "(", in: code)) }
        let apply = try body("apply")
        XCTAssertTrue(apply.contains("ScanApps.movesDirectly(") && apply.contains("waking.subtracting(blocked)"))
        XCTAssertLessThan(try XCTUnwrap(apply.range(of: "menuTarget = ")).lowerBound, try XCTUnwrap(apply.range(of: "if !waitForFocus")).lowerBound)
        XCTAssertTrue(try body("focused").contains("verifiedMenuHandoff()"))
        XCTAssertTrue(try body("followIfPending").contains("!verifiedMenuHandoff()"))
        XCTAssertTrue(try body("verifiedMenuHandoff").contains("ScanApps.menuHandoff("))
        XCTAssertFalse(try body("parkAlongside").contains("afterUnhide("))
        let recheck = try body("recheckParked")
        XCTAssertTrue(recheck.contains("recheckDirect(direct)") && recheck.components(separatedBy: "afterUnhide(").count == 2)
        XCTAssertTrue(try body("scheduleRetry").contains("self.recheckDirect(job)"))
        XCTAssertTrue(try body("bringHome").contains("DirectParking.restored("))
        let checkpoint = try body("checkpointParking")
        let stale = try XCTUnwrap(SourceText.block(after: "guard self.active, self.generation == gen else", in: checkpoint))
        XCTAssertTrue(stale.contains("self.recoverySnapshot") && stale.contains("current.save(to: Spaces.framesURL)"))
        let direct = try body("parkDirect")
        XCTAssertLessThan(try XCTUnwrap(direct.range(of: "checkpointParking(")).lowerBound, try XCTUnwrap(direct.range(of: "move(ready)")).lowerBound)
    }
}
