import Foundation

/// Which write a window's frame came from last (spec/tiling-speed.md R-TS4): a settle reports only the windows whose
/// latest write is its own, since a newer look may take a window while an older settle still watches it.
public struct TilingWrites: Equatable, Sendable {
    private var serial = 0
    private var confirmed: [WindowID: Int] = [:]
    private var latest: [WindowID: Int] = [:]

    public init() {}

    /// A write of `ids` starts; its number.
    public mutating func wrote(_ ids: Set<WindowID>) -> Int {
        serial += 1
        for id in ids { latest[id] = serial; confirmed[id] = serial }
        return serial
    }

    /// Of `ids`, the ones write `serial` still holds.
    public func own(_ ids: Set<WindowID>, _ serial: Int) -> Set<WindowID> { ids.filter { latest[$0] == serial } }

    /// Write `serial`'s settle reported or gave up: it holds its windows no longer.
    public mutating func done(_ ids: Set<WindowID>, _ serial: Int, confirming: Set<WindowID> = []) {
        for id in own(ids, serial) {
            latest[id] = nil
            if !confirming.contains(id) { confirmed[id] = nil }
        }
    }

    /// Three quick samples precede the more widely spaced tail for slow apps.
    public static func settleDelay(_ look: Int) -> Double { look < 3 ? 0.016 : 0.035 }

    /// Remember individual successes while slower siblings are still animating.
    public struct Settle {
        public private(set) var reached: Set<WindowID> = []
        public private(set) var looks = 0
        private var last: [WindowID: CGRect] = [:]
        private var still = 0

        public init() {}

        public mutating func ready(_ now: [WindowID: CGRect], complete: Bool,
                                   from: [WindowID: CGRect], targets: [WindowID: CGRect]) -> Bool {
            var exact = true, partial = true
            for (id, frame) in now {
                guard let target = targets[id] else { continue }
                if TilingEngine.near(frame, target) { reached.insert(id); continue }
                exact = false
                if let start = from[id], TilingEngine.missedPosition(from: start, to: target, now: frame) { continue }
                partial = false
            }
            still = now == last ? still + 1 : 0
            last = now
            looks += 1
            // A recognized dropped position is safe to retry early. Let an unknown intermediate finish.
            return looks >= 11 || complete && (exact || still >= (partial ? 2 : 4))
        }
    }

    /// Some apps report the requested frame for one draw, then shrink again with no event.
    public static let checks: [Double] = [0.08, 0.25]

    public mutating func cancelConfirmation(_ id: WindowID) { confirmed[id] = nil }

    public mutating func needsLook(_ ids: Set<WindowID>, _ serial: Int, final: Bool, allowed: Bool,
                                   targets: [WindowID: CGRect], read: (Set<WindowID>) -> [WindowID: CGRect]) -> Bool {
        let current = ids.filter { confirmed[$0] == serial }
        if final || !allowed { for id in current { confirmed[id] = nil } }
        guard allowed else { return false }
        let check = current.intersection(targets.keys)
        guard !check.isEmpty else { return false }
        return read(check).contains { id, frame in
            guard check.contains(id), let target = targets[id] else { return false }
            return TilingEngine.shrank(frame, below: target)
        }
    }
}
