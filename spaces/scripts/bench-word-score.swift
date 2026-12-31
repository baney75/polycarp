// Build from spaces after scripts/build-launcher.sh. Compare the same benchmark at both revisions.
// swiftc -O -D BLOOD_LAUNCHER -I .build/launcher .build/launcher/liblauncher.a Sources/LauncherMatch/*.swift scripts/bench-word-score.swift -o /tmp/word-bench
import Foundation

// Replace .build/launcher/liblauncher.a with -D CHECK_DISPATCH to link a controlled
// response against the generated C header. Verify routing and fallback through Match.score.
#if CHECK_DISPATCH
private var calls = 0
private var reply: Int32 = 0
private var trap: Int32 = 0
@_cdecl("polycarp_initial")
func nativeInitial(_ q: UInt32, _ n: UnsafePointer<UInt32>?, _ count: Int,
                   _ bonus: UnsafePointer<Int8>?, _ bonuses: Int) -> Int32 {
    calls += 1
    return reply
}
@_cdecl("polycarp_word")
func nativeWord(_ q: UnsafePointer<UInt32>?, _ m: Int, _ n: UnsafePointer<UInt32>?, _ count: Int,
                _ bonus: UnsafePointer<Int8>?, _ bonuses: Int, _ row: UnsafeMutablePointer<Int32>?, _ cells: Int) -> Int32 {
    calls += 1
    precondition(bonuses == count && cells == 2 * (count - m + 1))
    return reply
}
@_cdecl("polycarp_typo")
func nativeTypo(_ q: UnsafePointer<UInt32>?, _ m: Int, _ n: UnsafePointer<UInt32>?, _ count: Int) -> Int32 {
    fatalError("unexpected typo")
}
@_cdecl("blood_last_trap_code")
func lastTrap() -> Int32 { trap }

@main
enum CheckDispatch {
    static func main() {
        for (value, failure): (Int32, Int32) in [
            (62, 0), (31, 0), (Match.none, 0), (31, 1), (Match.none, 1),
            (Match.none + 1, 0), (.max, 0), (61, 0)
        ] {
            let before = calls
            (reply, trap) = (value, failure)
            // The only placement earns 36 + 26. Exact adds 40 and length costs 1.
            precondition(Match.score("ab", "ab") == 101 && calls == before + 1)
        }
        (reply, trap) = (-1, 0)
        precondition(Match.score("a", "ab") == 35)
        (reply, trap) = (Match.none, 0)
        precondition(Match.score("abcd", "abcd") == 152)
        let before = calls
        for index: Int32 in [0, 32, -2] {
            (reply, trap) = (index, 0)
            precondition(Match.score("!", "=") == nil)
        }
        precondition(calls == before + 3)
        // A trapped but otherwise plausible score must never override the reference.
        for failure: Int32 in [0, 1] {
            (reply, trap) = (1, failure)
            precondition(Match.score("a", "aa") == 35)
        }
        for value: Int32 in [54, 62] {
            (reply, trap) = (value, 0)
            precondition(Match.score("ab", "-ab") == 58)
            precondition(Match.score("ab", "a-b") == 57)
        }
        (reply, trap) = (48, 0)
        precondition(Match.score("ab", "a ab") == 60)
        precondition(Match.score("ab", "a a-b") == 56)
        (reply, trap) = (62, 1)
        precondition(Match.score("ab", "a-b") == 57)
        print("Word dispatch and trap recovery passed")
    }
}
#else
@main
enum WordBench {
    static func main() {
        let names = ["Ghostty Settings", "Visual Studio Code", "System Settings", "Notes",
                     "Résumé Folder", "Calendar", "Firefox", "Project Navigator", "Mail", "ChatGPT"]
        let index = LauncherIndex((0..<2000).map { .app(id: String($0), name: names[$0 % names.count]) })
        for (label, queries) in [("short", ["sys", "vs", "note", "gs", "cal", "rf", "chorme", "pr na"]),
                                 ("single", ["s", "a", "n", "g"]), ("impossible", ["tsys", "ygtt", "edoc"])] {
            bench(label, repeats: 80) { i in
                index.search(queries[i % queries.count], limit: 50).reduce(0) { $0 &+ $1.score }
            }
        }
        for width in [128, 1024] {
            let text = String(repeating: "ab", count: width / 2)
            let q = Match.Query(String(text.dropLast(3)))
            let n = Match.Name(text)
            bench("band-\(width)", repeats: width == 128 ? 400 : 10) { _ in Match.score(q, n)! }
        }
    }

    private static func bench(_ label: String, repeats: Int, _ body: (Int) -> Int) {
        var sum = 0
        let times = (0..<9).map { _ -> Double in
            let start = DispatchTime.now().uptimeNanoseconds
            for i in 0..<repeats { sum &+= body(i) }
            return Double(DispatchTime.now().uptimeNanoseconds - start) / Double(repeats)
        }
        print(label, "median ns", Int(times.sorted()[4]), "checksum", sum, "samples", times.map { Int($0) })
    }
}
#endif
