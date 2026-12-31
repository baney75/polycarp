import Foundation

/// Only one optional title refresh per app can be outstanding. This backoff never
/// prevents a workspace scan, a focus change or a frame write (and vice versa,
/// an optional answer cannot clear a timeout on a real window operation).
public struct AXDetailReads {
    private var pending = Set<Int32>()
    private var bench = AXBench(waits: [1, 5, 30])
    public init() {}

    public mutating func begin(_ pid: Int32, now: Date) -> Bool {
        !bench.isBenched(pid, now: now) && pending.insert(pid).inserted
    }

    public mutating func end(_ pid: Int32, timedOut: Bool, now: Date) {
        pending.remove(pid)
        if timedOut { bench.missed(pid, age: nil, now: now) } else { bench.answered(pid) }
    }

    public mutating func keep(_ alive: Set<Int32>) { bench.keep(alive) }
    public mutating func clear() { bench.clear() }
}

/// Apps that didn't answer Accessibility, and when to ask them again. A hung app costs a full timeout on every call, so
/// each miss in a row waits longer (5 s, 30 s, 2 min, 10 min) and a frozen app costs a timeout rarely.
///
/// Only a miss by an app that was free to be asked counts. One that lands while its app is already benched (a call
/// already on its way, or one that doesn't look at the bench) is the same hang seen again. Until 2026-11-24 those counted,
/// and said nothing in trace.log: a read every 15 s that kept missing (the bar's status items) reached the 10 minute wait
/// in four misses and started it again each time, so a scan never got to ask. trace.log that day: Word launched at
/// 22:14:17, one 5 s bench at 22:14:18, no line after it, and at 22:22:07 its window still had no workspace.
///
/// An app in its first minute is starting, not hung: each miss waits the shortest time and none add up. Word and Excel
/// time out while they load; 30 s for the second miss left their first window unplaced long after they were ready.
public struct AXBench: Equatable, Sendable {
    /// Seconds benched after each miss in a row by an app past `starting`; the last repeats.
    public static let hung: [TimeInterval] = [5, 30, 120, 600]
    /// How long after its launch an app counts as still starting.
    public static let starting: TimeInterval = 60

    /// This bench's waits (`hung` unless its reads are cheap enough to ask sooner).
    private let waits: [TimeInterval]
    private var strikes: [Int32: Int] = [:]
    private struct Backoff: Equatable, Sendable {
        let until: Date
        var listOnly: Bool
    }
    private var backoffs: [Int32: Backoff] = [:]
    // A list retry is permission for one background AXWindows call only. It never
    // removes or replaces the deadline for frame writes and other AX operations.
    private struct ListMiss: Equatable, Sendable {
        var due: Date?
        var activated = false
        var fromLookup = false
    }
    private var lists: [Int32: ListMiss] = [:]
    private var inFlight: [Int32: UInt64] = [:]
    private var serial: UInt64 = 0

    public init(waits: [TimeInterval] = Self.hung) { self.waits = waits }

    /// Check without consuming a retry. A switch or an older scan can still delay dispatch.
    public func canList(_ pid: Int32, now: Date) -> Bool {
        guard inFlight[pid] == nil else { return false }
        return (lists[pid]?.due ?? backoffs[pid]?.until ?? .distantPast).timeIntervalSince(now) <= 0
    }

    /// Claim the retry immediately before the AX call. An answer from before wake
    /// or process exit must never complete a newer attempt for the same PID.
    public mutating func beginList(_ pid: Int32, now: Date) -> UInt64? {
        guard canList(pid, now: now) else { return nil }
        if let wait = backoffs[pid], wait.until.timeIntervalSince(now) <= 0 { backoffs[pid] = nil }
        serial &+= 1
        inFlight[pid] = serial
        lists[pid]?.due = nil
        return serial
    }

    /// Ordinary failures use the process backoff, even during a pending list retry.
    @discardableResult
    public mutating func missed(_ pid: Int32, age: TimeInterval?, now: Date) -> TimeInterval {
        backOff(pid, age: age, now: now, listOnly: false)
    }

    private mutating func backOff(_ pid: Int32, age: TimeInterval?, now: Date, listOnly: Bool) -> TimeInterval {
        if let wait = backoffs[pid], wait.until > now {
            if !listOnly { backoffs[pid]?.listOnly = false }
            return wait.until.timeIntervalSince(now)
        }
        let young = age.map { $0 >= 0 && $0 < Self.starting } ?? false
        let n = young ? 0 : strikes[pid, default: 0]
        if !young { strikes[pid] = n + 1 }
        let delay = waits[min(n, waits.count - 1)]
        backoffs[pid] = Backoff(until: now.addingTimeInterval(delay), listOnly: listOnly)
        return delay
    }

    /// Returns nil for a duplicate or expired scan. Unticketed list reads (for
    /// example a focus lookup) cannot complete the scan's outstanding probe.
    @discardableResult
    public mutating func missed(_ pid: Int32, age: TimeInterval?, now: Date,
                                windowListTimeout: Bool, request: UInt64? = nil) -> TimeInterval? {
        if let request {
            guard inFlight[pid] == request else { return nil }
            inFlight[pid] = nil
            // A definite refusal ends the timeout episode, including an activation
            // queued while this request was still in flight.
            if !windowListTimeout { lists[pid] = nil }
        }
        if windowListTimeout {
            if lists[pid] == nil {
                lists[pid] = ListMiss(due: now.addingTimeInterval(UnplacedWindows.firstRetry), fromLookup: request == nil)
                return UnplacedWindows.firstRetry
            }
            // A focus lookup may be the only caller. Back off further lookups
            // without consuming the targeted retry reserved for a ticketed list.
            if request == nil, let state = lists[pid], state.fromLookup, let due = state.due, due.timeIntervalSince(now) <= 0 {
                return backOff(pid, age: age, now: now, listOnly: true)
            }
            // A first timeout from another read can have armed a prompt retry
            // during this scan. An activation during a probe still counts its failure.
            guard request != nil, lists[pid]?.due == nil || lists[pid]?.activated == true else { return nil }
        }
        return backOff(pid, age: age, now: now, listOnly: windowListTimeout)
    }

    /// Activation can arrive before the frontmost PID changes. Ask its owner explicitly.
    public mutating func activated(_ pid: Int32) -> Bool {
        guard let state = lists[pid], !state.activated else { return false }
        // A running scan already owns the queue. A success discards this request.
        // A miss leaves it due for scheduleRetry() as soon as the scan lands.
        lists[pid] = ListMiss(due: .distantPast, activated: true)
        return inFlight[pid] == nil
    }

    /// A successful frame write alone cannot vouch for a missing window list.
    @discardableResult
    public mutating func answered(_ pid: Int32, request: UInt64? = nil) -> Bool {
        if let request {
            guard inFlight[pid] == request else { return false }
            inFlight[pid] = nil
            lists[pid] = nil
            // A targeted list probe can succeed while an unrelated AX call is
            // still backing off. Keep its deadline and strike count intact.
            if backoffs[pid]?.listOnly == false { return true }
        } else if lists[pid] != nil || backoffs[pid] != nil { return false }
        strikes[pid] = nil
        backoffs[pid] = nil
        return true
    }

    /// Whether to leave the app alone now.
    public mutating func isBenched(_ pid: Int32, now: Date) -> Bool {
        if let list = lists[pid], inFlight[pid] != nil || list.due.map({ $0 > now }) == true { return true }
        guard let t = backoffs[pid]?.until else { return false }
        if t.timeIntervalSince(now) <= 0 { backoffs[pid] = nil; return false }
        return true
    }

    /// When the first benched app may be asked again.
    public func nextReturn(after now: Date) -> Date? { backoffs.values.lazy.map(\.until).filter { $0 > now }.min() }

    /// A pending list retry can beat the ordinary timer floor. Other calls keep the original limits.
    public func retryDelay(now: Date, waiting: Set<Int32> = [], floor: TimeInterval = 0.3, ceiling: TimeInterval = 5.5) -> TimeInterval {
        var delay = nextReturn(after: now).map { min(ceiling, max(floor, $0.timeIntervalSince(now) + 0.05)) } ?? ceiling
        // A slow neighbor may have kept the scan in flight past this owner's deadline.
        for pid in waiting where lists[pid] != nil && inFlight[pid] == nil {
            let remaining = (lists[pid]?.due ?? backoffs[pid]?.until)?.timeIntervalSince(now) ?? 0
            delay = min(delay, max(0, remaining) + 0.01)
        }
        return delay
    }

    /// Every app asked again at once: after the Mac wakes, an app that missed while it slept isn't hung (`Spaces.didWake`).
    public mutating func clear() {
        strikes = [:]
        backoffs = [:]
        lists = [:]
        inFlight = [:]
    }

    /// Forgets apps that quit.
    public mutating func keep(_ alive: Set<Int32>) {
        strikes = strikes.filter { alive.contains($0.key) }
        backoffs = backoffs.filter { alive.contains($0.key) }
        lists = lists.filter { alive.contains($0.key) }
        inFlight = inFlight.filter { alive.contains($0.key) }
    }

    /// The trace line for an app newly benched. It names the call and the error, so a miss can be told apart: a timeout
    /// (-25204) is an app too slow or hung, anything else is not a hang (2026-11-17: Ghostty and Terminal answered in
    /// under 65 ms when asked from outside, yet one Polycarp process benched both for 3 hours, and the line said only
    /// "didn't answer").
    public static func missLine(app: String, pid: Int32, call: String, error: Int32, delay: TimeInterval) -> String {
        String(format: "accessibility: %@ (pid %d) didn't answer (%@: %@); asked again in %.1fs", app, pid, call, errorName(error), delay)
    }

    /// An AXError's number with its name, for the trace. 0 is a call that succeeded with an answer of the wrong kind.
    public static func errorName(_ code: Int32) -> String {
        let names: [Int32: String] = [
            0: "answer of the wrong kind", -25200: "failure", -25201: "illegal argument", -25202: "invalid element",
            -25203: "invalid observer", -25204: "cannot complete (timeout)", -25205: "attribute unsupported",
            -25206: "action unsupported", -25207: "notification unsupported", -25208: "not implemented",
            -25209: "notification already registered", -25210: "notification not registered", -25211: "API disabled",
            -25212: "no value", -25213: "parameterized attribute unsupported", -25214: "not enough precision",
        ]
        return "\(code) \(names[code] ?? "unknown")"
    }
}
