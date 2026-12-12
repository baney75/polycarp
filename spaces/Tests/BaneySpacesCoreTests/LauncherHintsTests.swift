import XCTest
@testable import BaneySpacesCore

final class LauncherHintsTests: XCTestCase {
    func testDailyMenusMoveUpWithoutChangingSearchOrder() {
        let old: [LauncherScope] = [.web, .apps, .files, .install, .remove, .update, .system, .workspaces, .keys]
        let daily = LauncherScope.menu(empty: true)
        XCTAssertEqual(LauncherScope.menu(empty: false), old)
        XCTAssertEqual(daily.prefix(3), [.apps, .files, .workspaces])
        XCTAssertEqual(daily.count, 9)
        XCTAssertEqual(daily.map { $0.section(empty: true) },
                       Array(repeating: "Search", count: 5) + Array(repeating: "Manage", count: 4))
        XCTAssertTrue(old.allSatisfy { $0.section(empty: false) == "Menu" })
        XCTAssertEqual(Set(daily), Set(LauncherScope.allCases).subtracting([.root]))
        for prefix in [0, 5] { // Same session, three recent apps and a resting app, starting at row zero.
            let before = daily.prefix(3).compactMap { old.firstIndex(of: $0).map { $0 + prefix } }
            let after = daily.prefix(3).indices.map { $0 + prefix }
            XCTAssertEqual(before, [prefix + 1, prefix + 2, prefix + 7])
            XCTAssertEqual(after, [prefix, prefix + 1, prefix + 2])
            // The menu is read top to bottom. Up can wrap to the bottom of the full list.
            let count = prefix + daily.count
            let shortest: (Int) -> Int = { min($0, count - $0) }
            XCTAssertEqual(before.map(shortest), [prefix + 1, prefix + 2, 2])
            XCTAssertEqual(after.map(shortest), [prefix, prefix + 1, prefix + 2])
            XCTAssertTrue(zip(after, before).allSatisfy { $0 < $1 }, "Down presses from the first result")
        }
    }

    func testTabOnlyWhenItOpensOrCompletes() {
        for scope in LauncherScope.menu(empty: true) {
            let id = "scope:" + scope.rawValue
            XCTAssertEqual(LauncherHints.tab(for: id), .menu(scope))
            XCTAssertEqual(hints(id).primary?.keys, ["↩", "⇥"])
            XCTAssertEqual(hints(id).primary?.accessibilityLabel, "Return or Tab, Open menu")
            XCTAssertNil(hints(id).alternate)
        }
        XCTAssertEqual(hints("bang-pick:yt").primary?.keys, ["↩", "⇥"])
        XCTAssertEqual(hints("bang-pick:yt").primary?.accessibilityLabel, "Return or Tab, Complete")
        XCTAssertEqual(hints("find-install").primary?.keys, ["↩", "⇥"])
        XCTAssertEqual(hints("find-install").primary?.accessibilityLabel, "Return or Tab, Search Install")
        for id in ["app:one", "scope:missing", "keys-entry", "bang:yt:Bang"] {
            XCTAssertNil(LauncherHints.tab(for: id))
            XCTAssertEqual(hints(id).primary?.keys, ["↩"])
        }
    }

    func testUpdateHintsDistinguishRunningFromChecking() throws {
        let code = try SourceText.code("Sources/BaneySpaces/Launcher.swift")
        let body = try XCTUnwrap(SourceText.block(after: "private func updateItems()", in: code))
        let rows = body.components(separatedBy: "out.append(")
        XCTAssertTrue(rows.contains { $0.contains("upd:brew") && $0.contains(#"returnHint: "Run Update""#) })
        XCTAssertTrue(rows.contains { $0.contains("upd:self") && $0.contains(#"returnHint: "Check for Updates""#) })
    }

    func testCommandReturnMatchesTheActualDestinationAndPriority() {
        let file = URL(fileURLWithPath: "/fixture")
        XCTAssertEqual(hints("file:a", file).alternate?.accessibilityLabel, "Command Return, Show in Finder")
        XCTAssertEqual(hints("cask:a", URL(string: "https://example.invalid")).alternate?.action, "Open website")
        XCTAssertEqual(hints("cask:a", URL(string: "HTTP://example.invalid")).alternate?.action, "Open website")
        for link in ["myapp://settings", "ftp://example.invalid", "//example.invalid", "https:///settings"] {
            XCTAssertNil(hints("cask:a", URL(string: link)).alternate, link)
        }
        XCTAssertEqual(hints("role:a", file, "New Window").alternate?.action, "New Window")
        XCTAssertNil(hints("app:a", file, "").alternate)
        XCTAssertNil(hints("rm:a", URL(string: "")).alternate)
        XCTAssertNil(hints(nil, file).alternate)
        XCTAssertNil(hints(nil).primary)
        XCTAssertNil(LauncherHints(scope: .keys, empty: true, id: "key:test", action: nil).primary)
    }

    private struct Row: LauncherHintRow {
        let id: String
        var state = LauncherTarget.State.idle
        var returnHint: String? = "Open"
        var alternateHint: String?
        var reveal: URL?
        var pendingQuit: BackgroundApps.LauncherRow?
    }

    func testSelectionMapsOnlyTheCurrentRowsAvailableActions() {
        let rows = [
            Row(id: "file:first", reveal: URL(fileURLWithPath: "/fixture")),
            Row(id: "cask:second", returnHint: "Install…", reveal: URL(string: "https://example.invalid")),
            Row(id: "cask:busy", state: .working, returnHint: "Install…", reveal: URL(string: "https://example.invalid")),
            Row(id: "app:other", alternateHint: "New Window", reveal: URL(fileURLWithPath: "/other"))
        ]
        func selected(_ index: Int) -> LauncherHints {
            LauncherHints(scope: .root, empty: false, items: rows, selected: index)
        }
        XCTAssertEqual(selected(0).primary?.action, "Open")
        XCTAssertEqual(selected(0).alternate?.action, "Show in Finder")
        XCTAssertEqual(selected(1).primary?.action, "Install…")
        XCTAssertEqual(selected(1).alternate?.action, "Open website")
        XCTAssertNil(selected(2).primary)
        XCTAssertEqual(selected(2).alternate?.action, "Open website")
        XCTAssertEqual(selected(3).alternate?.action, "New Window")
        for index in [-1, rows.count] {
            XCTAssertNil(selected(index).primary)
            XCTAssertNil(selected(index).alternate)
            XCTAssertEqual(selected(index).escape.action, "Clear")
        }
    }

    func testBothQuitActionsDisappearWhilePendingAndReturnAfterFailure() {
        var rows = [Row(id: "quit:1", returnHint: "Quit"), Row(id: "resting:2", alternateHint: "Quit")]
        func selected(_ index: Int) -> LauncherHints {
            LauncherHints(scope: .root, empty: true, items: rows, selected: index)
        }
        XCTAssertEqual(selected(0).primary?.accessibilityLabel, "Return, Quit")
        XCTAssertEqual(selected(1).alternate?.accessibilityLabel, "Command Return, Quit")
        rows[0].pendingQuit = .quit
        XCTAssertNil(selected(0).primary)
        XCTAssertEqual(selected(1).alternate?.action, "Quit")
        rows[1].pendingQuit = .app
        XCTAssertEqual(selected(1).primary?.action, "Open")
        XCTAssertNil(selected(1).alternate)
        rows[1].pendingQuit = nil
        XCTAssertEqual(selected(1).alternate?.action, "Quit")
        XCTAssertNil(selected(0).primary)
        rows[0].pendingQuit = nil
        XCTAssertEqual(selected(0).primary?.action, "Quit")
    }

    func testEscapeClearsBeforeLeavingAndDeleteOnlyNavigatesAnEmptyMenu() {
        for scope in LauncherScope.allCases {
            let typed = LauncherHints(scope: scope, empty: false, id: nil)
            XCTAssertEqual(typed.escape.keys, ["esc"])
            XCTAssertEqual(typed.escape.action, "Clear")
            let empty = LauncherHints(scope: scope, empty: true, id: nil)
            XCTAssertEqual(empty.escape.keys, scope == .root ? ["esc"] : ["⌫", "esc"])
            XCTAssertEqual(empty.escape.accessibilityLabel, scope == .root ? "Escape, Close" : "Delete or Escape, Back")
        }
    }

    private func hints(_ id: String?, _ url: URL? = nil, _ title: String? = nil) -> LauncherHints {
        LauncherHints(scope: .root, empty: false, id: id, alternate: title, reveal: url)
    }

    func testHintsUseTheSelectionAndTheSameTabActionAsTheField() throws {
        let code = try SourceText.code("Sources/BaneySpaces/Launcher.swift")
        let menu = try XCTUnwrap(SourceText.block(after: "private func menuItems()", in: code))
        XCTAssertTrue(menu.contains("Scope.menu(empty: query.isEmpty)"))
        let root = try XCTUnwrap(SourceText.between("out += actions.sessionItems", "else if let workspaceWords", in: code))
        XCTAssertTrue(root.contains("out += recentApps()\n                out += restingItems(\"\")\n                out += menuItems()"))
        let tab = try XCTUnwrap(SourceText.block(after: "func tab()", in: code))
        XCTAssertTrue(tab.contains("LauncherHints.tab(for: items[selected].id)"))
        let footer = try XCTUnwrap(SourceText.block(after: "private func footer<D: Dress>", in: code))
        XCTAssertTrue(footer.contains("items: model.items, selected: model.selected"))
        XCTAssertTrue(footer.contains("LauncherHints(") && footer.contains("model.query.isEmpty"))
        let resting = try XCTUnwrap(SourceText.block(after: "private func restingItems(", in: code))
        XCTAssertTrue(resting.contains("let pending = quitting.contains(pid) ? row : nil"))
        XCTAssertEqual(resting.components(separatedBy: "pendingQuit: pending").count, 3)
        XCTAssertTrue(code.contains(".accessibilityLabel(hint.accessibilityLabel)"))
        XCTAssertFalse(code.contains("Press Delete to go back."))
    }
}
