import BaneySpacesCore
import XCTest

/// 2026-11-24: Word, launched at 22:14:17, missed one call at 22:14:18 ("asked again in 5.0s") and was still not asked at
/// 22:22:07, when a switch hid its window. A miss while an app was benched counted and started the wait again, silently,
/// and the bar's status read makes one every 15 s of any app it can't reach in 0.1 s.
final class AXBenchTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_795_576_458)
    private func at(_ s: TimeInterval) -> Date { start.addingTimeInterval(s) }

    func testOverlappingDetailsCannotStallPlacementOrClearItsTimeout() throws {
        var reads = AXDetailReads()
        XCTAssertTrue(reads.begin(7, now: start))
        XCTAssertFalse(reads.begin(7, now: start))
        reads.end(7, timedOut: true, now: start)
        XCTAssertFalse(reads.begin(7, now: at(0.9)))
        XCTAssertTrue(reads.begin(8, now: at(0.9)))
        XCTAssertTrue(reads.begin(7, now: at(1)))
        reads.end(7, timedOut: true, now: at(1))
        XCTAssertFalse(reads.begin(7, now: at(5)))
        reads.keep([8])
        XCTAssertTrue(reads.begin(7, now: at(5)))
        reads.end(7, timedOut: false, now: at(5))
        XCTAssertTrue(reads.begin(7, now: at(5)))

        let code = try SourceText.code("Sources/BaneySpaces/Windows.swift")
        let details = try XCTUnwrap(SourceText.block(after: "static func details(of windows:", in: code))
        XCTAssertTrue(details.contains("detailReads.begin") && details.contains("detailReads.end"))
        XCTAssertTrue(details.contains("isResponsive(pid)"))
        for call in [".checked(", ".bool(", "markUnresponsive(", "markResponsive("] {
            XCTAssertFalse(details.contains(call), "optional reads must leave the placement bench alone")
        }
    }

    func testOpeningAWindowInARunningAppGetsOneEarlyListing() {
        for age: TimeInterval? in [1, 260_000, nil] {
            var bench = AXBench()
            let wait = bench.missed(94_011, age: age, now: start, windowListTimeout: true)
            XCTAssertGreaterThan(wait, 0)
            let due = bench.retryDelay(now: start, waiting: [94_011])
            XCTAssertGreaterThan(due, wait)
            XCTAssertLessThan(due, 0.2)
            XCTAssertEqual(bench.missed(94_011, age: age, now: at(0.05), windowListTimeout: true), wait - 0.05, accuracy: 0.001)
            XCTAssertFalse(bench.isBenched(94_011, now: at(due)))
            XCTAssertEqual(bench.retryDelay(now: at(0.9), waiting: [94_011]), 0.01, accuracy: 0.001)
            XCTAssertEqual(bench.missed(94_011, age: age, now: at(1), windowListTimeout: true), 5)
            XCTAssertEqual(bench.missed(94_011, age: age, now: at(7), windowListTimeout: true), age == 1 ? 5 : 30)
        }
    }

    func testActivationWakesOnlyTheMissedOwnerWhileAnotherAppIsStillFrontmost() throws {
        var bench = AXBench()
        bench.missed(7, age: 500, now: start, windowListTimeout: true)
        bench.missed(8, age: 500, now: start)
        XCTAssertTrue(bench.activated(7))
        XCTAssertFalse(bench.isBenched(7, now: at(0.01)))
        XCTAssertTrue(bench.isBenched(8, now: at(0.01)))
        var scans = ScanRequests<Int>()
        scans.request(full: false, pids: [7])
        scans.request(full: false, pids: [7, 8])
        XCTAssertNil(scans.start(onlyIfWaitedOn: true))
        let (ticket, ask) = try XCTUnwrap(scans.start(onlyIfWaitedOn: false))
        XCTAssertEqual(ask.pids.filter { !bench.isBenched($0, now: at(0.02)) }, [7])
        XCTAssertFalse(ask.full)
        _ = scans.landed(ticket)
        XCTAssertNil(scans.start(onlyIfWaitedOn: false))
    }

    func testAHungOwnerCannotRefillItsRetryBudgetWithActivationOrAnOldFrameWrite() {
        for firstActivation in [0.01, 1.024] {
            var bench = AXBench()
            bench.missed(7, age: 500, now: start, windowListTimeout: true)
            if firstActivation > 1 {
                // A window-list retry also timed out, then the app finally came forward.
                XCTAssertEqual(bench.missed(7, age: 500, now: at(0.35), windowListTimeout: true), 5)
            }
            XCTAssertTrue(bench.activated(7))
            let delay = bench.missed(7, age: 500, now: at(firstActivation + 0.25), windowListTimeout: true)
            let next = firstActivation + 0.25 + delay
            XCTAssertEqual(next, firstActivation > 1 ? 5.35 : 5.26, accuracy: 0.001)
            for _ in 0..<100 {
                bench.answered(7, windowList: false)
                XCTAssertFalse(bench.activated(7))
                XCTAssertTrue(bench.isBenched(7, now: at(5)))
            }
            XCTAssertFalse(bench.isBenched(7, now: at(next + 0.01)))
            XCTAssertEqual(bench.missed(7, age: 500, now: at(next + 0.26), windowListTimeout: true), 30)
            bench.answered(7)
            XCTAssertFalse(bench.activated(7))
            XCTAssertLessThan(bench.missed(7, age: 500, now: at(6), windowListTimeout: true), 0.2)
            bench.keep([8])
            XCTAssertFalse(bench.activated(7))
            bench.missed(7, age: nil, now: at(7), windowListTimeout: true)
            bench.clear()
            XCTAssertFalse(bench.activated(7))
        }
    }

    func testAConcurrentTimeoutCannotHideTheMissingOwnerOrShortenItsWait() {
        var bench = AXBench()
        XCTAssertEqual(bench.missed(7, age: 500, now: start), 5)
        XCTAssertEqual(bench.missed(7, age: 500, now: at(0.1), windowListTimeout: true), 4.9, accuracy: 0.001)
        XCTAssertTrue(bench.activated(7))
        XCTAssertEqual(bench.missed(7, age: 500, now: at(1), windowListTimeout: true), 4, accuracy: 0.001)
        XCTAssertFalse(bench.activated(7))
        XCTAssertEqual(bench.missed(8, age: 500, now: at(2)), 5)
        XCTAssertFalse(bench.activated(8))
    }

    func testOnlyAWindowListTimeoutArmsTheTargetedRecovery() throws {
        let windows = try SourceText.code("Sources/BaneySpaces/Windows.swift")
        XCTAssertTrue(windows.contains("windowListTimeout: call == kAXWindowsAttribute && error == .cannotComplete"))
        let code = try SourceText.code("Sources/BaneySpaces/Spaces.swift")
        let activate = try XCTUnwrap(SourceText.block(after: "func appActivated(", in: code))
        XCTAssertTrue(activate.contains("if Windows.activated(pid) { retryScan([pid]) }"))
        let timer = try XCTUnwrap(SourceText.block(after: "private func scheduleRetry()", in: code))
        XCTAssertTrue(timer.contains("Windows.retryDelay(waiting: lastScan?.unsure ?? [])"))
        XCTAssertTrue(timer.contains("self.retryScan(ready)"))
        let retry = try XCTUnwrap(SourceText.block(after: "private func retryScan(", in: code))
        XCTAssertTrue(retry.contains("if switching { scans.request(full: false, pids: pids) }"))
        XCTAssertTrue(retry.contains("refresh(full: false, asking: pids, then: nil)"))
        XCTAssertTrue(try XCTUnwrap(SourceText.block(after: "private func finish()", in: code)).contains("startScan()"))
    }

    func testAMissWhileBenchedIsTheSameHang() {
        var bench = AXBench()
        XCTAssertEqual(bench.missed(7, age: nil, now: at(0)), 5)
        for t in stride(from: 0.5, to: 5, by: 0.5) { XCTAssertEqual(bench.missed(7, age: nil, now: at(t)), 5 - t, accuracy: 0.001) }
        XCTAssertFalse(bench.isBenched(7, now: at(5)), "free when the first wait ends")
        XCTAssertEqual(bench.missed(7, age: nil, now: at(6)), 30, "the second miss in a row, not the tenth")
    }

    /// What the bar did: a miss every 15 s, for ever. Each wait ends when it said it would, so a scan gets its turn.
    func testMissesDuringAWaitDontMoveItsEnd() {
        var bench = AXBench()
        bench.missed(7, age: nil, now: at(0))
        var freeAt: [Double] = []
        for t in stride(from: 1.0, through: 600, by: 1) {
            if !bench.isBenched(7, now: at(t)), freeAt.last.map({ t - $0 > 12 }) ?? true { freeAt.append(t) }
            if t.truncatingRemainder(dividingBy: 15) == 2 { bench.missed(7, age: nil, now: at(t)) }
        }
        XCTAssertEqual(freeAt, [5, 47, 167])
    }

    /// The bar's bench: cheap reads off the main thread, so no app waits over a minute to show its items again.
    func testABenchCanAskSooner() {
        var bench = AXBench(waits: [5, 30, 60])
        var t = 0.0
        for delay in [5.0, 30, 60, 60] {
            XCTAssertEqual(bench.missed(7, age: nil, now: at(t)), delay)
            t += delay
        }
    }

    func testAMissInTheFirstMinuteWaitsFiveSecondsAndDoesntAddUp() {
        var bench = AXBench()
        for t in stride(from: 0.0, to: 60, by: 6) { XCTAssertEqual(bench.missed(7, age: t, now: at(t)), 5) }
        XCTAssertEqual(bench.missed(7, age: 61, now: at(61)), 5, "the first strike")
        XCTAssertEqual(bench.missed(7, age: 67, now: at(67)), 30)
    }

    func testAnAppThatKeepsHangingIsAskedLessAndLess() {
        var bench = AXBench()
        var t = 0.0
        for delay in [5.0, 30, 120, 600, 600] {
            XCTAssertEqual(bench.missed(7, age: 4000, now: at(t)), delay)
            XCTAssertTrue(bench.isBenched(7, now: at(t + delay - 0.1)))
            t += delay
            XCTAssertFalse(bench.isBenched(7, now: at(t)))
        }
        bench.answered(7)
        XCTAssertEqual(bench.missed(7, age: 4000, now: at(t)), 5, "an answer wipes the slate")
    }

    /// The bar's reads stay off the window bench: only a call that can't reach `checked` is used there.
    func testTheBarNeverBenchesAnAppForWindowTracking() throws {
        let bar = try Repo.code("Sources/BaneySpaces/TopBarMenus.swift")
        let reader = try XCTUnwrap(SourceText.block(after: "enum BarReader", in: bar))
        // Every attribute read is Quiet's own (`ask.value(...)`).
        let loose = try NSRegularExpression(pattern: #"(?<!\bask)\.(value|string|bool|checked|windowID)\b\s*\("#)
        let found = loose.matches(in: reader, range: NSRange(reader.startIndex..., in: reader)).map { String(reader[Range($0.range, in: reader)!]) }
        XCTAssertEqual(found, [], "benches the app when it times out")
        XCTAssertFalse(reader.contains("markUnresponsive"))
        XCTAssertTrue(reader.contains("AXUIElementCopyAttributeValue("), "the reads are in the block checked here")
        XCTAssertTrue(reader.contains("statusBench.missed("), "a status miss goes on the bar's own bench")
    }
}
