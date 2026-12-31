// swiftc -O Sources/BaneySpacesCore/Geometry.swift scripts/bench-coverage.swift -o /tmp/coverage
// For the release path add -D BLOOD_LAUNCHER -I .build/launcher .build/launcher/liblauncher.a
import Foundation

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
                let runs = [2: 20000, 16: 400, 64: 15][count]!
                let times = (0..<9).map { _ -> Double in
                    let start = DispatchTime.now().uptimeNanoseconds
                    var hits = 0
                    for _ in 0..<runs {
                        if Geometry.covers(walls, area: area) { hits += 1 }
                    }
                    precondition(hits == (gap == 0 ? runs : 0))
                    return Double(DispatchTime.now().uptimeNanoseconds - start) / Double(runs)
                }
                print(count, "walls, gap", gap, "median ns/call", Int(times.sorted()[4]))
            }
        }
    }
}
