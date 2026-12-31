// Build from spaces after scripts/build-launcher.sh. Compare the same benchmark at both revisions.
// swiftc -O -D BLOOD_LAUNCHER -I .build/launcher .build/launcher/liblauncher.a Sources/LauncherMatch/*.swift scripts/bench-word-score.swift -o /tmp/word-bench
import Foundation

// Replace .build/launcher/liblauncher.a with -D CHECK_DISPATCH to link a controlled
// response against the generated C header. Verify routing and fallback through Match.score.
#if CHECK_DISPATCH
private var reply: Int32 = 0
private var trap: Int32 = 0
@_cdecl("polycarp_word")
func nativeWord(_ q: UnsafePointer<UInt32>?, _ m: Int, _ n: UnsafePointer<UInt32>?, _ count: Int,
                _ bonus: UnsafePointer<Int8>?, _ bonuses: Int, _ row: UnsafeMutablePointer<Int32>?, _ cells: Int) -> Int32 {
    precondition(m == 2 && count == 2 && bonuses == count && cells == 2)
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
        for (value, failure, expected): (Int32, Int32, Int?) in [
            (31, 0, 70), (Match.none, 0, nil), (31, 1, 101), (Match.none, 1, 101),
            (Match.none + 1, 0, 101), (.max, 0, 101)
        ] {
            (reply, trap) = (value, failure)
            // An exact name adds 40, and the two-letter name costs one.
            precondition(Match.score("ab", "ab") == expected)
        }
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
        print(label, "median ns", Int(times.sorted()[4]), "checksum", sum)
    }
}
#endif
