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

    private func timeout(_ bench: inout AXBench, _ t: Double, age: Double? = 500) throws -> Double {
        let request = try XCTUnwrap(bench.beginList(7, now: at(t)))
        return try XCTUnwrap(bench.missed(7, age: age, now: at(t), windowListTimeout: true, request: request))
    }

    func testOpeningAWindowInARunningAppGetsOneEarlyListing() throws {
        for age: TimeInterval? in [1, 260_000, nil] {
            var bench = AXBench()
            let wait = try timeout(&bench, 0, age: age)
            let due = bench.retryDelay(now: start, waiting: [7])
            XCTAssertGreaterThan(due, wait)
            XCTAssertLessThan(due, 0.2)
            XCTAssertFalse(bench.canList(7, now: at(0.05)))
            XCTAssertTrue(bench.canList(7, now: at(due)))
            XCTAssertEqual(try timeout(&bench, 1, age: age), 5)
            XCTAssertEqual(try timeout(&bench, 7, age: age), age == 1 ? 5 : 30)
        }
    }

    func testAnExpiredUnrelatedStrikeCannotSpendTheFirstListRetry() throws {
        var bench = AXBench()
        XCTAssertEqual(bench.missed(7, age: 500, now: start), 5)
        XCTAssertFalse(bench.isBenched(7, now: at(5)))
        XCTAssertLessThan(try timeout(&bench, 6), 0.2)
        XCTAssertEqual(try timeout(&bench, 6.1), 30, "the ordinary strike survives the probe")
    }

    func testOnlyDispatchCanConsumeAnOverdueRetry() throws {
        var bench = AXBench()
        let original = try XCTUnwrap(bench.beginList(7, now: start))
        bench.missed(7, age: 500, now: start, windowListTimeout: true, request: original)
        // A slow neighbor holds the original scan open past the deadline.
        for t in [0.05, 0.3] {
            XCTAssertNil(bench.missed(7, age: 500, now: at(t), windowListTimeout: true))
            XCTAssertNil(bench.missed(7, age: 500, now: at(t), windowListTimeout: true, request: original))
        }
        XCTAssertEqual(bench.retryDelay(now: at(0.9), waiting: [7]), 0.01, accuracy: 0.001)
        XCTAssertTrue(bench.canList(7, now: at(0.9)))
        let retry = try XCTUnwrap(bench.beginList(7, now: at(0.91)))
        XCTAssertNil(bench.beginList(7, now: at(0.92)))
        XCTAssertNil(bench.missed(7, age: 500, now: at(0.93), windowListTimeout: true))
        XCTAssertFalse(bench.answered(7, request: original))
        XCTAssertEqual(bench.missed(7, age: 500, now: at(1.16), windowListTimeout: true, request: retry), 5)
    }

    func testAListProbeNeverShortensAnUnrelatedWaitInEitherOrder() throws {
        for listFirst in [true, false] {
            var bench = AXBench()
            let original = try XCTUnwrap(bench.beginList(7, now: at(-0.1)))
            if listFirst { bench.missed(7, age: 500, now: start, windowListTimeout: true, request: original) }
            XCTAssertEqual(bench.missed(7, age: 500, now: at(0.05)), 5)
            if !listFirst { bench.missed(7, age: 500, now: at(0.1), windowListTimeout: true, request: original) }
            XCTAssertLessThan(bench.retryDelay(now: at(0.1), waiting: [7]), 0.2)
            XCTAssertTrue(bench.isBenched(7, now: at(0.2)))
            XCTAssertEqual(try timeout(&bench, 0.2), 4.85, accuracy: 0.001)
            XCTAssertTrue(bench.activated(7))
            XCTAssertTrue(bench.isBenched(7, now: at(1)))
            XCTAssertEqual(try timeout(&bench, 1), 4.05, accuracy: 0.001)
            XCTAssertTrue(bench.isBenched(7, now: at(5)))
            XCTAssertFalse(bench.isBenched(7, now: at(5.06)))
        }
    }

    func testActivationFloodWhileSwitchingAndWhileTheProbeIsInFlight() throws {
        for late in [false, true] {
            var bench = AXBench(), scans = ScanRequests<Int>()
            let original = try XCTUnwrap(bench.beginList(7, now: start))
            bench.missed(7, age: 500, now: start, windowListTimeout: true, request: original)
            bench.missed(8, age: 500, now: start)
            var requests = [0], pending: (scan: Int, request: UInt64, end: Int)?
            var timer = Int((bench.retryDelay(now: start, waiting: [7]) * 1000).rounded())
            let activation = late ? 1025 : 10, finish = activation + 200
            for ms in stride(from: 5, to: 5000, by: 5) {
                let now = at(Double(ms) / 1000)
                if let probe = pending, ms == probe.end {
                    bench.missed(7, age: 500, now: now, windowListTimeout: true, request: probe.request)
                    _ = scans.landed(probe.scan)
                    pending = nil
                }
                if ms >= activation && bench.activated(7) { scans.request(full: false, pids: [7]) }
                if ms == timer {
                    scans.request(full: false, pids: Set([Int32(7), 8].filter { bench.canList($0, now: now) }))
                    timer = -1
                }
                if pending != nil {
                    XCTAssertFalse(bench.answered(7, request: original))
                    XCTAssertFalse(bench.answered(7), "a stale frame write")
                    XCTAssertFalse(bench.canList(7, now: now))
                }
                let switching = ms >= activation && ms < finish
                guard let (ticket, ask) = scans.start(onlyIfWaitedOn: switching) else { continue }
                XCTAssertFalse(ask.full)
                XCTAssertEqual(ask.pids, [7])
                let request = try XCTUnwrap(bench.beginList(7, now: now))
                requests.append(ms)
                pending = (ticket, request, ms + 250)
            }
            XCTAssertEqual(requests, late ? [0, 100, finish] : [0, finish])
            XCTAssertNil(scans.pending)
            XCTAssertTrue(bench.isBenched(7, now: at(5)))
            XCTAssertEqual(try timeout(&bench, 5.5), 30)
        }
    }

    func testWakeQuitAndSuccessfulListResetButStaleAnswersDoNot() throws {
        for wake in [true, false] {
            var bench = AXBench()
            _ = try timeout(&bench, 0)
            XCTAssertTrue(bench.activated(7))
            let old = try XCTUnwrap(bench.beginList(7, now: at(0.01)))
            if wake { bench.clear() } else { bench.keep([8]) }
            XCTAssertFalse(bench.activated(7))
            let new = try XCTUnwrap(bench.beginList(7, now: at(0.02)))
            XCTAssertFalse(bench.answered(7, request: old))
            XCTAssertNil(bench.missed(7, age: 500, now: at(0.03), windowListTimeout: true, request: old))
            XCTAssertTrue(bench.answered(7, request: new))
            XCTAssertLessThan(try timeout(&bench, 0.1), 0.2)
            XCTAssertTrue(bench.activated(7))
            let retry = try XCTUnwrap(bench.beginList(7, now: at(0.11)))
            XCTAssertTrue(bench.answered(7, request: retry))
            XCTAssertFalse(bench.activated(7))
            XCTAssertLessThan(try timeout(&bench, 0.2), 0.2)
        }
    }

    func testRefusedProbeRetiresTimeoutAndDeferredActivation() throws {
        for before in [true, false] {
            var bench = AXBench()
            _ = try timeout(&bench, 0)
            let retry = try XCTUnwrap(bench.beginList(7, now: at(0.1)))
            if before { XCTAssertFalse(bench.activated(7)) }
            XCTAssertEqual(bench.missed(7, age: 500, now: at(0.2), windowListTimeout: false, request: retry), 5)
            XCTAssertFalse(bench.activated(7))
            XCTAssertNil(bench.beginList(7, now: at(0.21)))
            XCTAssertNil(bench.beginList(7, now: at(5.19)))
            XCTAssertNotNil(bench.beginList(7, now: at(5.21)))
        }
    }

    func testUntrackedFocusLookupCannotSpinAfterAnUnticketedTimeout() throws {
        var bench = AXBench()
        XCTAssertNotNil(bench.missed(7, age: 500, now: start, windowListTimeout: true))
        XCTAssertFalse(bench.isBenched(7, now: at(0.15)))
        XCTAssertEqual(bench.missed(7, age: 500, now: at(0.2), windowListTimeout: true), 5)
        XCTAssertTrue(bench.isBenched(7, now: at(0.3)))
        let retry = try XCTUnwrap(bench.beginList(7, now: at(0.3)))
        XCTAssertTrue(bench.answered(7, request: retry))
        XCTAssertFalse(bench.isBenched(7, now: at(0.4)))
    }

    func testActivationsCannotResetARefusedListOrOtherOrdinaryErrors() throws {
        var bench = AXBench()
        for (start, delay) in [(0.0, 5.0), (5.0, 30.0), (35.0, 120.0)] {
            let request = try XCTUnwrap(bench.beginList(7, now: at(start)))
            XCTAssertEqual(bench.missed(7, age: 500, now: at(start), windowListTimeout: false, request: request), delay)
            for offset in [0.01, 0.5, delay - 0.01] {
                XCTAssertFalse(bench.activated(7))
                XCTAssertNil(bench.beginList(7, now: at(start + offset)))
            }
        }
    }

    func testALoneActivationDuringAnAutomaticProbeSurvivesFailureAndASwitch() throws {
        var bench = AXBench(), scans = ScanRequests<Int>()
        _ = try timeout(&bench, 0)
        let probe = try XCTUnwrap(bench.beginList(7, now: at(0.1)))
        XCTAssertFalse(bench.activated(7), "defer until the outstanding probe answers")
        XCTAssertFalse(bench.canList(7, now: at(0.15)))
        XCTAssertEqual(bench.missed(7, age: 500, now: at(0.35), windowListTimeout: true, request: probe), 5)
        let delay = bench.retryDelay(now: at(0.35), waiting: [7])
        XCTAssertLessThan(delay, 0.05)
        let ready = Set([Int32(7)].filter { bench.canList($0, now: at(0.35 + delay)) })
        XCTAssertEqual(ready, [7])
        scans.request(full: false, pids: ready)
        XCTAssertNil(scans.start(onlyIfWaitedOn: true))
        let (ticket, ask) = try XCTUnwrap(scans.start())
        XCTAssertEqual(ask.pids, [7])
        XCTAssertEqual(try timeout(&bench, 0.5), 4.85, accuracy: 0.001)
        _ = scans.landed(ticket)
        XCTAssertFalse(bench.activated(7))
        XCTAssertNil(bench.beginList(7, now: at(5)))
    }

    func testDeferredActivationIsDroppedOnSuccessWakeAndQuit() throws {
        for reset in 0...2 {
            var bench = AXBench()
            _ = try timeout(&bench, 0)
            let probe = try XCTUnwrap(bench.beginList(7, now: at(0.1)))
            XCTAssertFalse(bench.activated(7))
            if reset == 0 { XCTAssertTrue(bench.answered(7, request: probe)) }
            else if reset == 1 { bench.clear() }
            else { bench.keep([]) }
            XCTAssertNil(bench.missed(7, age: 500, now: at(0.35), windowListTimeout: true, request: probe))
            XCTAssertGreaterThan(bench.retryDelay(now: at(0.35), waiting: [7]), 5)
            XCTAssertFalse(bench.activated(7))
        }
    }

    func testTwoActivationsAndADueTimerCoalesceAcrossASwitch() throws {
        var bench = AXBench(), scans = ScanRequests<Int>()
        for pid: Int32 in [7, 8] {
            let request = try XCTUnwrap(bench.beginList(pid, now: start))
            bench.missed(pid, age: 500, now: start, windowListTimeout: true, request: request)
            XCTAssertTrue(bench.activated(pid))
            scans.request(full: false, pids: [pid])
            XCTAssertFalse(bench.activated(pid))
            XCTAssertNil(scans.start(onlyIfWaitedOn: true))
        }
        // The older timer knew only about 7. Its request cannot lose 8.
        XCTAssertTrue(bench.canList(7, now: at(0.1)))
        scans.request(full: false, pids: [7])
        XCTAssertNil(scans.start(onlyIfWaitedOn: true))
        let (ticket, ask) = try XCTUnwrap(scans.start())
        XCTAssertEqual(ask.pids, [7, 8])
        for pid in ask.pids {
            XCTAssertNotNil(bench.beginList(pid, now: at(0.2)))
            XCTAssertNil(bench.beginList(pid, now: at(0.2)))
        }
        _ = scans.landed(ticket)
        XCTAssertNil(scans.start())
    }

    func testASuccessfulListDoesNotForgiveAnUnrelatedBackoff() throws {
        for listFirst in [true, false] {
            var bench = AXBench()
            let first = try XCTUnwrap(bench.beginList(7, now: at(-0.1)))
            if listFirst { bench.missed(7, age: 500, now: start, windowListTimeout: true, request: first) }
            XCTAssertEqual(bench.missed(7, age: 500, now: at(0.05)), 5)
            if !listFirst { bench.missed(7, age: 500, now: at(0.1), windowListTimeout: true, request: first) }
            let probe = try XCTUnwrap(bench.beginList(7, now: at(0.2)))
            XCTAssertTrue(bench.answered(7, request: probe))
            XCTAssertFalse(bench.answered(7), "a late frame write cannot clear an outstanding failure")
            XCTAssertFalse(bench.activated(7))
            XCTAssertTrue(bench.isBenched(7, now: at(5)))
            XCTAssertFalse(bench.canList(7, now: at(5)))
            XCTAssertFalse(bench.isBenched(7, now: at(5.06)))
            XCTAssertEqual(bench.missed(7, age: 500, now: at(5.1)), 30)
        }
    }

    func testOnlyAWindowListTimeoutArmsTheTargetedRecovery() throws {
        let windows = try SourceText.code("Sources/BaneySpaces/Windows.swift")
        XCTAssertTrue(windows.contains("windowListTimeout: call == kAXWindowsAttribute && error == .cannotComplete"))
        let code = try SourceText.code("Sources/BaneySpaces/Spaces.swift")
        let activate = try XCTUnwrap(SourceText.block(after: "func appActivated(", in: code))
        XCTAssertTrue(activate.contains("if Windows.activated(pid) { retryScan([pid]) }"))
        let timer = try XCTUnwrap(SourceText.block(after: "private func scheduleRetry()", in: code))
        XCTAssertTrue(timer.contains("Windows.retryDelay(waiting: lastScan?.unsure ?? [])"))
        XCTAssertTrue(timer.contains("waiting.filter(Windows.canList)"))
        XCTAssertTrue(timer.contains("self.retryScan(ready)"))
        let scan = try XCTUnwrap(SourceText.block(after: "static func all(asking apps:", in: windows))
        XCTAssertTrue(scan.contains("guard let attempt = AXCall(listing: pid)"))
        XCTAssertTrue(scan.contains("attempt.markResponsive(pid)"))
        XCTAssertTrue(scan.contains("attempt.markUnresponsive(pid,"))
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
