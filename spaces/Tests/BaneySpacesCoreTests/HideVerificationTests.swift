import XCTest
@testable import BaneySpacesCore

final class HideVerificationTests: XCTestCase {
    private let screens = [CGRect(x: 0, y: 0, width: 1512, height: 982)]
    private let home = CGRect(x: 8, y: 40, width: 1496, height: 934)
    private var check = HideVerification()
    private var model = Workspaces()
    private var owner: [WindowID: Int32] = [11: 101, 12: 102]
    private var candidates: [WindowID: Int32] = [:]

    override func setUp() {
        super.setUp()
        model.sync(seen: [11, 12], alive: [11, 12])
        model.assign(11, to: 3)
        model.assign(12, to: 2)
        _ = model.switchTo(2)
        _ = model.switchTo(3)
        let plan = model.switchTo(2)
        let how = Concealment(plan: plan, owner: owner, neverHidden: [102])
        XCTAssertEqual(how.hideApps, [101])
        how.hideApps.forEach { check.request($0) }
        candidates = check.candidates(plan.hide) { owner[$0] }
    }

    private func leaks(front: Int32? = 102, visible: Bool = true, serverPID: Int32? = 101,
                       frame: CGRect? = nil, hidden: Set<Int32> = [101]) -> [WindowID: CGRect] {
        check.leaks(candidates, model: model, hidden: hidden, front: front, screens: screens,
                    owner: { owner[$0] }) { _ in (serverPID, frame ?? home, visible) }
    }

    func testAReportedHideCanRemainVisibleOrRedrawBeforeTheCheck() {
        XCTAssertEqual(candidates, [11: 101])
        XCTAssertEqual(leaks(), [11: home])
        XCTAssertTrue(leaks(visible: false).isEmpty)
        XCTAssertEqual(leaks(), [11: home])
        XCTAssertTrue(leaks(frame: CGRect(origin: Geometry.hidingSpot(screens: screens), size: home.size)).isEmpty)
        XCTAssertTrue(leaks(frame: .zero).isEmpty)
    }

    func testActivationDuringTheWriteWinsEvenAfterFocusMovedAgain() {
        XCTAssertTrue(leaks(front: 101).isEmpty)
        XCTAssertTrue(leaks(front: nil).isEmpty)
        XCTAssertEqual(leaks(), [11: home])
        check.cancel(101)
        XCTAssertTrue(leaks().isEmpty)
        check.request(101)
        XCTAssertTrue(check.candidates([11]) { owner[$0] }.isEmpty)
    }

    func testSplitOwnersMissingOwnersAndReversalsStayPut() {
        XCTAssertTrue(leaks(serverPID: nil).isEmpty)
        XCTAssertTrue(leaks(serverPID: 999).isEmpty)
        XCTAssertTrue(leaks(hidden: []).isEmpty)
        owner[12] = 101
        XCTAssertTrue(leaks().isEmpty)
        owner[12] = 102
        owner[11] = 999
        XCTAssertTrue(leaks().isEmpty)
        owner[11] = 101
        _ = model.switchTo(3)
        XCTAssertTrue(leaks().isEmpty)
    }

    func testAWindowNeverSentToHideCannotBeMoved() {
        let fresh = HideVerification()
        XCTAssertTrue(fresh.candidates([11]) { owner[$0] }.isEmpty)
        XCTAssertTrue(fresh.leaks(candidates, model: model, hidden: [101], front: 102, screens: screens,
                                  owner: { owner[$0] }) { _ in (101, self.home, true) }.isEmpty)
    }

    func testFallbackAndHiddenRestorationAreWiredToFreshVisibility() throws {
        let source = try SourceText.code("Sources/BaneySpaces/Spaces.swift")
        let apply = try XCTUnwrap(SourceText.block(after: "private func apply(", in: source))
        XCTAssertTrue(apply.contains("verifyHidden(plan.hide, gen: gen)"))
        let activation = try XCTUnwrap(SourceText.block(after: "func appActivated(", in: source))
        XCTAssertTrue(activation.contains("hiddenCheck.cancel(pid)"))
        let verify = try XCTUnwrap(SourceText.block(after: "private func verifyHidden(", in: source))
        XCTAssertTrue(verify.contains("guard active, gen == generation") && verify.contains("let fresh = leaks()"))
        XCTAssertLessThan(try XCTUnwrap(verify.range(of: "guard !visible.isEmpty")).lowerBound,
                          try XCTUnwrap(verify.range(of: "checkpointParking(")).lowerBound)
        XCTAssertLessThan(try XCTUnwrap(verify.range(of: "guard durable, active, gen == generation")).lowerBound,
                          try XCTUnwrap(verify.range(of: "WindowMoves.move(")).lowerBound)
        let hide = try XCTUnwrap(SourceText.block(after: "private func conceal(", in: source))
        XCTAssertTrue(hide.contains("hiddenCheck.request(pid)") && hide.contains("Windows.allOffscreen(Set(stillHiddenTargets.map"))
    }
}
