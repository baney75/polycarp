import XCTest
#if BLOOD_LAUNCHER
import BloodLauncher
#endif
@testable import LauncherMatch

final class TypoTests: XCTestCase {
    private func typo(_ query: String, _ name: String) -> Bool {
        Match.Name(name).withView { n in
            Match.Query(query).withView { q in Match.typo(q.word(0), n) }
        }
    }

    func testOneEditAgainstEveryPrefix() {
        // Exhaustively compare against the set reachable by zero or one edit.
        let alphabet = Array("ab猫")
        func words(_ length: Int) -> [String] {
            length == 0 ? [""] : words(length - 1).flatMap { w in alphabet.map { w + String($0) } }
        }
        let names = (3...5).flatMap(words)
        for word in words(4) {
            let q = Array(word)
            var prefixes: Set<String> = [word]
            for i in q.indices {
                var deleted = q
                deleted.remove(at: i)
                prefixes.insert(String(deleted))
                if i > 0 {
                    var swapped = q
                    swapped.swapAt(i - 1, i)
                    prefixes.insert(String(swapped))
                }
                for c in alphabet {
                    var added = q, replaced = q
                    added.insert(c, at: i)
                    replaced[i] = c
                    prefixes.insert(String(added))
                    prefixes.insert(String(replaced))
                }
            }
            for n in names {
                let expected = (3...5).contains { prefixes.contains(String(n.prefix($0))) }
                XCTAssertEqual(typo(word, n), expected, "\(word) \(n)")
                #if BLOOD_LAUNCHER
                let query = word.unicodeScalars.map(\.value), name = n.unicodeScalars.map(\.value)
                let result = polycarp_typo(query, query.count, name, name.count)
                XCTAssertEqual(blood_last_trap_code(), 0)
                XCTAssertEqual(result, expected ? 1 : 0)
                #endif
            }
        }
        XCTAssertTrue(typo("chorme", "Google Chrome"))
        XCTAssertTrue(typo("resume", "Résumé"))
    }

    func testManyCandidateStarts() {
        let q = String(repeating: "a", count: 126) + "bb"
        let name = String(repeating: "aA", count: 256)
        let start = DispatchTime.now().uptimeNanoseconds
        for _ in 0..<40 { XCTAssertFalse(typo(q, name)) }
        XCTAssertLessThan(Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000, 100)
    }

    func testLongNearMissLatency() {
        let prefix = String(repeating: "a", count: 128)
        let name = Match.Name(prefix + "bc")
        let query = Match.Query(prefix + "cb")
        var hits = 0
        let start = DispatchTime.now().uptimeNanoseconds
        name.withView { n in
            query.withView { q in
                for _ in 0..<2000 where Match.typo(q.word(0), n) { hits += 1 }
            }
        }
        let ms = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
        print("launcher typo: \(ms) ms for \(hits) checks")
        XCTAssertEqual(hits, 2000)
        XCTAssertLessThan(ms, 30)
    }
}
