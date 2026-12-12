import XCTest
import BaneySpacesCore

final class LauncherReturnTests: XCTestCase {
    private func row(_ id: String, title: String = "Notes") -> LauncherTarget {
        LauncherTarget(id: id, section: "Test", title: title, subtitle: "", badge: "", workspaces: [], state: .idle)
    }

    private final class Search {
        let state = LauncherReturn()
        var timers: [LauncherReturn.Ticket] = []
        var actions: [String] = []
        var current = "initial"
        var hasAlternate = true

        func press(_ row: LauncherTarget?, reveal: Bool = false, wait: Bool = true) {
            state.press(wait: wait, target: row, reveal: reveal, schedule: { timers.append($0) }, perform: run)
        }

        func finish(_ rows: [LauncherTarget], timer: Int? = nil, selected: Int = 0) {
            state.finish(from: rows, selected: selected, timeout: timer.map { timers[$0] }, perform: run)
        }

        func run(_ reveal: Bool) {
            actions.append(reveal && hasAlternate ? "show " + current : current)
        }
    }

    func testSecondPressChoosesTheNewTargetAndKeepsTheDeadline() {
        let web = row("web"), file = row("file")
        for timedOut in [false, true] {
            for keepFile in [false, true] {
                let search = Search()
                search.press(web)
                search.press(file, reveal: true)
                XCTAssertEqual(search.timers.count, 1)
                search.current = "refreshed"
                search.finish([keepFile ? file : web], timer: timedOut ? 0 : nil)
                search.finish([file], timer: timedOut ? nil : 0)
                XCTAssertEqual(search.actions, keepFile ? ["show refreshed"] : [])
            }
        }
    }

    func testImmediateSelectionDoesNotScheduleOrLeaveAnOldPressBehind() {
        let search = Search()
        search.press(row("web"))
        search.press(row("menu"), reveal: true, wait: false)
        XCTAssertEqual(search.actions, ["show initial"])
        XCTAssertEqual(search.timers.count, 1)
        search.finish([row("app:Notes")], timer: 0)
        search.finish([row("web")])
        XCTAssertEqual(search.actions, ["show initial"])
    }

    func testCancelAndReopenRetiresTheOldTimerEvenForTheSameQuery() {
        let search = Search()
        search.press(row("web"))
        search.state.cancel()
        search.finish([row("app:Notes")])
        search.press(row("web"), reveal: true)
        search.finish([row("web")], timer: 0)
        XCTAssertTrue(search.actions.isEmpty)
        search.hasAlternate = false
        search.current = "app"
        search.finish([row("app:Notes")], timer: 1)
        XCTAssertEqual(search.actions, ["app"])
    }

    func testRejectsChangedMissingAndAmbiguousFallbacksAndAppNamesakes() {
        let web = row("web"), app = row("app:Notes")
        for rows in [[], [row("file")], [row("web", title: "Different")], [web, web], [app, app], [row("file"), web]] {
            let search = Search()
            search.press(web, reveal: true)
            search.finish(rows)
            search.finish([web])
            XCTAssertTrue(search.actions.isEmpty)
        }
        let search = Search()
        search.press(app)
        search.finish([row("app:Other")])
        search.press(nil)
        search.finish([web])
        search.press(web)
        search.finish([web, app], selected: 1)
        XCTAssertTrue(search.actions.isEmpty)
        search.press(nil)
        search.finish([app])
        XCTAssertEqual(search.actions, ["initial"])
    }
}
