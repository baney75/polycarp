import CoreGraphics
import Foundation

/// The layer-zero windows in one WindowServer sample, front to back. Keep the original
/// array so a front-window lookup can stop without bridging the rest of the dictionaries.
public struct WindowStack: Sequence, IteratorProtocol {
    private let records: NSArray
    private var index = 0

    public init(_ sample: CFArray?) { records = sample as NSArray? ?? [] }

    public mutating func next() -> WindowID? {
        while index < records.count {
            let record = records.object(at: index)
            index += 1
            guard let info = record as? NSDictionary,
                  (info.object(forKey: kCGWindowLayer) as? NSNumber)?.intValue == 0,
                  let number = info.object(forKey: kCGWindowNumber) as? NSNumber else { continue }
            return number.uint32Value
        }
        return nil
    }

    /// Prefer a window in sight. If they are all parked, keep the first one from this app.
    public func front(pid: pid_t, owner: (WindowID) -> pid_t?, preferring keep: (WindowID) -> Bool) -> WindowID? {
        var fallback: WindowID?
        for id in self where owner(id) == pid {
            if keep(id) { return id }
            if fallback == nil { fallback = id }
        }
        return fallback
    }
}
