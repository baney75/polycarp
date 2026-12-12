import XCTest
@testable import BaneySpacesCore

/// R-T2. A standard modal is still tracked by Spaces for attention, even when it can resize.
/// These boundaries sit in the Mac target, outside the core test bundle.
final class TemporaryWindowTests: XCTestCase {
    func testScanKeepsModalForAttentionButDoesNotAskItToResize() throws {
        let src = try SourceText.code("Sources/BaneySpaces/Windows.swift")
        let scan = try XCTUnwrap(SourceText.block(after: "static func all(asking apps:", in: src))
        let standard = try XCTUnwrap(SourceText.block(after: "if subrole == kAXStandardWindowSubrole", in: scan))
        let track = try XCTUnwrap(standard.range(of: "temporaryForTiling: modal"))
        let modal = try XCTUnwrap(standard.range(of: "if modal == true"))
        let ask = try XCTUnwrap(standard.range(of: "AXUIElementIsAttributeSettable("))
        XCTAssertLessThan(track.lowerBound, modal.lowerBound)
        XCTAssertLessThan(modal.lowerBound, ask.lowerBound)
        let wait = try XCTUnwrap(SourceText.block(after: "if modal == true", in: standard))
        XCTAssertTrue(wait.contains("asks.append(") && wait.contains("continue"))
    }

    func testIncompleteScanRetainsTheExclusionOnlyOnALiveHandleFromTheSameApp() throws {
        let src = try SourceText.code("Sources/BaneySpaces/Spaces.swift")
        let scan = try XCTUnwrap(SourceText.block(after: "private func applyScan(", in: src))
        XCTAssertTrue(scan.contains("windows.filter { alive.contains($0.key) }"))
        XCTAssertTrue(scan.contains("w.temporaryForTiling == nil, let old = next[w.id], old.pid == w.pid"))
        XCTAssertTrue(scan.contains("w.temporaryForTiling = old.temporaryForTiling"))
        XCTAssertTrue(scan.contains("answer.notWindows where next[id]?.pid == pid"))
        XCTAssertTrue(scan.contains("next[id]?.temporaryForTiling = true"))
    }

    func testTemporaryWindowsCannotReachFrameReadsOrTheAnswerCache() throws {
        let src = try SourceText.code("Sources/BaneySpaces/TilingView.swift")
        let view = try XCTUnwrap(SourceText.block(after: "func tilingView(", in: src))
        let skip = try XCTUnwrap(view.range(of: "w.temporaryForTiling != true else { continue }"))
        for action in ["mine[id] = w", "inSight.insert(id)", "WindowMoves.places(of: inSight)"] {
            XCTAssertGreaterThan(try XCTUnwrap(view.range(of: action)).lowerBound, skip.lowerBound)
        }
        let kept = try XCTUnwrap(view.range(of: "guard let w = mine[id] else { continue }"))
        XCTAssertLessThan(kept.lowerBound, try XCTUnwrap(view.range(of: "scannedTiling[id]")).lowerBound)
        XCTAssertLessThan(kept.lowerBound, try XCTUnwrap(view.range(of: "facts.append(f)")).lowerBound)
    }
}
