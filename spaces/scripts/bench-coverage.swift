// swiftc -O Sources/BaneySpacesCore/Geometry.swift scripts/bench-coverage.swift -o /tmp/coverage
// For the release path add -D BLOOD_LAUNCHER -I .build/launcher .build/launcher/liblauncher.a
// To test the actual release call site, replace the archive argument with -D CHECK_DISPATCH.
import Foundation

#if CHECK_DISPATCH
// Link only these two symbols against the real generated header. Deliberately contradict
// Swift on valid codes, then require the Swift result on every invalid or trapped code.
private var reply: Int32 = 0
private var trap: Int32 = 0
@_cdecl("polycarp_covers")
func nativeAnswer(_ buffer: UnsafePointer<Double>?, _ n: Int) -> Int32 {
    precondition(n == 12 && buffer != nil)
    return reply
}
@_cdecl("blood_last_trap_code")
func lastTrap() -> Int32 { trap }

@main
enum CheckDispatch {
    static func main() {
        let area = CGRect(x: 0, y: 0, width: 2, height: 2)
        let left = CGRect(x: 0, y: 0, width: 1, height: 2)
        let right = left.offsetBy(dx: 1, dy: 0)
        for code: Int32 in [-1, 0, 1, 2] {
            for failure: Int32 in [0, 1] {
                (reply, trap) = (code, failure)
                let valid = failure == 0 && (code == 0 || code == 1)
                precondition(Geometry.covers([left, right], area: area) == (!valid || code == 1))
                precondition(Geometry.covers([left, left], area: area) == (valid && code == 1))
            }
        }
        print("Native dispatch and recovery passed")
    }
}
#else
@main
enum BenchCoverage {
    static func main() {
        let area = CGRect(x: 0, y: 0, width: 1024, height: 768)
        for count in [2, 16, 64] {
            for gap in [0, 1] {
                // Irregular overlapping edges force a cell grid to examine both dimensions.
                var walls = (1..<(count - 1)).map { i in
                    CGRect(x: i * 7, y: i * 5, width: 384, height: 400)
                }
                walls += [CGRect(x: 0, y: 0, width: 512, height: 768),
                          CGRect(x: 512 + gap, y: 0, width: 512, height: 768)]
                measure(walls, area, gap, "overlap")
                guard count > 2 else { continue }
                // Every column needs all its rows. Only the last tile can leave a hole.
                let side = count == 16 ? 4 : 8
                let w = 1024 / side, h = 768 / side
                var grid: [CGRect] = []
                for i in 0..<count {
                    grid.append(CGRect(x: (i % side) * w, y: (i / side) * h,
                                       width: w - (i == count - 1 ? gap : 0), height: h))
                }
                measure(grid, area, gap, "mosaic")
            }
        }
    }

    private static func measure(_ walls: [CGRect], _ area: CGRect, _ gap: Int, _ label: String) {
        let runs = [2: 20000, 16: 400, 64: 15][walls.count]!
        let times = (0..<9).map { _ -> Double in
            let start = DispatchTime.now().uptimeNanoseconds
            var hits = 0
            for _ in 0..<runs {
                if Geometry.covers(walls, area: area) { hits += 1 }
            }
            precondition(hits == (gap == 0 ? runs : 0))
            return Double(DispatchTime.now().uptimeNanoseconds - start) / Double(runs)
        }
        print(label, walls.count, "walls, gap", gap, "median ns/call", Int(times.sorted()[4]))
    }
}
#endif
