import XCTest
#if BLOOD_LAUNCHER
import BloodLauncher
#endif
@testable import LauncherMatch

final class WordScoreTests: XCTestCase {
    private func compare(_ query: String, _ text: String, line: UInt = #line) {
        let prepared = Match.Name(text)
        let typed = Match.Query(query)
        prepared.withView { name in
            typed.withView { q in
                for i in 0..<q.count {
                    let word = q.word(i)
                    let expected = Match.swiftWord(word, name)
                    XCTAssertEqual(Match.word(word, name), expected, "\(query) in \(text)", line: line)
                    #if BLOOD_LAUNCHER
                    if word.count <= 4096 && name.chars.count <= 4096 {
                        XCTAssertEqual(Match.bloodWord(word, name), expected, "\(query) in \(text)", line: line)
                    } else {
                        XCTAssertNil(Match.bloodWord(word, name), line: line)
                    }
                    #endif
                }
            }
        }
    }

    func testExhaustiveBinaryQueriesAndCaseBoundaries() {
        var words = [""]
        for _ in 0..<5 { words += words.suffix((words.count + 1) / 2).flatMap { [$0 + "a", $0 + "b"] } }
        XCTAssertEqual(Set(words).count, 63)
        for word in words.dropFirst() {
            for name in words {
                compare(word, name)
                compare(word, name.enumerated().map { $0.offset % 2 == 0 ? String($0.element) : $0.element.uppercased() }.joined())
            }
        }
    }

    func testSeededGapsTiesAndFolding() {
        var seed: UInt64 = 71
        func draw(_ n: Int) -> Int {
            seed = seed &* 6364136223846793005 &+ 1
            return Int(seed >> 32) % n
        }
        let alphabet = Array("aaabBA7/ -._éß猫λ")
        for _ in 0..<2200 {
            let name = (0...draw(80)).map { _ in alphabet[draw(alphabet.count)] }
            var word = name.filter { !$0.isWhitespace && draw(4) == 0 }
            if word.isEmpty { word = ["a"] }
            if draw(3) == 0 { word[draw(word.count)] = "猫" }
            compare(String(word), String(name))
        }
        compare("aa", "a" + String(repeating: "-", count: 4094) + "a")
        compare("vsc cat", "Visual Studio Code - Cat")
        compare("résumé", "résumé")
        compare("ẞ", "ß")
        compare("a", "")
    }

    func testSupportedWidthAndLongFallback() {
        let full = String(repeating: "ab", count: 2048)
        compare(full, full)
        compare(String(full.dropLast(2)), full)
        compare("aba", full + "a")
        compare(full + "a", full)
    }

    func testShortBonusBufferIsNeverReadByEitherScorer() {
        Match.Name("ab").withView { name in
            let broken = Match.NameView(chars: name.chars, bonus: .init(rebasing: name.bonus.prefix(1)),
                                        starts: name.starts, mask: name.mask)
            Match.Query("ab").withView { q in
                XCTAssertEqual(Match.word(q.word(0), broken), Match.none)
                XCTAssertEqual(Match.swiftWord(q.word(0), broken), Match.none)
            }
        }
        XCTAssertNil(Match.score("!", "="))
    }

    func testAliasesEmitOneBestScorePerMatchingEntry() {
        var index = LauncherIndex([
            .init(id: "one", kind: .app, names: [("a-b", 1), ("ab", 1), ("ab", 5)]),
            .init(id: "empty", kind: .app, names: []),
            .init(id: "costly", kind: .app, names: [("ab", 1 << 30)]),
            .menu(id: "menu", title: "ab")
        ])
        index.append(contentsOf: [.app(id: "two", name: "ab")])
        var seen: [String] = []
        let hits = index.search("ab", kinds: [.app]) { seen.append($0); return 0 }
        XCTAssertEqual(seen, ["one", "two"])
        XCTAssertEqual(hits.map(\.score), [101, 100])
        XCTAssertEqual(hits.map(\.id), ["two", "one"])
    }

    func testEmptyQueryHasNoWordToScore() {
        XCTAssertEqual(Match.score("", "alpha"), 0)
        Match.Name("alpha").withView { name in
            XCTAssertEqual(Match.word(UnsafeBufferPointer(start: nil, count: 0), name), Match.none)
        }
    }

    #if BLOOD_LAUNCHER
    func testInitialRejectsBadBoundsAndFindsTheLastColumn() {
        var name = [UInt32](repeating: 1, count: 4097)
        name[4095] = 2
        let bonus = [Int8](repeating: 0, count: name.count)
        for (n, count, expected): (Int, Int, Int32) in [(4096, 4095, -2), (4097, 4097, -2), (4096, 4096, 4095)] {
            XCTAssertEqual(polycarp_initial(2, name, n, bonus, count), expected)
            XCTAssertEqual(blood_last_trap_code(), 0)
        }
    }

    func testLongAlignmentUsesOnlyItsBand() {
        let name = [UInt32](repeating: 97, count: 4097)
        let bonus = [Int8](repeating: 0, count: name.count)
        var row = [Int32](repeating: 777, count: 3)
        func call(_ m: Int, _ n: Int) -> Int32 {
            let score = polycarp_word(name, m, name, n, bonus, n, &row, 2)
            XCTAssertEqual(blood_last_trap_code(), 0)
            return score
        }
        XCTAssertEqual(call(4096, 4097), Match.none + 1)
        XCTAssertEqual(call(4097, 4096), Match.none + 1)
        XCTAssertEqual(call(4095, 4096), Match.none + 1)
        XCTAssertEqual(row, [777, 777, 777])
        XCTAssertEqual(call(4096, 4096), 16 + 20 * 4095)
        XCTAssertEqual(row.last, 777)
    }

    func testMalformedAndTightScratchBuffers() {
        let q: [UInt32] = [1, 2], n: [UInt32] = [1, 1, 2], b: [Int8] = [10, 0, 0]
        var row = [Int32](repeating: 777, count: 5)
        func call(_ m: Int, _ count: Int, _ capacity: Int) -> Int32 {
            let score = polycarp_word(q, m, n, n.count, b, count, &row, capacity)
            XCTAssertEqual(blood_last_trap_code(), 0)
            return score
        }
        for bad in [(0, 3, 4), (2, 2, 4), (2, 3, 3)] {
            XCTAssertEqual(call(bad.0, bad.1, bad.2), Match.none + 1)
            XCTAssertEqual(row, [Int32](repeating: 777, count: 5))
        }
        XCTAssertEqual(call(2, 3, 4), 49)
        XCTAssertEqual(row.last, 777)
        XCTAssertEqual(call(2, 3, 4), 49)
    }
    #endif
}
