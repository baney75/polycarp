import XCTest
@testable import BaneySpacesCore
#if BLOOD_LAUNCHER
@_implementationOnly import BloodLauncher
#endif

final class CoverageSweepTests: XCTestCase {
    private let target = CGRect(x: 0, y: 0, width: 2, height: 2)
    private let right = CGRect(x: 1, y: 0, width: 1, height: 2)

    private func check(_ walls: [CGRect], _ area: CGRect, _ expected: Bool, line: UInt = #line) {
        XCTAssertEqual(Geometry.covers(walls, area: area), expected, line: line)
        let fallback = Geometry.coverage(walls, area: area) { edges in
            #if BLOOD_LAUNCHER
            XCTAssertEqual(Geometry.bloodCoverage(edges), expected, line: line)
            #endif
            return nil
        }
        XCTAssertEqual(fallback, expected, line: line)
    }

    func testTouchingWallsAndUnrepresentableMidpoint() {
        let almost = CGRect(x: 0, y: 0, width: CGFloat(1).nextDown, height: 2)
        XCTAssertEqual((almost.maxX + right.minX) / 2, right.minX)
        check([almost, right], target, false)
        check([right, almost.offsetBy(dx: 0, dy: -1), target], target, true)
        check([right, right.offsetBy(dx: -1, dy: 0)], target, true)
        check([CGRect(x: -1, y: -3, width: 2, height: 4),
               CGRect(x: 0, y: 1, width: 1.5, height: 1), right], target, true)
        let frame = [CGRect(x: 0, y: 0, width: 2, height: 0.75),
                     CGRect(x: 0, y: 1, width: 2, height: 1),
                     CGRect(x: 0, y: 0, width: 0.5, height: 2), right]
        check(frame, target, false)
        check(frame + [CGRect(x: 0.5, y: 0.75, width: 0.5, height: 0.25)], target, true)
    }

    func testInvalidAndEmptyGeometry() {
        check([], .zero, true)
        check([], .null, true)
        check([], target, false)
        check([right.offsetBy(dx: 1, dy: 0)], target, false)
        let collapsed = CGRect(x: 1, y: 0, width: CGFloat.ulpOfOne / 4, height: 2)
        let invalid = CGRect(x: CGFloat.nan, y: 0, width: 2, height: 2)
        for bad in [collapsed, invalid, CGRect.infinite] {
            check([target], bad, false)
            check([right, bad], target, false)
            check([bad, target], target, true)
        }
    }

    func testNativeAnswerIsUsedAndUnavailableAnswerFallsBack() {
        XCTAssertTrue(Geometry.coverage([right], area: target) { _ in true })
        XCTAssertFalse(Geometry.coverage([right], area: target) { _ in nil })
    }

    #if BLOOD_LAUNCHER
    func testMalformedNativeSlicesAreRejectedWithoutTrapping() {
        let packed: [Double] = [0, 0, 2, 2, 0, 0, 1, 2, 1, 0, 2, 2]
        packed.withUnsafeBufferPointer { r in
            for n in 0..<packed.count where n < 4 || n % 4 != 0 {
                XCTAssertEqual(polycarp_covers(r.baseAddress, n), -1)
                XCTAssertEqual(blood_last_trap_code(), 0)
            }
        }
        XCTAssertEqual(Geometry.bloodCoverage(Array(packed.prefix(4))), false)
        XCTAssertEqual(Geometry.bloodCoverage(packed), true)
    }
    #endif

    func testSeededHalfPointMosaicsAgainstEveryCell() {
        var seed: UInt64 = 231
        func draw(_ limit: Int) -> Int {
            seed = seed &* 6364136223846793005 &+ 1
            return Int(seed >> 32) % limit
        }
        let area = CGRect(x: -2, y: -2, width: 4, height: 4)
        var covered = 0
        for _ in 0..<2000 {
            let walls = (0..<draw(24)).map { _ in
                CGRect(x: CGFloat(draw(14) - 8) / 2, y: CGFloat(draw(14) - 8) / 2,
                       width: CGFloat(draw(12) + 1) / 2, height: CGFloat(draw(12) + 1) / 2)
            }
            // All edges are multiples of 0.5, so these 64 interior points are exhaustive.
            let expected = (0..<64).allSatisfy { cell in
                let point = CGPoint(x: CGFloat(cell % 8) / 2 - 1.75, y: CGFloat(cell / 8) / 2 - 1.75)
                return walls.contains { $0.contains(point) }
            }
            if expected { covered += 1 }
            check(walls, area, expected)
            check(walls.reversed(), area, expected)
        }
        XCTAssertGreaterThan(covered, 50)
        XCTAssertLessThan(covered, 1950)
    }
}
