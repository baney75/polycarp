import XCTest
import BaneySpacesCore

final class LauncherReturnTests: XCTestCase {
    private func row(_ id: String, title: String = "Notes") -> LauncherTarget {
        LauncherTarget(id: id, section: "Test", title: title, subtitle: "", badge: "", workspaces: [], state: .idle)
    }

    func testEitherScanOrTimeoutCanWinOnce() throws {
        for timedOut in [false, true] {
            var state = LauncherReturn()
            let first = try XCTUnwrap(state.schedule(row("web"), reveal: false))
            XCTAssertNil(state.schedule(row("web"), reveal: true), "Keep the first deadline")
            XCTAssertEqual(state.take(from: [row("app:Notes")], timeout: timedOut ? first : nil), true)
            XCTAssertNil(state.take(from: [row("web")], timeout: timedOut ? nil : first))
        }
    }

    func testClosingAndRetypingTheSameQueryRetiresTheOldTimer() throws {
        var state = LauncherReturn()
        let old = try XCTUnwrap(state.schedule(row("web"), reveal: true))
        state.cancel()
        XCTAssertNil(state.take(from: [row("app:Notes")]))
        let current = try XCTUnwrap(state.schedule(row("web"), reveal: false))
        XCTAssertNil(state.take(from: [row("web")], timeout: old))
        XCTAssertEqual(state.take(from: [row("web")], timeout: current), false)
    }

    func testRejectsChangedMissingAndAmbiguousFallbacksAndAppNamesakes() {
        let web = row("web"), app = row("app:Notes")
        for rows in [[], [row("file")], [row("web", title: "Different")], [web, web], [app, app], [row("file"), web]] {
            var state = LauncherReturn()
            _ = state.schedule(web, reveal: true)
            XCTAssertNil(state.take(from: rows))
            XCTAssertNil(state.take(from: [web]))
        }
        var state = LauncherReturn()
        _ = state.schedule(app, reveal: false)
        XCTAssertNil(state.take(from: [row("app:Other")]))
        _ = state.schedule(nil, reveal: false)
        XCTAssertNil(state.take(from: [web]))
        _ = state.schedule(nil, reveal: false)
        XCTAssertEqual(state.take(from: [app]), false)
    }
}
