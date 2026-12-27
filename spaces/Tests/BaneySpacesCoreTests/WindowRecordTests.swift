import XCTest
import WindowRecords
@testable import BaneySpacesCore

final class WindowRecordTests: XCTestCase {
    func testFailedReadKeepsTheModelAndReleasesWaitersUntilAnEmptyReadSucceeds() throws {
        let window = [kCGWindowNumber as String: 1, kCGWindowOwnerPID as String: 88, kCGWindowLayer as String: 0]
        var model = Workspaces(), scans = ScanRequests<Int>()
        model.sync(seen: [1, 2], alive: [1, 2])
        for sample: CFArray? in [nil, [window, [:]] as CFArray, [window, NSNull()] as CFArray, [] as CFArray] {
            scans.request(full: true, waiter: 1)
            scans.request(full: false, waiter: 2)
            let ticket = try XCTUnwrap(scans.start()).ticket
            var seen = [WindowID]()
            if WindowRecords.read(sample, desktop: true, visit: { id, _, _, _ in seen.append(id) }) {
                model.sync(seen: seen, alive: Set(seen))
            }
            XCTAssertEqual(scans.landed(ticket), [1, 2])
            XCTAssertEqual(scans.landed(ticket), [])
            XCTAssertEqual(model.windows(on: 1).sorted(), sample.map { CFArrayGetCount($0) == 0 } == true ? [] : [1, 2])
        }
    }

    func testFailedDesktopCannotPruneOrStrandASwitch() throws {
        let s = try SourceText.code("Sources/BaneySpaces/Spaces.swift")
        let launch = try XCTUnwrap(SourceText.block(after: "func start()", in: s))
        XCTAssertLessThan(try XCTUnwrap(launch.range(of: "guard refreshNow()")).lowerBound,
                          try XCTUnwrap(launch.range(of: "saved = SavedFrames()")).lowerBound)
        XCTAssertTrue(try XCTUnwrap(SourceText.block(after: "func suspend()", in: s)).contains("startupRetry?.cancel()"))
        let refresh = try XCTUnwrap(SourceText.block(after: "private func refresh(full: Bool, asking:", in: s))
        XCTAssertLessThan(try XCTUnwrap(refresh.range(of: "guard snap.complete")).lowerBound,
                          try XCTUnwrap(refresh.range(of: "prune(alive:")).lowerBound)
        let start = try XCTUnwrap(SourceText.block(after: "private func startScan()", in: s))
        XCTAssertTrue(start.contains("for run in scans.landed(ticket) { run() }"))
    }
}
