import CoreGraphics
import Foundation

// Windows.snapshot and WindowMoves.describe at e14a39d, with only the WindowServer calls
// replaced by their returned lists so both implementations see the very same snapshot.
enum Original {
    typealias WindowID = UInt32
    static func snapshot(_ info: NSArray, apps: Set<pid_t>) -> Snapshot {
        var alive = Set<WindowID>(), appWindows = Set<WindowID>(), owners = Set<pid_t>(), offscreen: [WindowID: pid_t] = [:], onScreen: [WindowID: pid_t] = [:]
        var outsiders = Set<pid_t>()
        var bounds: [WindowID: CGRect] = [:]
        let me = getpid()
        for row in info {
            guard let w = row as? NSDictionary,
                  let id = (w.object(forKey: kCGWindowNumber) as? NSNumber)?.uint32Value else { continue }
            alive.insert(id)
            guard (w.object(forKey: kCGWindowLayer) as? NSNumber)?.intValue == 0,
                  let pid = (w.object(forKey: kCGWindowOwnerPID) as? NSNumber)?.int32Value else { continue }
            let shown = (w.object(forKey: kCGWindowIsOnscreen) as? NSNumber)?.boolValue == true
            guard apps.contains(pid) else {
                if shown, pid != me { outsiders.insert(pid) }
                continue
            }
            appWindows.insert(id)
            owners.insert(pid)
            if let b = (w.object(forKey: kCGWindowBounds) as? NSDictionary).flatMap({ CGRect(dictionaryRepresentation: $0) }) {
                bounds[id] = b
            }
            if !shown { offscreen[id] = pid } else { onScreen[id] = pid }
        }
        return (alive, appWindows, owners, offscreen, onScreen, outsiders, bounds)
    }

    typealias Snapshot = (alive: Set<WindowID>, appWindows: Set<WindowID>, owners: Set<pid_t>, offscreen: [WindowID: pid_t],
                          onScreen: [WindowID: pid_t], outsiders: Set<pid_t>, bounds: [WindowID: CGRect])

    static func describe<T>(_ input: CFArray, _ take: ([String: Any], CGRect) -> T) -> [WindowID: T] {
        let list = input as? [[String: Any]] ?? []
        return Dictionary(list.compactMap { w in
            guard let id = (w[kCGWindowNumber as String] as? NSNumber)?.uint32Value,
                  let b = (w[kCGWindowBounds as String] as? NSDictionary).flatMap({ CGRect(dictionaryRepresentation: $0) }) else { return nil }
            return (id, take(w, b))
        }) { $1 }
    }
}
