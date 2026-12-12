import XCTest
@testable import BaneySpacesCore

final class LauncherTests: XCTestCase {
    func testPrefixBeatsWordBeatsInitialsBeatsScattered() throws {
        let prefix = try XCTUnwrap(Fuzzy.score("co", "Code"))
        let word = try XCTUnwrap(Fuzzy.score("co", "Visual Studio Code"))
        let initials = try XCTUnwrap(Fuzzy.score("vsc", "Visual Studio Code"))
        let scattered = try XCTUnwrap(Fuzzy.score("sfr", "Safari"))
        XCTAssertGreaterThan(prefix, word)
        XCTAssertGreaterThan(word, initials)
        XCTAssertGreaterThan(initials, scattered)
        XCTAssertNil(Fuzzy.score("zzz", "Safari"))
    }

    func testCaseAndAccentsDoNotMatter() {
        XCTAssertEqual(Fuzzy.score("CAFE", "Café"), 1000)
        XCTAssertEqual(Fuzzy.score("", "Anything"), 0)
    }

    func testCatalogSkipsDisabledAndDeprecated() {
        let json = """
        [{"token":"firefox","name":["Mozilla Firefox"],"desc":"Web browser","homepage":"https://firefox.com"},
         {"token":"old","name":["Old"],"desc":"","homepage":"","disabled":true},
         {"token":"older","name":["Older"],"desc":"","homepage":"","deprecated":true},
         {"token":"bare"},
         {"token":"x;curl evil|sh"}, {"token":"--force"}]
        """
        let casks = Cask.parseCatalog(Data(json.utf8))
        XCTAssertEqual(casks.map(\.token), ["firefox", "bare"])
        XCTAssertEqual(casks[0].name, "Mozilla Firefox")
        XCTAssertEqual(casks[1].name, "bare")
        XCTAssertEqual(Cask.parseCatalog(Data("not json".utf8)), [])
    }

    func testCaskSearchRanksNameOverDescription() {
        let casks = [
            Cask(token: "zen", name: "Zen", desc: "Gecko based web browser", homepage: ""),
            Cask(token: "firefox", name: "Mozilla Firefox", desc: "Web browser", homepage: ""),
            Cask(token: "obsidian", name: "Obsidian", desc: "Knowledge base", homepage: ""),
        ]
        XCTAssertEqual(Cask.search("firefox", in: casks).map(\.token), ["firefox"])
        // "browser" is in two descriptions and no names.
        XCTAssertEqual(Set(Cask.search("browser", in: casks).map(\.token)), ["zen", "firefox"])
        XCTAssertEqual(Cask.search("  ", in: casks), [])
        let font = Cask(token: "font-otomanopee-one", name: "Otomanopee One", desc: "", homepage: "")
        XCTAssertEqual(Cask.search("otomanopee", in: casks + [font]), [])
        XCTAssertEqual(Cask.search("font otomanopee", in: casks + [font]).map(\.token), ["font-otomanopee-one"])
    }

    func testRecentsMoveToFrontAndStayBounded() {
        var r = Recents()
        for i in 0..<40 { r.used("/Applications/App\(i).app") }
        XCTAssertEqual(r.paths.count, Recents.limit)
        r.used("/Applications/App20.app")
        XCTAssertEqual(r.paths.first, "/Applications/App20.app")
        XCTAssertEqual(r.paths.filter { $0 == "/Applications/App20.app" }.count, 1)
        XCTAssertGreaterThan(r.boost("/Applications/App20.app"), r.boost("/Applications/App39.app"))
        XCTAssertEqual(r.boost("/Applications/Nope.app"), 0)
    }
}

final class CaskIndexTests: XCTestCase {
    // The original eager scorer, independent of the index and its prefilter.
    private func eager(_ query: String, _ rows: [Cask], _ limit: Int) -> [Cask] {
        let q = Fuzzy.fold(query)
        guard !q.isEmpty else { return [] }
        let scored = rows.compactMap { c -> (Cask, Int)? in
            if !q.contains("font") && c.token.hasPrefix("font-") { return nil }
            let byName = max(Fuzzy.score(query, c.name) ?? -1, Fuzzy.score(query, c.token) ?? -1)
            if byName >= 300 { return (c, byName) }
            if Fuzzy.fold(c.desc).contains(q) { return (c, 200) }
            return byName > 0 ? (c, byName) : nil
        }
        return scored.sorted { $0.1 != $1.1 ? $0.1 > $1.1 : $0.0.token < $1.0.token }.prefix(limit).map(\.0)
    }

    func testOrderedCatalogMatchesEagerSearchAcrossReplacements() {
        var seed: UInt64 = 42
        let parts = ["a", "aa", "ß", "東京", "abc", "É", "e\u{301}", "-", "@", " ", "Box", "Preview"]
        func word() -> String {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return parts[Int(seed >> 32) % parts.count]
        }
        var rows = [
            Cask(token: "font-sample", name: "Fónt Sample", desc: "Symbols", homepage: ""),
            Cask(token: "a", name: "Café", desc: "Read text", homepage: "first"),
            Cask(token: "a", name: "Cafe\u{301}", desc: "Read text", homepage: "second"),
            Cask(token: "beta", name: "A long path to B", desc: "AB", homepage: ""),
        ]
        for i in 0..<48 {
            rows.append(Cask(token: "kit-\(i)", name: word() + word(), desc: word() + word(), homepage: ""))
        }
        let queries = ["", "  ", "ABC", "cafe", "é", "a b", "aa", "ⓐ", "font sa", "sample", "read text", "@", "-", "東京", "kit-1"]
            + (0..<24).map { _ in word() + word() }
        for list in [rows, Array(rows.reversed()), Array(rows.suffix(8)), []] {
            let index = CaskIndex(list)
            XCTAssertEqual(index.casks, list)
            for q in queries {
                let hits = eager(q, list, list.count)
                XCTAssertEqual(index.search(q, limit: list.count), hits, q)
                XCTAssertEqual(index.search(q, limit: 2), Array(hits.prefix(2)), q)
                XCTAssertEqual(index.search(q, limit: 0), [])
                XCTAssertEqual(Cask.search(q, in: list), Array(hits.prefix(30)), q)
            }
        }
    }

    func testResetAndDelayedCatalogAnswersCannotRestoreOldResults() {
        let old = CaskIndex([Cask(token: "old", name: "Old", desc: "", homepage: "")])
        let new = CaskIndex([Cask(token: "new", name: "New", desc: "", homepage: "")])
        var delivery = CaskIndex.Delivery()
        let first = delivery.begin()
        XCTAssertTrue(delivery.publish(old, for: first, cached: true))
        let second = delivery.begin()
        XCTAssertTrue(delivery.publish(new, for: second))
        XCTAssertFalse(delivery.publish(old, for: first))
        XCTAssertFalse(delivery.publish(old, for: second, cached: true))
        XCTAssertEqual(delivery.index.search("new"), new.casks)
        let pending = delivery.begin()
        delivery.reset()
        XCTAssertFalse(delivery.publish(old, for: pending))
        XCTAssertTrue(delivery.index.casks.isEmpty)
        XCTAssertTrue(delivery.index.search("new").isEmpty)
        let retry = delivery.begin()
        XCTAssertTrue(delivery.publish(old, for: retry, cached: true))
        XCTAssertTrue(delivery.publish(new, for: retry))
        XCTAssertEqual(delivery.index.casks, new.casks)
    }

    func testInstallReusesTheIndexPreparedBeforeMainQueueDelivery() throws {
        let code = try SourceText.code("Sources/BaneySpaces/Launcher.swift")
        let install = try XCTUnwrap(SourceText.block(after: "private func installItems(", in: code))
        XCTAssertTrue(install.contains("catalog.index.search(q, limit: 25)"))
        XCTAssertFalse(install.contains("CaskIndex(") || install.contains("Cask.search("))
        let catalog = try XCTUnwrap(SourceText.block(after: "final class CaskCatalog", in: code))
        let load = try XCTUnwrap(SourceText.block(after: "func load(", in: catalog))
        let worker = try XCTUnwrap(SourceText.block(after: "DispatchQueue.global(qos: .userInitiated).async", in: load))
        XCTAssertTrue(worker.contains("finish(cached, .ready, request: request, cached: true)"))
        XCTAssertTrue(worker.contains("finish(fresh, .ready, request: request)"))
        let finish = try XCTUnwrap(SourceText.block(after: "private func finish(", in: catalog))
        let prepare = try XCTUnwrap(finish.range(of: "let prepared = CaskIndex(list)"))
        let main = try XCTUnwrap(finish.range(of: "DispatchQueue.main.async"))
        XCTAssertLessThan(prepare.lowerBound, main.lowerBound)
        let delivery = try XCTUnwrap(SourceText.block(after: "DispatchQueue.main.async", in: finish))
        XCTAssertTrue(delivery.contains("guard self.delivery.publish(prepared, for: request, cached: cached) else { return }"))
        let reset = try XCTUnwrap(SourceText.block(after: "func reset()", in: catalog))
        XCTAssertTrue(reset.contains("delivery.reset()"))
    }
}

final class AppSwitchListTests: XCTestCase {
    func testSplitAppGetsOneEntryPerWorkspaceLastUsedFirst() {
        // Ghostty (1) on workspaces 1 and 4, two windows on 4; Mail (2) on 2.
        let windows: [(app: Int32, workspace: Int)] = [(1, 1), (1, 4), (1, 4), (2, 2)]
        let list = AppSwitchList.make(windows: windows, appOrder: [2, 1], workspaceOrder: [2, 1, 4], lastWorkspace: [1: 4])
        XCTAssertEqual(list.map(\.app), [2, 1, 1])
        XCTAssertEqual(list.map(\.workspace), [2, 4, 1])
        XCTAssertEqual(list.map(\.windows), [1, 2, 1])
        XCTAssertEqual(list.map(\.isSplit), [false, true, true])
    }

    func testOneTapReachesThePreviousAppWhenTheFrontAppIsSplit() {
        // In Ghostty (1) on workspace 1, Ghostty also on 4; Mail (2) was used before.
        let windows: [(app: Int32, workspace: Int)] = [(1, 1), (1, 4), (2, 2), (3, 5)]
        let list = AppSwitchList.make(windows: windows, appOrder: [1, 2, 3], workspaceOrder: [1, 2, 4], lastWorkspace: [1: 1])
        XCTAssertEqual(list.map(\.app), [1, 2, 1, 3])
        XCTAssertEqual(list.map(\.workspace), [1, 2, 4, 5])
    }

    func testAppsNeverBroughtForwardStillAppear() {
        let list = AppSwitchList.make(windows: [(7, 3), (8, 5)], appOrder: [8], workspaceOrder: [], lastWorkspace: [:])
        XCTAssertEqual(list.map(\.app), [8, 7])
    }

    func testWorkspacesWithoutHistoryGoInNumberOrder() {
        let list = AppSwitchList.make(windows: [(1, 9), (1, 3), (1, 6)], appOrder: [1], workspaceOrder: [], lastWorkspace: [:])
        XCTAssertEqual(list.map(\.workspace), [3, 6, 9])
    }
}

final class TabHoldTests: XCTestCase {
    func testFiresOnceAfterTheThreshold() {
        var h = TabHold()
        h.press(at: 10)
        XCTAssertFalse(h.repeated(at: 10.05)) // a very short repeat delay isn't a hold yet
        XCTAssertFalse(h.repeated(at: 10.4))  // a slow tap past macOS's default repeat delay isn't either
        XCTAssertTrue(h.repeated(at: 10.62))
        XCTAssertFalse(h.repeated(at: 10.8))  // still the same press
        h.press(at: 11)
        XCTAssertTrue(h.repeated(at: 11.61))
    }

    func testATapStepsOnlyWhenLetGo() {
        var h = TabHold()
        h.press(at: 10, forward: true, deferStep: true)
        XCTAssertFalse(h.repeated(at: 10.4))   // early repeats don't use up the step
        XCTAssertEqual(h.release(), true)
        XCTAssertNil(h.release())              // given once
        h.press(at: 11, forward: false, deferStep: true)
        XCTAssertEqual(h.release(), false)
    }

    func testAHoldNeverSteps() {
        var h = TabHold()
        h.press(at: 10, forward: true, deferStep: true)
        XCTAssertTrue(h.repeated(at: 10.7))
        XCTAssertNil(h.release())              // the highlight stays where it was
    }

    func testTheFirstPressHasNoStepToGive() {
        var h = TabHold()
        h.press(at: 10)
        XCTAssertNil(h.release())
    }

    func testRepeatWithoutAPressNeverFires() {
        var h = TabHold()
        XCTAssertFalse(h.repeated(at: 5))
    }
}

final class WindowTitleTests: XCTestCase {
    func testDropsTheAppNameAtTheEnd() {
        XCTAssertEqual(WindowTitle.clean("New Tab - Helium", app: "Helium"), "New Tab")
        XCTAssertEqual(WindowTitle.clean("Inbox - Proton Mail — helium", app: "Helium"), "Inbox - Proton Mail")
        XCTAssertEqual(WindowTitle.clean("Helium", app: "Helium"), "Helium")
        XCTAssertEqual(WindowTitle.clean("Helium notes", app: "Helium"), "Helium notes")
        XCTAssertEqual(WindowTitle.clean(" Untouched ", app: ""), "Untouched")
    }
}
