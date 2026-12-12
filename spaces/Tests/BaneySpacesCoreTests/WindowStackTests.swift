@testable import BaneySpacesCore
import CoreGraphics
import XCTest

final class WindowStackTests: XCTestCase {
    private func row(_ id: WindowID, layer: Int = 0) -> NSDictionary {
        [kCGWindowLayer: layer, kCGWindowNumber: id, kCGWindowOwnerPID: 999] as NSDictionary
    }

    /// Count the reads of the original array, including any made while bridging it.
    private final class Sample: NSArray {
        var entries = [Any]()
        var visits = [Int]()
        override var count: Int { entries.count }
        override func object(at index: Int) -> Any {
            visits.append(index)
            return entries[index]
        }
    }

    func testFrontReadsOnlyThroughTheFirstPreferredWindowAndNeverRescans() {
        let sample = Sample()
        sample.entries = [NSNull(), [kCGWindowLayer: 0], [kCGWindowNumber: 1], [kCGWindowLayer: 0, kCGWindowNumber: "1"],
                          row(1, layer: 3), row(666), row(2), row(1), row(3)]
        let prefix = Array(sample.entries.indices)
        sample.entries += Array(repeating: row(4), count: 600)
        let owners: [WindowID: pid_t] = [1: 7, 2: 8, 3: 7, 4: 7]
        let stack = WindowStack(sample as CFArray)
        XCTAssertTrue(sample.visits.isEmpty)
        XCTAssertEqual(stack.front(pid: 7, owner: { owners[$0] }, preferring: { $0 != 1 }), 3)
        XCTAssertEqual(sample.visits, prefix)
        sample.visits = []
        XCTAssertEqual(stack.front(pid: 7, owner: { owners[$0] }, preferring: { _ in false }), 1)
        XCTAssertEqual(sample.visits, Array(sample.entries.indices))
        sample.visits = []
        XCTAssertNil(stack.front(pid: 999, owner: { owners[$0] }, preferring: { _ in true }))
        XCTAssertEqual(sample.visits, Array(sample.entries.indices))
        XCTAssertNil(WindowStack(nil).front(pid: 7, owner: { owners[$0] }, preferring: { _ in true }))
    }

    func testFrontAndFullOrderMatchTheOldStackForDifferentOwnersAndParkedSets() {
        var state: UInt64 = 71
        func draw(_ n: Int) -> Int {
            state = state &* 6364136223846793005 &+ 1
            return Int(state >> 32) % n
        }
        for _ in 0..<256 {
            var owners = [WindowID: pid_t](), parked = Set<WindowID>(), rows = [NSDictionary]()
            for id in 1..<33 as Range<WindowID> {
                if draw(5) != 0 { owners[id] = pid_t(draw(3)) }
                if draw(2) == 0 { parked.insert(id) }
            }
            for _ in 0..<draw(60) { rows.append(row(WindowID(1 + draw(32)), layer: draw(3))) }
            let sample = rows as CFArray
            let old = (sample as? [[String: Any]] ?? []).compactMap { info -> WindowID? in
                guard (info[kCGWindowLayer as String] as? NSNumber)?.intValue == 0,
                      let id = (info[kCGWindowNumber as String] as? NSNumber)?.uint32Value, owners[id] != nil else { return nil }
                return id
            }
            let stack = WindowStack(sample)
            XCTAssertEqual(stack.filter { owners[$0] != nil }, old)
            let pid = pid_t(draw(3))
            let mine = old.filter { owners[$0] == pid }
            let first = mine.first { !parked.contains($0) } ?? mine.first
            XCTAssertEqual(stack.front(pid: pid, owner: { owners[$0] }, preferring: { !parked.contains($0) }), first)
        }
    }
}
