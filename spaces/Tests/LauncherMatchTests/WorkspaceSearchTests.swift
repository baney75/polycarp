import XCTest
import LauncherMatch

final class WorkspaceSearchTests: XCTestCase {
    private let index = WorkspaceSearch(range: 1...9) { number in
        switch number {
        case 1: [.init(app: "Preview", title: "Budget"), .init(app: "Pages", title: "Notes")]
        case 3: [.init(app: "Safari", title: "Café")]
        case 5: [.init(app: "Preview", title: "January invoice"), .init(app: "Preview", title: "Invoice")]
        case 6: [.init(app: "T3 Code", title: "Workspace 5")]
        default: []
        }
    }

    func testSameAppDifferentWorkspaces() {
        XCTAssertEqual(index.search("invoice").map(\.number), [5])
        XCTAssertEqual(index.search("preview invoice").first?.subtitle, "Preview · Invoice")
        XCTAssertEqual(index.search("invoice preview").map(\.number), [5])
        XCTAssertEqual(index.search("Preview").map(\.number), [1, 5])
        XCTAssertEqual(index.search("Preview").map(\.subtitle), ["Preview · Budget", "Preview · January invoice (+1)"])
        XCTAssertEqual(index.search("preview budget").map(\.number), [1])
        XCTAssertTrue(index.search("preview notes").isEmpty, "Two unrelated windows must not make one match")
    }

    func testTitleOnlyChangeAfterOpenReplacesTheOldMatch() {
        var search = WorkspaceSearch(range: 1...9)
        var title = "Budget"
        func scan(_ n: Int) -> [WorkspaceSearch.Window] {
            n == 4 ? [.init(app: "Preview", title: title)] : []
        }
        XCTAssertTrue(search.update(windowsOn: scan))
        XCTAssertFalse(search.update(windowsOn: scan))
        XCTAssertEqual(search.search("budget").map(\.number), [4])
        title = "Invoice"
        XCTAssertTrue(search.update(windowsOn: scan))
        XCTAssertTrue(search.search("budget").isEmpty)
        XCTAssertEqual(search.search("invoice").map(\.number), [4])
        XCTAssertEqual(search.search("preview").first?.subtitle, "Preview · Invoice")
        XCTAssertFalse(search.update(windowsOn: scan))
    }

    func testAccentsTyposAndInitials() {
        XCTAssertEqual(index.search("cafe").map(\.number), [3])
        XCTAssertEqual(index.search("safaru").map(\.number), [3])
        XCTAssertEqual(index.search("t3c").map(\.number), [6])
    }

    func testNumberWinsOverAppNamesAndDocumentTitles() {
        XCTAssertEqual(index.search("3").map(\.number), [3])
        XCTAssertEqual(index.search("workspace 5").map(\.number), [5])
        XCTAssertEqual(index.search("8").first?.subtitle, "Empty")
        XCTAssertEqual(index.search("").map(\.number), Array(1...9))
        XCTAssertEqual(index.search("")[4].subtitle, "Preview")
    }

    func testSearchReusesWindowScanAndStaysUnderTheLauncherBudget() {
        let titles = LatencyTests.names(180)
        var reads = 0
        let coldStart = DispatchTime.now().uptimeNanoseconds
        let search = WorkspaceSearch(range: 1...9) { number in
            reads += 1
            let start = (number - 1) * 20
            return titles[start..<(start + 20)].map { .init(app: "Preview", title: $0) }
        }
        let first = search.search("preview")
        let cold = Double(DispatchTime.now().uptimeNanoseconds - coldStart) / 1_000_000
        XCTAssertEqual(first.count, 9)
        print(String(format: "workspace preparation and first query %.3f ms, 180 windows", cold))
        let queries = LatencyTests.queries(from: titles, count: 200)
        var times = [Double](), found = 0
        for query in queries {
            let start = DispatchTime.now().uptimeNanoseconds
            if !search.search(query).isEmpty { found += 1 }
            times.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000)
        }
        XCTAssertEqual(reads, 9)
        XCTAssertGreaterThan(found, 180)
        let p90 = times.sorted()[179]
        print(String(format: "workspace search p90 %.3f ms over 200 queries, 180 windows", p90))
        XCTAssertLessThan(p90, LatencyTests.budgetMs)
    }

    func testAnEmptyWorkspaceResultNeverBecomesAnOrdinarySearch() throws {
        let words = try XCTUnwrap(WorkspaceSearch.shortcut("ws invoice !yt"))
        XCTAssertEqual(words, "invoice !yt")
        XCTAssertTrue(index.search(words).isEmpty)
        XCTAssertNil(WorkspaceSearch.shortcut("invoice !yt"))
    }

    func testShortcutNeedsASeparateWord() {
        XCTAssertEqual(WorkspaceSearch.shortcut("  WS  invoice "), "invoice")
        XCTAssertEqual(WorkspaceSearch.shortcut("ws "), "")
        XCTAssertEqual(WorkspaceSearch.shortcut("ws 3"), "3")
        XCTAssertNil(WorkspaceSearch.shortcut("ws"))
        XCTAssertNil(WorkspaceSearch.shortcut("wsdl"))
        XCTAssertNil(WorkspaceSearch.shortcut("my ws 3"))
        XCTAssertNil(WorkspaceSearch.shortcut("workspace settings"))
    }
}
