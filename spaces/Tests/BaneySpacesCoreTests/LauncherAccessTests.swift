import XCTest
@testable import BaneySpacesCore

final class LauncherAccessTests: XCTestCase {
    func testPanelFieldAndResultsExposeNamedActions() throws {
        let code = try SourceText.code("Sources/BaneySpaces/Launcher.swift")
        XCTAssertTrue(code.contains("setAccessibilityLabel(\"Polycarp Launcher\")"))
        XCTAssertTrue(code.contains("setAccessibilityIdentifier(\"launcher.search\")"))
        XCTAssertTrue(code.contains("f.setAccessibilityLabel("))
        let row = try XCTUnwrap(SourceText.block(after: "private func row<D: Dress>", in: code))
        XCTAssertTrue(row.contains(".accessibilityLabel(item.target.label)"))
        XCTAssertTrue(row.contains(".accessibilityAction { model.run(item) }"))
        XCTAssertTrue(row.contains(".isSelected"))
        let run = try XCTUnwrap(SourceText.block(after: "func run(_ item: LauncherItem)", in: code))
        XCTAssertTrue(run.contains("item.target.resolve"))
        XCTAssertTrue(run.contains("items[i].run()"))
        XCTAssertFalse(run.contains("item.run()"))
    }
}

extension LauncherAccessTests {
    private func target(_ id: String, _ title: String, _ places: [Int]) -> LauncherTarget {
        LauncherTarget(id: id, section: "Apps", title: title, subtitle: "", badge: "⇥", workspaces: places, state: .idle)
    }

    func testSpokenLabelKeepsWorkspaceNumbersAndOmitsInternalIDs() {
        XCTAssertEqual(target("file:/some/path", "Preview", [3, 7]).label, "Preview, Apps, Workspace 3, Workspace 7")
    }

    func testPressFollowsLiveResultAcrossReorderAndRejectsStaleOrAmbiguousRows() {
        let a = target("a", "Preview", [1]), b = target("b", "Preview", [2])
        XCTAssertEqual(a.resolve(in: [a, b]), 0)
        XCTAssertEqual(a.resolve(in: [b, a].lazy.map { $0 }), 1)
        XCTAssertNil(a.resolve(in: [b]))
        XCTAssertNil(a.resolve(in: [target("a", "Preview", [3])]))
        XCTAssertNil(a.resolve(in: [target("a", "Changed", [1])]))
        XCTAssertNil(a.resolve(in: [a, b, a]))
        for state in [LauncherTarget.State.working, .failed] {
            let changed = LauncherTarget(id: "a", section: "Apps", title: "Preview", subtitle: "",
                                         badge: "⇥", workspaces: [1], state: state)
            XCTAssertNil(a.resolve(in: [changed]))
            XCTAssertTrue(changed.label.contains(state == .working ? "In progress" : "Failed"))
        }
        let url = target("url:café", "Site", [])
        XCTAssertNil(url.resolve(in: [target("url:cafe\u{0301}", "Site", [])]))
    }
}

extension LauncherAccessTests {
    func testSearchFocusIsRepairedBeforeTypingButOnlyInTheKeyPanel() throws {
        let code = try SourceText.code("Sources/BaneySpaces/Launcher.swift")
        let send = try XCTUnwrap(SourceText.block(after: "override func sendEvent(", in: code))
        XCTAssertTrue(send.contains("event.type == .keyDown"))
        XCTAssertTrue(send.contains("focusSearch()"))
        XCTAssertTrue(send.contains("super.sendEvent(event)"))
        let focus = try XCTUnwrap(SourceText.block(after: "func focusSearch()", in: code))
        for guardText in ["isKeyWindow", "isVisible", "field.window === self", "field.currentEditor() == nil"] {
            XCTAssertTrue(focus.contains(guardText), guardText)
        }
        XCTAssertFalse(focus.contains("makeKey"))
        XCTAssertTrue(code.contains("panel.initialFirstResponder = self"))
        XCTAssertTrue(code.contains("override func becomeKey()"))
    }
}
