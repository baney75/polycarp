import XCTest
import BaneySpacesCore

final class LauncherSettingsTests: XCTestCase {
    func testPanesByNameAndTask() {
        for tab in SettingsTab.allCases {
            let result = SettingsTab.search("  Polycarp  SETTINGS " + tab.rawValue)
            XCTAssertTrue(result.direct)
            XCTAssertEqual(result.tabs, [tab])
        }
        XCTAssertEqual(SettingsTab.search("settings perm").tabs, [.permissions])
        XCTAssertEqual(SettingsTab.search("Accessibility").tabs, [.permissions])
        XCTAssertEqual(SettingsTab.search("settings search engine").tabs, [.launcher])
        XCTAssertEqual(SettingsTab.search("web agent").tabs, [.launcher])
        XCTAssertEqual(SettingsTab.search("setup").tabs, [.general])
        XCTAssertFalse(SettingsTab.search("setup").direct)
        for q in ["", "settings", "System Settings", "settings unrelated", "ws launcher"] {
            XCTAssertTrue(SettingsTab.search(q).tabs.isEmpty, q)
        }
    }

    func testSetupGuidanceIsPreservedUnlessAPaneWasChosen() {
        XCTAssertEqual(SettingsTab.opening(nil, current: .updates, trusted: false, ready: false), .permissions)
        XCTAssertEqual(SettingsTab.opening(nil, current: .updates, trusted: true, ready: false), .general)
        XCTAssertEqual(SettingsTab.opening(nil, current: .updates, trusted: true, ready: true), .updates)
        XCTAssertEqual(SettingsTab.opening(.launcher, current: .updates, trusted: false, ready: false), .launcher)
    }

    func testPaneVisitDoesNotRegisterLoginAndAliasesStillWaitForApps() throws {
        XCTAssertFalse(SettingsTab.completesSetup(request: .launcher, alreadyOpen: false, previous: false))
        XCTAssertFalse(SettingsTab.completesSetup(request: .general, alreadyOpen: true, previous: false))
        XCTAssertTrue(SettingsTab.completesSetup(request: nil, alreadyOpen: false, previous: false))
        XCTAssertTrue(SettingsTab.completesSetup(request: .launcher, alreadyOpen: true, previous: true))
        XCTAssertTrue(SettingsTab.search("settings shortcuts").direct)
        XCTAssertFalse(SettingsTab.search("shortcuts").direct)
        let setup = try Repo.code("Sources/BaneySpaces/Setup.swift")
        XCTAssertTrue(setup.contains("if completesSetup { model.finish() }"))
        XCTAssertLessThan(try XCTUnwrap(setup.range(of: "model.readReadiness()")).lowerBound,
                          try XCTUnwrap(setup.range(of: "SettingsTab.opening(")).lowerBound)
        let launcher = try Repo.code("Sources/BaneySpaces/Launcher.swift")
        XCTAssertTrue(launcher.contains("!SettingsTab.search(query).direct"))
        XCTAssertTrue(launcher.contains("searchStore()\n            rebuild()"))
        XCTAssertTrue(launcher.contains("if listing { self?.openSettings(.launcher) }"))
    }

    func testStoreResultsDisappearOnEditAndOldSearchCannotWin() {
        var search = StoreSearch<String>()
        let a = search.begin()
        let b = search.begin()
        XCTAssertTrue(search.accept(["b"], for: b))
        XCTAssertFalse(search.accept(["a"], for: a))
        XCTAssertEqual(search.rows, ["b"])
        let again = search.begin()
        XCTAssertTrue(search.rows.isEmpty)
        XCTAssertFalse(search.accept(["a"], for: a))
        search.begin()
        XCTAssertFalse(search.accept(["a"], for: again))
        XCTAssertTrue(search.rows.isEmpty)
    }
}
