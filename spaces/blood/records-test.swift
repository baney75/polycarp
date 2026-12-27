import CPolycarpBlood
import Foundation
import CoreGraphics

// Compare both paths on exactly the same immutable WindowServer data, without window titles.
@main struct CheckRecords {
    struct Record: Equatable {
        let id: UInt32, pid: Int32?, shown: Bool, frame: CGRect?
    }

    static func read(_ list: CFArray, desktop: Bool, native: Bool) -> [Record] {
        var records: [Record] = []
        func collect(_ id: UInt32, _ pid: Int32?, _ shown: Bool, _ frame: CGRect?) {
            records.append(Record(id: id, pid: pid, shown: shown, frame: frame))
        }
        if native {
            precondition(WindowRecords.native(list, desktop: desktop, visit: collect))
        } else {
            WindowRecords.compatible(list, desktop: desktop, visit: collect)
        }
        return records
    }

    static func main() {
        let valid: [String: Any] = [kCGWindowNumber as String: 1, kCGWindowOwnerPID as String: 88,
            kCGWindowLayer as String: -1, kCGWindowBounds as String: CGRect(x: -31, y: 6, width: 540, height: 201).dictionaryRepresentation]
        if CommandLine.arguments.contains("--missing") {
            precondition(WindowRecords.Library.bundled == nil)
            var seen = 0
            WindowRecords.read([valid] as CFArray, desktop: false) { _, _, _, _ in seen += 1 }
            precondition(seen == 1)
            return
        }
        guard let library = WindowRecords.Library.bundled else { fatalError("Bundled Blood reader failed to load") }
        var image = Dl_info()
        precondition(dladdr(unsafeBitCast(library.decode, to: UnsafeRawPointer.self), &image) != 0)
        let expected = Bundle.main.privateFrameworksURL!.appendingPathComponent("libPolycarpBlood.dylib")
        precondition(String(cString: image.dli_fname) == expected.path)
        var keys = WindowRecords.keys
        let empty = [] as CFArray
        precondition(!WindowRecords.read(nil, desktop: true) { _, _, _, _ in preconditionFailure() })
        precondition(WindowRecords.read(empty, desktop: true) { _, _, _, _ in preconditionFailure() })
        precondition(read(empty, desktop: false, native: true).isEmpty)
        var hidden = valid
        hidden[kCGWindowLayer as String] = 0
        var shown = hidden
        shown[kCGWindowNumber as String] = UInt32.max
        shown[kCGWindowIsOnscreen as String] = true
        let batch = [hidden, valid, shown] as CFArray
        for desktop in [true, false] {
            precondition(read(batch, desktop: desktop, native: true) == read(batch, desktop: desktop, native: false))
        }
        var missingPID = hidden
        missingPID[kCGWindowOwnerPID as String] = nil
        for invalid in [missingPID, [:], [kCGWindowNumber as String: 0], [kCGWindowNumber as String: -1]] {
            let broken = [hidden, invalid] as CFArray
            precondition(!WindowRecords.native(broken, desktop: true) { _, _, _, _ in preconditionFailure() })
            precondition(!WindowRecords.read(broken, desktop: true) { _, _, _, _ in })
        }
        var bad = valid
        bad[kCGWindowOwnerPID as String] = "invalid"
        let partial = [valid, bad] as CFArray
        var seen: [UInt32] = []
        precondition(!WindowRecords.native(partial, desktop: false) { id, _, _, _ in seen.append(id) })
        precondition(seen.isEmpty)
        WindowRecords.read(partial, desktop: false) { id, _, _, _ in seen.append(id) }
        precondition(seen == [1, 1])
        let list = [valid] as CFArray
        precondition(read(list, desktop: true, native: true) == [Record(id: 1, pid: nil, shown: false, frame: nil)])
        precondition(read(list, desktop: false, native: true) == read(list, desktop: false, native: false))
        var row = polycarp_Row()
        withExtendedLifetime(list) {
            precondition(library.decode(0, &keys, false, &row, 1) == -1)
            precondition(library.decode(WindowRecords.address(list), &keys, false, &row, 0) == -2)
        }
        precondition(library.trap() == 0)
        guard CommandLine.arguments.contains("--live") else { return }
        let all = CGWindowListCopyWindowInfo(.optionAll, 0)!
        let ids = read(all, desktop: true, native: false).filter { $0.pid != nil }.prefix(6)
        precondition(!ids.isEmpty)
        var raw = ids.map { UnsafeRawPointer(bitPattern: UInt($0.id)) }
        let selected = CFArrayCreate(nil, &raw, raw.count, nil)!
        for desktop in [true, false] {
            var count = 0, times = [[UInt64](), [UInt64]()]
            for i in 0..<200 {
                let sample = desktop ? CGWindowListCopyWindowInfo(.optionAll, 0)! : CGWindowListCreateDescriptionFromArray(selected)!
                func measure(_ mode: Int) -> [Record] {
                    let start = DispatchTime.now().uptimeNanoseconds
                    let rows = read(sample, desktop: desktop, native: mode == 1)
                    times[mode].append(DispatchTime.now().uptimeNanoseconds - start)
                    return rows
                }
                let first = measure(i % 2)
                precondition(first == measure(1 - i % 2))
                count += first.count
            }
            precondition(count > 0)
            print(desktop ? "desktop" : "targeted", count, "records, Swift and Blood p50/p90/p99 ns",
                  times.map { values in [99, 179, 197].map { values.sorted()[$0] } })
        }
    }
}
