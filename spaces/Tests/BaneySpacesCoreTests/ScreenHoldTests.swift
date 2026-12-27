import BaneySpacesCore
import Foundation
import XCTest

/// A held screen looks like a frozen Mac, so every way through a switch must let go. Unit tests can't see the screen; the measure of the
/// hold itself is `scripts/switch-frames-probe.py`.
final class ScreenHoldTests: XCTestCase {
    private func spaces() throws -> String { try SourceText.code("Sources/BaneySpaces/Spaces.swift") }

    func testAHoldHasAShortLimitRunOffTheMainThread() throws {
        XCTAssertLessThanOrEqual(ScreenHoldPolicy.longest, 0.15, "any longer reads as a freeze")
        let hold = try SourceText.code("Sources/BaneySpaces/ScreenHold.swift")
        XCTAssertTrue(hold.contains("watchdog.asyncAfter(deadline: .now() + ScreenHoldPolicy.longest)"))
        XCTAssertFalse(hold.contains("DispatchQueue.main"), "the main thread may be what's stuck")
    }

    func testASwitchThatStopsEarlyLetsGo() throws {
        let code = try spaces()
        let apply = try XCTUnwrap(SourceText.block(after: "private func apply(_ plan: SwitchPlan", in: code))
        XCTAssertTrue(apply.contains("ScreenHold.begin()"))
        let stale = "guard gen == generation, active else { return ScreenHold.end() }"
        let checkpoint = try XCTUnwrap(SourceText.between("parkAlongside(how,", "clock.mark(.alongside)", in: apply))
        let focus = try XCTUnwrap(SourceText.between("let done = {", "clock.mark(.focused)", in: apply))
        XCTAssertTrue(checkpoint.contains(stale), "the switch stopped while recording the home frame")
        XCTAssertTrue(focus.contains(stale), "the switch stopped during focus handoff")
        let normal = try XCTUnwrap(SourceText.between("clock.mark(.done)", "clock.mark(.parked)", in: apply))
        XCTAssertTrue(normal.contains("ScreenHold.end()"))
        XCTAssertEqual(apply.components(separatedBy: "ScreenHold.end()").count - 1, 3)
        XCTAssertLessThan(try XCTUnwrap(apply.range(of: "clock.mark(.done)")).lowerBound, try XCTUnwrap(apply.range(of: "clock.mark(.parked)")).lowerBound)
    }
}
