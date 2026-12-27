import XCTest
import WindowRecords
@testable import BaneySpaces
import BaneySpacesCore

final class WindowRecordTests: XCTestCase {
    func testFailedReadKeepsTheModelAndReleasesWaitersUntilAnEmptyReadSucceeds() {
        let window: [String: Any] = [kCGWindowNumber as String: 1, kCGWindowOwnerPID as String: 88,
            kCGWindowLayer as String: 0, kCGWindowBounds as String: CGRect.zero.dictionaryRepresentation]
        var sample: CFArray?
        let spaces = Spaces(saved: SavedFrames()) { _ in WindowRecords.snapshot(sample, apps: [88]) }
        spaces.model.sync(seen: [1, 2], alive: [1, 2])
        var ran = [Int]()
        for bad: CFArray? in [nil, [window, [:]] as CFArray, [window, NSNull()] as CFArray] {
            ran = []
            // Pending refreshes coalesce while the background worker is inactive.
            sample = [window, window.merging([kCGWindowNumber as String: 2]) { _, n in n }] as CFArray
            spaces.whenFresh(full: true) { ran.append(1) }
            spaces.whenFresh(full: true) { ran.append(2) }
            XCTAssertEqual(ran, [])
            sample = bad
            XCTAssertNil(spaces.nextScan())
            XCTAssertNil(spaces.nextScan())
            spaces.whenFresh { ran.append(3) }
            XCTAssertEqual(ran, [1, 2, 3])
            XCTAssertEqual(spaces.model.windows(on: 1).sorted(), [1, 2])
        }
        sample = [] as CFArray
        spaces.refresh()
        XCTAssertEqual(spaces.model.windows(on: 1), [])
    }

    func testFailedDesktopCannotReplaceSavedFramesAtLaunch() throws {
        let s = try SourceText.code("Sources/BaneySpaces/Spaces.swift")
        let launch = try XCTUnwrap(SourceText.block(after: "func start()", in: s))
        XCTAssertLessThan(try XCTUnwrap(launch.range(of: "guard refreshNow()")).lowerBound,
                          try XCTUnwrap(launch.range(of: "saved = SavedFrames()")).lowerBound)
        XCTAssertTrue(try XCTUnwrap(SourceText.block(after: "func suspend()", in: s)).contains("startupRetry?.cancel()"))
    }
}
