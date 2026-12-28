import Foundation
import XCTest

/// Run the app's actual parking, wake, pending focus and recheck callbacks without
/// loading AppKit or sending Accessibility messages to the user's desktop.
final class SteamCallbackTests: XCTestCase {
    func testSwitchCallbacks() throws {
        let code = try String(contentsOf: SourceText.root.appendingPathComponent("Sources/BaneySpaces/Spaces.swift"), encoding: .utf8)
        func part(_ start: String, _ end: String) throws -> String {
            try XCTUnwrap(SourceText.between(start, end, in: code))
        }
        let jobs = try part("    private func recheckParked(", "    /// Brings parked windows back")
            .replacingOccurrences(of: "DispatchQueue.main.asyncAfter(deadline: .now() + ParkRecheck.afterUnhide)", with: "later")
            .replacingOccurrences(of: "DispatchQueue.main.asyncAfter(deadline: .now() + ParkRecheck.afterPlainMove)", with: "later")
        let restore = try part("    private func restore(_ w:", "    /// Called when BaneySpaces stops")
        let focus = try part("    private var menuTarget:", "    private func followIfPending()") +
            "    private func followIfPending() " +
            XCTUnwrap(SourceText.block(after: "private func followIfPending()", in: code))
        let target = try part("        if raised, let target, direct.contains(target.pid)", "        clock.mark(.shown)")
        let wait = try part("        let waitForFocus = ", "        }\n        }\n    }")
        let plan = try part("        let heldAway = ", "        // One tiling keeps")
        let core = try ["Workspaces", "Scratchpad", "Pinned", "Geometry", "SavedFrames", "Layout", "ScanApps"]
            .map { try SourceText.code("Sources/BaneySpacesCore/\($0).swift") }.joined(separator: "\n")
        let source = #"""
        \#(core)

        import Foundation

        enum Catalog { static let steamHost = "com.valvesoftware.steam.helper" }
        let screen = CGRect(x: 0, y: 0, width: 1512, height: 982)
        let home = CGRect(x: 8, y: 40, width: 1496, height: 934)
        let away = CGRect(origin: Geometry.hidingSpot(screens: [screen]), size: home.size)
        struct Window {
            let id: WindowID
            let pid: Int32
            let appName = "Steam"
            func setOrigin(_ p: CGPoint) { fatalError() }
            var frame: CGRect? { WindowMoves.frames[id] }
            func place(_ frame: CGRect, currentSize: CGSize) {
                NSRunningApplication.order.append("restore")
                guard Windows.isResponsive(pid) else { return }
                if WindowMoves.ignore[id, default: 0] > 0 {
                    WindowMoves.ignore[id]! -= 1
                    return
                }
                WindowMoves.frames[id] = frame
            }
        }
        enum Windows {
            static var busy = Set<Int32>(), top: WindowID = 11
            static func isResponsive(_ p: Int32) -> Bool { !busy.contains(p) }
            static func screens() -> [CGRect] { [screen] }
            static func focusedPid() -> Int32 { 999 }
            static func stacking(of windows: [WindowID: Window]) -> [Window] { [windows[top]!] }
        }
        struct NSRunningApplication {
            static var hidden = Set<Int32>(), order = [String]()
            let processIdentifier: Int32
            var bundleIdentifier: String? { "com.valvesoftware.steam" }
            init?(processIdentifier: Int32) { self.processIdentifier = processIdentifier }
            var isHidden: Bool { Self.hidden.contains(processIdentifier) }
            func unhide() {
                Self.order.append("unhide")
                Self.hidden.remove(processIdentifier)
            }
        }
        struct NSWorkspace {
            static let shared = NSWorkspace()
            var frontmostApplication: NSRunningApplication? { NSRunningApplication(processIdentifier: 999) }
        }
        enum WindowMoves {
            struct Place {
                let bounds: CGRect
                let onScreen: Bool
            }
            static var frames: [WindowID: CGRect] = [:], counts: [WindowID: Int] = [:], ignore: [WindowID: Int] = [:]
            static func places(of ids: Set<WindowID>) -> [WindowID: Place] {
                frames.filter { ids.contains($0.key) }.mapValues { Place(bounds: $0, onScreen: true) }
            }
            static func move(_ windows: [Window], to p: CGPoint) {
                for w in windows {
                    counts[w.id, default: 0] += 1
                    if ignore[w.id, default: 0] > 0 {
                        ignore[w.id]! -= 1
                        continue
                    }
                    frames[w.id]?.origin = p
                }
            }
        }
        enum UnhideUndoesMoves { static func remember(_ p: Int32) { fatalError() } }
        enum Trace { static func log(_ m: String) { fatalError() } }
        struct Probe { var pids: Set<Int32> = [] }
        enum TilingProbe { static func switchOwners(_ a: [WindowID: Int32], probe: Set<Int32>) -> [WindowID: Int32] { a } }
        class Test {
            var saved = SavedFrames(), model = Workspaces(), generation = 0, active = true
            var windows: [WindowID: Window] = [11: Window(id: 11, pid: 101), 12: Window(id: 12, pid: 102)]
            var queued: [() -> Void] = []
            var switching = false, followPending = true, expectedFront: Int32? = 101, follows = 0, waits = 0
            var heldWindows = Set<WindowID>(), pendingLayout: [WindowID: SavedLayout.Entry] = [:]
            func later(_ f: @escaping () -> Void) { queued.append(f) }
            func flush() {
                let q = queued
                queued = []
                q.forEach { $0() }
            }
            func persist() {}
            func isMinimized(_ id: WindowID) -> Bool { false }
            func minimizedJustNow(_ id: WindowID) -> Bool { false }
            func cameBack(_ list: [Window], screens: [CGRect]) -> [Window] { [] }
            func hide(_ stubborn: [Window], why: String) { fatalError() }
            func followFocus() { follows += 1 }
            func waitUntil(timeout: Double, interval: Double, _ focused: () -> Bool, then: () -> Void) {
                waits += 1
                then()
            }
            func testFocus(wait: Bool, top: WindowID) {
                Windows.top = top
                followPending = true
                follows = 0
                waits = 0
                let gen = generation
                let raised = true
                let target = windows[11]
                let direct: Set<Int32> = [101]
                let frontPid: Int32 = 101
                let deferred: Set<Int32> = wait ? [33] : []
                let moveFocus = true
                let leavingParked: Int32? = nil
                let done = { [self] in followIfPending() }
                \#(target)
                \#(wait)
            }
            \#(restore)
            init(split: Bool = false, two: Bool = false, held: Bool = false) {
                if split {
                    windows[12] = Window(id: 12, pid: 101)
                    saved.frames[12] = home
                }
                model.sync(seen: held ? [12] : [11, 12], alive: [11, 12])
                if !two { model.assign(12, to: 2) }
                if held {
                    windows[11] = nil
                    heldWindows = [11]
                    pendingLayout[11] = SavedLayout.Entry(window: 11, pid: 101, workspace: 1)
                }
                WindowMoves.counts = [:]
                WindowMoves.ignore = [:]
                WindowMoves.frames = [11: home, 12: split ? away : home]
                Windows.busy = []
                NSRunningApplication.hidden = split ? [101] : []
                NSRunningApplication.order = []
            }
            var directAfterUnhide: DirectParking?, waitingDirect: DirectParking?
            func checkpointParking(_ homes: [WindowID: CGRect], gen: Int, then: @escaping (Bool) -> Void) { then(true) }
            func scheduleRetry() {
                later { [self] in
                    if let job = waitingDirect {
                        waitingDirect = nil
                        recheckDirect(job)
                    }
                }
            }
            func go(_ n: Int) {
                generation += 1
                let plan = model.switchTo(n)
                let direct: Set<Int32> = [101, 102]
                let parkedApps = direct
                let waiting = Set<Int32>()
                let probe: Probe? = nil
                \#(plan)
                let waking = how.showApps
                parkAlongside(how, screens: [screen], waking: waking) { blocked in
                    for p in waking.subtracting(blocked) {
                        if let app = NSRunningApplication(processIdentifier: p), app.isHidden { app.unhide() }
                    }
                }
                recheckParked([], spot: away.origin, screens: [screen], gen: generation)
            }

            \#(jobs)
            \#(focus)
        }
        var failed = 0
        func check(_ name: String, _ ok: Bool) {
            if !ok {
                print(name)
                failed += 1
            }
        }
        for busy in [true, false] {
            let t = Test()
            if busy { Windows.busy = [101] } else { WindowMoves.ignore[11] = 1 }
            t.go(2)
            check("initial job queued", t.queued.count == 1)
            Windows.busy = []
            t.flush()
            check("corrected", WindowMoves.frames[11] == away)
            WindowMoves.frames[11] = home
            t.flush()
            check(busy ? "recover then snapback" : "ignore then snapback", WindowMoves.frames[11] == away && t.saved.frames[11] == home)
            for _ in 0..<10 {
                WindowMoves.frames[11] = home
                t.flush()
            }
            check("bounded corrections", t.queued.isEmpty && WindowMoves.counts[11, default: 0] <= 4)
        }
        let stale = Test()
        Windows.busy = [101]
        stale.go(2)
        Windows.busy = []
        stale.flush()
        WindowMoves.frames[11] = home
        stale.go(1)
        stale.flush()
        check("new generation cancels snapback", WindowMoves.frames[11] == home)
        for miss in [false, true] {
            let s = Test(split: true)
            Windows.busy = [101]
            s.go(2)
            check("split waits", NSRunningApplication.hidden.contains(101))
            Windows.busy = []
            if miss { WindowMoves.ignore[12] = 1 }
            s.flush()
            if miss {
                check("failed restore stays hidden", NSRunningApplication.hidden.contains(101) && s.saved.frames[12] == home)
                s.flush()
            }
            check(
                "verify home before waking",
                WindowMoves.frames[12] == home && s.saved.frames[12] == nil
                    && NSRunningApplication.order.suffix(2) == ["restore", "unhide"] && WindowMoves.frames[11] == away)
        }
        let two = Test(two: true)
        Windows.busy = [102]
        WindowMoves.ignore = [11: 100, 12: 1]
        two.go(2)
        for _ in 0..<4 { two.flush() }
        Windows.busy = []
        for _ in 0..<4 { two.flush() }
        check(
            "per owner recovery",
            WindowMoves.frames[12] == away && WindowMoves.counts[11, default: 0] == 4 && WindowMoves.counts[12, default: 0] == 2
                && two.queued.isEmpty)
        let held = Test(held: true)
        Windows.busy = [101]
        held.go(2)
        held.flush()
        check("held still waiting", held.queued.count == 1)
        Windows.busy = []
        held.model.sync(seen: [11, 12], alive: [11, 12])
        held.model.assign(11, to: 1)
        held.windows[11] = Window(id: 11, pid: 101)
        held.pendingLayout[11] = nil
        held.heldWindows = []
        held.flush()
        check("unanswered then recovered", WindowMoves.frames[11] == away && held.saved.frames[11] == home)
        let f = Test()
        for wait in [true, false] {
            for top: WindowID in [11, 12] {
                f.testFocus(wait: wait, top: top)
                check(
                    "pending focus wait=\(wait) top=\(top)",
                    f.follows == (top == 11 ? 0 : 1) && f.waits == (wait && top != 11 ? 1 : 0) && !f.followPending)
            }
        }
        exit(failed == 0 ? 0 : 1)
        """#
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("steam-\(UUID().uuidString).swift")
        try source.write(to: url, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: url) }
        let swift = Process(), output = Pipe()
        swift.executableURL = URL(fileURLWithPath: "/usr/bin/swift")
        swift.arguments = [url.path]
        swift.standardOutput = output
        swift.standardError = output
        try swift.run()
        let log = output.fileHandleForReading.readDataToEndOfFile()
        swift.waitUntilExit()
        XCTAssertEqual(swift.terminationStatus, 0, String(decoding: log, as: UTF8.self))
    }
}
