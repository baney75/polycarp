import CoreGraphics

/// When tiling looks next. A look asked for sooner than the one pending takes its place; a later one waits for it, so a
/// slow retry never holds up a new window.
public enum TilingSoon {
    /// Whether a look due at `asked` replaces the one pending, due at `pending` (nil when none is).
    public static func replaces(pending: Double?, asked: Double) -> Bool { pending.map { asked < $0 } ?? true }
}

/// Deadlines survive a sooner, unrelated look. All times are system uptime in seconds.
public struct TilingRecovery {
    private var confirmations: [Double] = []
    private struct Retry {
        let target: CGRect?
        let attempt: Int
        let earliest: Double
        let due: Double
    }
    private var retries: [WindowID: Retry] = [:]

    public init() {}

    /// WindowServer can still show the old desktop at notification time. A newer transition
    /// replaces this sequence. There is no timer at rest.
    public mutating func transition(at now: Double) {
        confirmations = [0.016, 0.08, 0.25, 0.65].map { now + $0 }
    }

    public mutating func missed(_ id: WindowID, at now: Double, responsive: Bool, target: CGRect? = nil) {
        let n = min(3, (retries[id]?.attempt ?? 0) + 1)
        let earliest = now + [0.08, 0.4, 2][n - 1]
        retries[id] = Retry(target: target, attempt: n, earliest: earliest, due: responsive ? earliest : now + 5.1)
    }

    public mutating func answered(_ id: WindowID) { retries[id] = nil }

    /// A window leaving view ends its write budget. A pending read can itself make it appear away.
    public mutating func keep(_ facts: [TilingFacts]) {
        retries = retries.filter { id, retry in facts.contains { $0.id == id && (retry.target == nil || $0.here) } }
    }

    /// A close or move can replace an exhausted target before its cooldown ends.
    public mutating func deferWrite(_ move: TilingMove, at now: Double, responsive: @autoclosure () -> Bool) -> Bool {
        guard let retry = retries[move.id] else { return false }
        if let old = retry.target, !TilingEngine.near(old, move.to), responsive() { answered(move.id); return false }
        return waiting(move.id, at: now, responsive: responsive())
    }

    /// An activation or a successful scan may clear the app's timeout before the wake-up.
    public func waiting(_ id: WindowID, at now: Double, responsive: @autoclosure () -> Bool = false) -> Bool {
        guard let retry = retries[id], retry.due > now else { return false }
        return retry.earliest > now || !responsive()
    }

    /// After three consecutive failures, only a fresh external event can try again.
    public func next(after now: Double) -> Double? {
        var due = confirmations.first { $0 > now }
        for retry in retries.values where retry.due > now && retry.attempt < 3 {
            due = min(due ?? retry.due, retry.due)
        }
        return due.map { $0 - now }
    }
}
