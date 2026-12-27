import AppKit
import CPolycarpBlood
import CoreGraphics
import Foundation

@main struct CheckRecords {
    // The comparison executable is single threaded. Count only read() falling back,
    // not the independent reference decode of the same input.
    static var fallbacks = 0
    struct Place: Equatable {
        let pid: Int32, shown: Bool, frame: CGRect
    }

    // The old collectors returned sets and dictionaries. Check order independently, before the projection.
    static func compare(_ list: CFArray, desktop: Bool, apps: Set<Int32>, originalFirst: Bool,
                        times: inout [[UInt64]]) {
        func timed<T>(_ mode: Int, _ body: () -> T) -> T {
            let start = DispatchTime.now().uptimeNanoseconds
            let result = body()
            times[mode].append(DispatchTime.now().uptimeNanoseconds - start)
            return result
        }
        func pair<A, B>(_ original: () -> A, _ production: () -> B) -> (A, B) {
            if originalFirst { return (timed(0, original), timed(1, production)) }
            let b = timed(1, production)
            return (timed(0, original), b)
        }
        let before = fallbacks
        defer { precondition(fallbacks == before, "Blood comparison used the Swift fallback") }
        let n = CFArrayGetCount(list)
        var expected: [UInt32: Place] = [:]
        if desktop {
            let (old, new) = pair({ Original.snapshot(list as NSArray, apps: apps) },
                                  { WindowRecords.snapshot(list, apps: apps) })
            let complete = old.alive.count == n && old.bounds.count == old.appWindows.count
            precondition(new.complete == complete && complete)
            precondition(old.alive == new.alive && old.appWindows == new.appWindows && old.owners == new.owners &&
                         old.offscreen == new.offscreen && old.onScreen == new.onScreen &&
                         old.outsiders == new.outsiders && old.bounds == new.bounds)
            // Validate every layer-zero owner, including apps outside the production filter.
            let owners = Set((list as NSArray).compactMap { (($0 as! NSDictionary)[kCGWindowOwnerPID] as? NSNumber)?.int32Value })
            let all = Original.snapshot(list as NSArray, apps: owners)
            for (id, bounds) in all.bounds {
                expected[id] = Place(pid: all.onScreen[id] ?? all.offscreen[id]!, shown: all.onScreen[id] != nil, frame: bounds)
            }
        } else {
            let (old, new) = pair({
                Original.describe(list) { w, b in
                    Place(pid: (w[kCGWindowOwnerPID as String] as! NSNumber).int32Value,
                          shown: (w[kCGWindowIsOnscreen as String] as? Bool) == true, frame: b)
                }
            }, { WindowRecords.describe(list, Place.init) })
            precondition((new != nil) == (old.count == n) && new == old)
            expected = old
        }
        let ids = (list as NSArray).map { (($0 as! NSDictionary)[kCGWindowNumber] as! NSNumber).uint32Value }
        for decoder in [WindowRecords.native, WindowRecords.compatible] {
            var index = 0
            let complete = decoder(list, desktop) { id, pid, shown, frame in
                precondition(ids[index] == id)
                if let place = expected[id] {
                    precondition(pid == place.pid && shown == place.shown && frame == place.frame)
                } else {
                    precondition(desktop && pid == nil && !shown && frame == nil)
                }
                index += 1
            }
            precondition(complete && index == n)
        }
    }

    static func main() {
        let missing = CommandLine.arguments.contains("--missing")
        precondition((WindowRecords.Library.bundled == nil) == missing)
        let hidden: [String: Any] = [kCGWindowNumber as String: 1, kCGWindowOwnerPID as String: 88,
            kCGWindowLayer as String: 0, kCGWindowBounds as String: CGRect(x: -31, y: 6, width: 540, height: 201).dictionaryRepresentation]
        var shown = hidden, overlay = hidden, minimized = hidden
        shown[kCGWindowNumber as String] = UInt32.max
        shown[kCGWindowIsOnscreen as String] = true
        overlay[kCGWindowNumber as String] = 2
        overlay[kCGWindowLayer as String] = -1
        minimized[kCGWindowNumber as String] = 3
        minimized[kCGWindowIsOnscreen as String] = false
        let list = [hidden, overlay, shown, minimized] as CFArray
        for desktop in [true, false] {
            precondition(!WindowRecords.read(nil, desktop: desktop) { _, _, _, _ in preconditionFailure() })
            precondition(WindowRecords.read([] as CFArray, desktop: desktop) { _, _, _, _ in preconditionFailure() })
            for duplicate in [[hidden, hidden], [overlay, shown, overlay]] {
                let batch = duplicate as CFArray
                precondition(!WindowRecords.native(batch, desktop: desktop) { _, _, _, _ in preconditionFailure() })
                precondition(!WindowRecords.compatible(batch, desktop: desktop) { _, _, _, _ in preconditionFailure() })
                precondition(!WindowRecords.read(batch, desktop: desktop) { _, _, _, _ in preconditionFailure() })
            }
            let invalidBounds: [Any] = ["bad", true, Double.infinity, Double.nan, -1]
            let malformed: [(CFString, Any?)] = invalidBounds.map { width in
                (kCGWindowBounds, ["X": 0, "Y": 0, "Width": width, "Height": 42] as [String: Any])
            }
            for (key, value) in malformed + [(kCGWindowOwnerPID, nil), (kCGWindowOwnerPID, "bad"),
                (kCGWindowOwnerPID, -1), (kCGWindowOwnerPID, true), (kCGWindowNumber, 0), (kCGWindowNumber, -1),
                (kCGWindowLayer, nil), (kCGWindowLayer, 1.5), (kCGWindowIsOnscreen, "true"),
                (kCGWindowBounds, nil), (kCGWindowBounds, ["X": 3]), (kCGWindowBounds, "bad")] {
                let valid = desktop ? hidden : overlay
                var invalid = valid
                invalid[kCGWindowNumber as String] = 4
                invalid[key as String] = value
                let partial = [valid, invalid] as CFArray
                precondition(!WindowRecords.native(partial, desktop: desktop) { _, _, _, _ in preconditionFailure() })
                precondition(!WindowRecords.read(partial, desktop: desktop) { _, _, _, _ in preconditionFailure() })
                precondition(WindowRecords.describe(partial, Place.init) == nil)
            }
            let before = fallbacks
            var seen = [UInt32]()
            precondition(WindowRecords.read(list, desktop: desktop) { id, _, _, _ in seen.append(id) })
            precondition(seen == [1, 2, UInt32.max, 3])
            precondition(fallbacks - before == (missing ? 1 : 0))
            if !missing {
                var times = [[UInt64](), [UInt64]()]
                compare(list, desktop: desktop, apps: [88], originalFirst: true, times: &times)
            }
        }
        if missing { return }
        let library = WindowRecords.Library.bundled!
        var image = Dl_info()
        precondition(dladdr(unsafeBitCast(library.decode, to: UnsafeRawPointer.self), &image) != 0)
        let expected = Bundle.main.privateFrameworksURL!.appendingPathComponent("libPolycarpBlood.dylib")
        precondition(String(cString: image.dli_fname) == expected.path)
        var keys = WindowRecords.keys, row = polycarp_Row()
        withExtendedLifetime(list) {
            precondition(library.decode(0, &keys, false, &row, 1) == -1)
            precondition(library.decode(WindowRecords.address(list), &keys, false, &row, 0) == -2)
        }
        precondition(library.trap() == 0)
        guard CommandLine.arguments.contains("--live") else { return }
        for run in 1...2 { benchmark(run) }
    }

    static func benchmark(_ run: Int) {
        let apps = Set(NSWorkspace.shared.runningApplications.filter { app in
            !app.isTerminated && (app.activationPolicy == .regular ||
                (app.activationPolicy == .accessory && app.bundleIdentifier == "com.valvesoftware.steam.helper"))
        }.map(\.processIdentifier))
        let all = CGWindowListCopyWindowInfo(.optionAll, 0)! as NSArray
        let windows = (all as! [NSDictionary]).filter { ($0[kCGWindowLayer] as? NSNumber)?.intValue == 0 }
        let names = windows.map { ($0[kCGWindowOwnerName] as? String ?? "").lowercased() }
        let special = ["steam", "t3 code"].compactMap { name in names.firstIndex { $0.contains(name) } }
        print("run", run, "Steam and T3 Code layer-zero owners present:", special.count, "of 2")
        let ids = (special + windows.indices.filter { !special.contains($0) }).prefix(6)
        var raw = ids.map { UnsafeRawPointer(bitPattern: UInt((windows[$0][kCGWindowNumber] as! NSNumber).uint32Value)) }
        precondition(!raw.isEmpty)
        let selected = CFArrayCreate(nil, &raw, raw.count, nil)!
        for desktop in [true, false] {
            var count = 0, times = [[UInt64](), [UInt64]()]
            for i in 0..<200 {
                let list = desktop ? CGWindowListCopyWindowInfo(.optionAll, 0)! : CGWindowListCreateDescriptionFromArray(selected)!
                precondition(CFArrayGetCount(list) > 0)
                compare(list, desktop: desktop, apps: apps, originalFirst: i.isMultiple(of: 2), times: &times)
                count += CFArrayGetCount(list)
            }
            let stats = times.map { values in [99, 179, 197].map { values.sorted()[$0] } }
            print(desktop ? "desktop" : "targeted", count, "records, original and Blood p50/p90/p99 ns", stats)
            guard stats[1][0] < stats[0][0], stats[1][1] < stats[0][1] else {
                fatalError("No repeatable median and p90 gain. Keep the Swift reader.")
            }
        }
    }
}
