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
        var visit = SettingsVisit()
        var finishes = 0
        for tab in SettingsTab.allCases {
            XCTAssertEqual(visit.open(tab, visible: false, current: .updates, trusted: false, ready: false), tab)
            XCTAssertEqual(visit.open(.launcher, visible: true, current: tab, trusted: false, ready: false), .launcher)
            visit.close { finishes += 1 }
        }
        XCTAssertEqual(finishes, 0)
        XCTAssertEqual(visit.open(nil, visible: false, current: .general, trusted: false, ready: false), .permissions)
        XCTAssertEqual(visit.open(.defaults, visible: true, current: .permissions, trusted: false, ready: false), .defaults)
        visit.close { finishes += 1 }
        visit.close { finishes += 1 }
        XCTAssertEqual(finishes, 1)
        let query = "settings shortcuts"
        XCTAssertFalse(SettingsTab.waitForApps(scope: .root, query: query, first: "settings:keys"))
        XCTAssertTrue(SettingsTab.waitForApps(scope: .root, query: query, first: nil))
        XCTAssertTrue(SettingsTab.waitForApps(scope: .apps, query: query, first: nil))
        XCTAssertTrue(SettingsTab.waitForApps(scope: .root, query: "shortcuts", first: "settings:keys"))
        let setup = try Repo.code("Sources/BaneySpaces/Setup.swift")
        XCTAssertTrue(setup.contains("visit.close { model.finish() }"))
        XCTAssertLessThan(try XCTUnwrap(setup.range(of: "model.readReadiness()")).lowerBound,
                          try XCTUnwrap(setup.range(of: "visit.open(tab,")).lowerBound)
        let launcher = try Repo.code("Sources/BaneySpaces/Launcher.swift")
        XCTAssertTrue(launcher.contains("case .choose: self.actions.showSetup(.defaults)"))
        XCTAssertTrue(launcher.contains("self?.actions.showSetup(tab)"))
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
