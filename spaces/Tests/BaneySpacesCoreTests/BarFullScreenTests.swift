import CoreGraphics
import XCTest
@testable import BaneySpacesCore

/// Full-screen hiding rules for the macOS top bar (`BarFullScreen`, `spec/bar.md`).
final class BarFullScreenTests: XCTestCase {
    private let laptop = CGRect(x: 0, y: 0, width: 1512, height: 982)
    private let external = CGRect(x: 1512, y: 0, width: 1920, height: 1080)
    private let selfPID: Int32 = 4242

    private var displays: [BarFullScreen.Display] {
        [
            BarFullScreen.Display(id: 1, key: "LAPTOP-UUID", frame: laptop),
            BarFullScreen.Display(id: 2, key: "EXTERNAL-UUID", frame: external),
        ]
    }

    private func win(_ frame: CGRect, layer: Int = 0, pid: Int32 = 100, owner: String = "Game",
                     bundleID: String? = nil, alpha: Double = 1, ignoresEvents: Bool = false, id: UInt32 = 10) -> BarFullScreen.Window {
        BarFullScreen.Window(id: id, pid: pid, owner: owner, bundleID: bundleID, frame: frame,
                             layer: layer, alpha: alpha, ignoresEvents: ignoresEvents)
    }

    func testNativeFullScreenSpaceHidesOnlyThatDisplay() {
        let raw: [[String: Any]] = [
            ["Display Identifier": "LAPTOP-UUID", "Current Space": ["type": 4, "id64": 263]],
            ["Display Identifier": "EXTERNAL-UUID", "Current Space": ["type": 0, "id64": 1]],
        ]
        let spaces = BarFullScreen.parseSpaces(raw)
        XCTAssertTrue(spaces.has("LAPTOP-UUID"))
        XCTAssertFalse(spaces.has("EXTERNAL-UUID"))

        // Even though a notched MacBook puts a full-screen YouTube video below the notch (y = 33..982),
        // the full-screen Space hides that display's bar while leaving the external monitor's bar up.
        let youtubeBelowNotch = win(CGRect(x: 0, y: 33, width: 1512, height: 949), owner: "Helium")
        let hidden = BarFullScreen.hiddenDisplays(displays, spaces: spaces, windows: [youtubeBelowNotch], selfPID: selfPID)
        XCTAssertEqual(hidden, [1])
    }

    func testMainFullScreenSpaceHidesAllDisplaysWhenSeparateSpacesIsOff() {
        let raw: [[String: Any]] = [
            ["Display Identifier": "Main", "Current Space": ["type": 4, "id64": 99]],
        ]
        let spaces = BarFullScreen.parseSpaces(raw)
        XCTAssertTrue(spaces.allDisplays)
        let hidden = BarFullScreen.hiddenDisplays(displays, spaces: spaces, windows: [], selfPID: selfPID)
        XCTAssertEqual(hidden, [1, 2])
    }

    func testDesktopSpacesAndEmptySpaceListDoNotHideByThemselves() {
        let desktop: [[String: Any]] = [
            ["Display Identifier": "LAPTOP-UUID", "Current Space": ["type": 0]],
            ["Display Identifier": "EXTERNAL-UUID", "Current Space": ["type": 0]],
        ]
        XCTAssertEqual(BarFullScreen.parseSpaces(desktop), BarFullScreen.SpacesState())
        XCTAssertEqual(BarFullScreen.parseSpaces([]), BarFullScreen.SpacesState())
    }

    func testBorderlessFullScreenWindowHidesOnlyItsOwnDisplay() {
        let editor = win(CGRect(x: 100, y: 100, width: 800, height: 600), owner: "Code")
        let game1 = win(laptop, owner: "Minecraft")
        let game2 = win(external, owner: "VLC")

        XCTAssertEqual(BarFullScreen.hiddenDisplays(displays, spaces: .init(), windows: [game1, editor], selfPID: selfPID), [1])
        XCTAssertEqual(BarFullScreen.hiddenDisplays(displays, spaces: .init(), windows: [game2, game1, editor], selfPID: selfPID), [1, 2])
        XCTAssertEqual(BarFullScreen.hiddenDisplays(displays, spaces: .init(), windows: [game2, editor], selfPID: selfPID), [2])
        XCTAssertEqual(BarFullScreen.hiddenDisplays(displays, spaces: .init(), windows: [editor], selfPID: selfPID), [])
    }

    func testWindowsBelowNotchOrBelowBarKeepTheBarVisible() {
        // A Polycarp-filled or tiled window on a notched MacBook sits below the 32 pt notch.
        let filledLaptop = win(CGRect(x: 0, y: 32, width: 1512, height: 950), owner: "Helium")
        // A tiled window on a non-notched external display sits below the 26 pt bar.
        let tiledExternal = win(CGRect(x: 1512, y: 26, width: 1920, height: 1054), owner: "Ghostty")
        let hidden = BarFullScreen.hiddenDisplays(displays, spaces: .init(), windows: [filledLaptop, tiledExternal], selfPID: selfPID)
        XCTAssertEqual(hidden, [])
    }

    func testFloatingPictureInPictureDoesNotBringTheBarBackOverFullScreen() {
        let pip = win(CGRect(x: 1100, y: 700, width: 380, height: 220), layer: 3, owner: "Helium")
        let note = win(CGRect(x: 40, y: 60, width: 260, height: 180), layer: 3, owner: "Notes")
        let video = win(laptop, layer: 0, owner: "mpv")

        XCTAssertTrue(BarFullScreen.fullScreenOn(display: laptop, windows: [pip, video], selfPID: selfPID))
        XCTAssertTrue(BarFullScreen.fullScreenOn(display: laptop, windows: [pip, note, video], selfPID: selfPID))
        // A normal (layer 0) window brought in front of the video DOES bring the bar back.
        let normal = win(CGRect(x: 1100, y: 700, width: 380, height: 220), layer: 0, owner: "Finder")
        XCTAssertFalse(BarFullScreen.fullScreenOn(display: laptop, windows: [normal, video], selfPID: selfPID))
        // A full-screen presentation or game above normal layer (e.g. Keynote / shield level) still hides the bar.
        let keynote = win(laptop, layer: 24, owner: "Keynote")
        XCTAssertTrue(BarFullScreen.fullScreenOn(display: laptop, windows: [keynote], selfPID: selfPID))
    }

    func testSystemInvisibleClickThroughAndPolycarpOverlaysAreIgnored() {
        let menuBar = win(CGRect(x: 0, y: 0, width: 1512, height: 33), layer: 25, owner: "MenuBarAgent")
        let backdrop = win(laptop, layer: -2147483622, owner: "WindowManager")
        let invisible = win(laptop, layer: 0, owner: "Helium", alpha: 0)
        let recorder = win(laptop, layer: 3, owner: "ScreenRecorder", alpha: 1, ignoresEvents: true)
        let polycarpLauncher = win(CGRect(x: 400, y: 200, width: 680, height: 420), layer: 3, pid: selfPID, owner: "Polycarp")
        let polycarpIdleCover = win(laptop, layer: 1000, pid: selfPID, owner: "Polycarp")
        let editor = win(CGRect(x: 50, y: 50, width: 800, height: 600), layer: 0, owner: "Ghostty")

        // None of those overlays should hide the bar on a normal desktop.
        XCTAssertFalse(BarFullScreen.fullScreenOn(
            display: laptop,
            windows: [polycarpIdleCover, menuBar, recorder, invisible, editor, backdrop],
            selfPID: selfPID
        ))

        // Polycarp's launcher floating over a borderless full-screen game must not bring the bar back behind it.
        let game = win(laptop, layer: 0, owner: "Roblox")
        XCTAssertTrue(BarFullScreen.fullScreenOn(
            display: laptop,
            windows: [menuBar, polycarpLauncher, recorder, invisible, game],
            selfPID: selfPID
        ))

        // Polycarp's own built-in Player window (layer 0) filled to screen.frame DOES hide the bar.
        let player = win(laptop, layer: 0, pid: selfPID, owner: "Polycarp")
        XCTAssertTrue(BarFullScreen.fullScreenOn(display: laptop, windows: [player, editor], selfPID: selfPID))
    }

    func testNotificationCenterAndControlCenterDoNotHideBar() {
        // macOS reports spaced kCGWindowOwnerName values ("Notification Center", "Control Center")
        // for full-display overlay windows that appear during notification banners.
        let bannerBackdrop = win(laptop, layer: 21, owner: "Notification Center")
        let controlCenter = win(laptop, layer: 101, owner: "Control Center")
        let editor = win(CGRect(x: 8, y: 40, width: 1496, height: 934), layer: 0, owner: "T3 Code (Nightly)")

        XCTAssertFalse(BarFullScreen.fullScreenOn(
            display: laptop,
            windows: [bannerBackdrop, editor],
            selfPID: selfPID
        ))
        XCTAssertFalse(BarFullScreen.fullScreenOn(
            display: laptop,
            windows: [controlCenter, editor],
            selfPID: selfPID
        ))

        // Localized owner names still match via system bundle ID and neither hide the bar on desktop
        // nor cancel a real full-screen video underneath.
        let localizedBanner = win(laptop, layer: 21, owner: "Mitteilungszentrale",
                                  bundleID: "com.apple.notificationcenterui")
        let video = win(laptop, layer: 0, owner: "mpv")
        XCTAssertFalse(BarFullScreen.fullScreenOn(
            display: laptop,
            windows: [localizedBanner, editor],
            selfPID: selfPID
        ))
        XCTAssertTrue(BarFullScreen.fullScreenOn(
            display: laptop,
            windows: [localizedBanner, video],
            selfPID: selfPID
        ))
    }

    func testWindowOnAdjacentDisplayTouchingEdgeDoesNotCancelFullScreen() {
        let onExternal = win(CGRect(x: 1512, y: 0, width: 600, height: 500), owner: "Finder")
        let gameOnLaptop = win(laptop, owner: "Game")
        XCTAssertTrue(BarFullScreen.fullScreenOn(display: laptop, windows: [onExternal, gameOnLaptop], selfPID: selfPID))
    }

    func testResolveOnlyWindowsThatCanStillDecideADisplay() {
        let all = laptop.union(external)
        let front = [
            win(all, layer: 21, owner: "Notification Center", id: 1),
            win(laptop.insetBy(dx: 30, dy: 30), layer: 3, id: 2),
            win(all, layer: 21, owner: "Mitteilungszentrale", id: 3),
            win(all, id: 4), // click-through
            win(laptop.insetBy(dx: 40, dy: 40), id: 5), win(laptop, id: 6), win(external, id: 7),
        ]
        let records = front + Array(repeating: win(all), count: 600)
        var decoded = 0, identities = [UInt32](), tags = [UInt32]()
        let windows = records.lazy.map { w in decoded += 1; return w }
        let hidden = BarFullScreen.hiddenDisplays(displays, spaces: .init(), windows: windows, selfPID: selfPID) { w in
            identities.append(w.id)
            if w.id == 3 { return false }
            tags.append(w.id)
            return w.id != 4
        }
        XCTAssertEqual(hidden, [2])
        XCTAssertEqual(decoded, front.count)
        XCTAssertEqual(identities, [3, 4, 5, 7])
        XCTAssertEqual(tags, [4, 5, 7])
        decoded = 0
        let native = BarFullScreen.SpacesState(allDisplays: true)
        XCTAssertEqual(BarFullScreen.hiddenDisplays(displays, spaces: native, windows: windows, selfPID: selfPID), [1, 2])
        XCTAssertTrue(BarFullScreen.hiddenDisplays([], spaces: .init(), windows: windows, selfPID: selfPID).isEmpty)
        XCTAssertEqual(decoded, 0)
    }

    func testOnePassMatchesIndependentScansInDifferentOrders() {
        let both = laptop.union(external)
        let frames = [laptop, external, both, external.insetBy(dx: 30, dy: 30), CGRect.zero,
                      CGRect(x: 1460, y: 30, width: 200, height: 300)]
        var state: UInt64 = 117
        func draw(_ n: Int) -> Int {
            state = state &* 6364136223846793005 &+ 1
            return Int(state >> 32) % n
        }
        for _ in 0..<256 {
            let spaces = BarFullScreen.SpacesState(displays: draw(5) == 0 ? ["EXTERNAL-UUID"] : [])
            var records = [BarFullScreen.Window]()
            for i in 0..<draw(40) {
                records.append(win(frames[draw(frames.count)], layer: draw(3), pid: draw(8) == 0 ? selfPID : 100,
                                   bundleID: draw(5) == 0 ? "com.apple.notificationcenterui" : nil,
                                   alpha: draw(6) == 0 ? 0 : 1, ignoresEvents: draw(5) == 0, id: UInt32(i)))
            }
            let expected = displays.filter { d in
                spaces.has(d.key) || BarFullScreen.fullScreenOn(display: d.frame, windows: records, selfPID: selfPID, ignoredIDs: [3])
            }
            XCTAssertEqual(BarFullScreen.hiddenDisplays(displays, spaces: spaces, windows: records,
                                                       selfPID: selfPID, ignoredIDs: [3]), Set(expected.map(\.id)))
        }
    }

    func testApplicationBurstReadsCurrentDisplaysOnceWithoutDelayingSpaceChanges() throws {
        var queued: [() -> Void] = []
        let refresh = BarFullScreen.AppChanges { queued.append($0) }
        var displays = [1]
        var reads: [[Int]] = []
        func sync() { reads.append(displays) }

        for _ in 0..<5 { refresh.request(sync) }
        XCTAssertTrue(reads.isEmpty)
        XCTAssertEqual(queued.count, 1)
        sync() // The Space observer still runs directly.
        XCTAssertEqual(reads, [[1]])
        displays = [2, 3]
        try XCTUnwrap(queued.first)()
        queued.removeFirst()
        XCTAssertEqual(reads, [[1], [2, 3]])

        refresh.request {
            sync()
            refresh.request(sync)
        }
        XCTAssertEqual(queued.count, 1)
        try XCTUnwrap(queued.first)()
        queued.removeFirst()
        displays = [3]
        XCTAssertEqual(queued.count, 1)
        try XCTUnwrap(queued.first)()
        queued.removeFirst()
        XCTAssertEqual(reads, [[1], [2, 3], [2, 3], [3]])
        XCTAssertTrue(queued.isEmpty)
    }

    func testQueuedRefreshDoesNotKeepItsOwnerAlive() {
        var queued: [() -> Void] = []
        var refresh: BarFullScreen.AppChanges? = .init { queued.append($0) }
        weak var owner = refresh
        refresh?.request { XCTFail("released refresh ran") }
        refresh = nil
        XCTAssertNil(owner)
        queued.first?()
    }

    func testTopBarAndTilingWiringPreserveReservedFramesAndSyncOnSpaceChange() throws {
        let topBar = try Repo.text("Sources/BaneySpaces/TopBar.swift")
        XCTAssertTrue(topBar.contains("static private(set) var reservedFrames: [CGRect] = []"))
        XCTAssertTrue(topBar.contains("appChanges = BarFullScreen.AppChanges { work in DispatchQueue.main.async { work() } }"),
                      "Inline execution would scan on every notification before the burst drains")
        let apps = try XCTUnwrap(topBar.range(of: "for name in [NSWorkspace.didActivateApplicationNotification"))
        let fill = try XCTUnwrap(topBar.range(of: "center.addObserver(forName: Player.fillDidChange"))
        let observers = topBar[apps.lowerBound..<fill.lowerBound]
        for event in ["Activate", "Deactivate", "Hide", "Unhide", "Terminate"] {
            XCTAssertTrue(observers.contains("NSWorkspace.did" + event + "ApplicationNotification"))
        }
        XCTAssertTrue(observers.contains("appChanges.request { [weak self] in self?.syncFullScreen() }"))
        XCTAssertTrue(topBar[..<apps.lowerBound].contains("self.syncFullScreen()"))
        XCTAssertTrue(topBar[fill.upperBound...].prefix(140).contains("self?.syncFullScreen()"))
        XCTAssertTrue(topBar.contains("BarFullScreen.hiddenDisplays"))
        XCTAssertTrue(topBar.contains("DockSpaces.fullScreenDisplays()"))
        XCTAssertTrue(topBar.contains("candidate.bundleID ="))

        let tiling = try Repo.text("Sources/BaneySpaces/Tiling.swift")
        XCTAssertTrue(tiling.contains("TilingRead.reach(of: TopBar.reservedFrames, into: screen.frame)"),
                      "tiling keeps the bar's reserved height while the bar hides for full screen")
    }
}
