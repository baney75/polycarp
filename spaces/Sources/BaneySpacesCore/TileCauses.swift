import Foundation

/// What a tiling look answers, and the timing.log line each answer writes (spec/tiling-speed.md R-TS1, R-TS2). Times
/// are seconds on the system uptime clock, which key events and `ProcessInfo.systemUptime` share.
public struct TileCauses: Equatable, Sendable {
    public enum Kind: String, CaseIterable, Sendable {
        case key, new, close
        case `switch`
    }

    public struct Cause: Equatable, Sendable {
        public var kind: Kind
        public var at: Double
        /// The app a `new` window belongs to.
        public var pid: Int32?
        /// The workspace a `close` window left, or the one a `switch` goes to.
        public var workspace: Int?

        public init(_ kind: Kind, at: Double, pid: Int32? = nil, workspace: Int? = nil) {
            (self.kind, self.at, self.pid, self.workspace) = (kind, at, pid, workspace)
        }
    }

    /// A frame a look asks for: the window's app, its workspace, and whether the last look had the window at all.
    public struct Wrote: Equatable, Sendable {
        public var pid: Int32
        public var workspace: Int
        public var new: Bool

        public init(pid: Int32, workspace: Int, new: Bool) { (self.pid, self.workspace, self.new) = (pid, workspace, new) }
    }

    /// How long a cause waits for a look to answer it; a switch's look comes right after it or not at all.
    public static let keep = 3.0, switchKeep = 1.0

    public private(set) var pending: [Cause] = []

    public init() {}

    /// Stale causes leave as each comes, so a day of switches with nothing tiling keeps none.
    public mutating func add(_ cause: Cause) {
        prune(now: cause.at)
        // Only the last switch ends in sight: an earlier one has no look of its own left to come.
        if cause.kind == .switch { pending.removeAll { $0.kind == .switch } }
        pending.append(cause)
    }

    /// A look with `shown` in sight that asked for `wrote`: a switch to a workspace in sight that it wrote nothing on had
    /// its look, which had nothing to do. It leaves with no line, so no later write answers it.
    public mutating func looked(shown: Set<Int>, wrote: [Wrote]) {
        pending.removeAll { c in
            guard c.kind == .switch, let n = c.workspace, shown.contains(n) else { return false }
            return !wrote.contains { $0.workspace == n }
        }
    }

    private mutating func prune(now: Double) {
        pending.removeAll { now - $0.at > ($0.kind == .switch ? Self.switchKeep : Self.keep) }
    }

    /// The causes a look at `now` answers by asking for `wrote` (or, with `focus`, by moving the focus alone), taken off
    /// the list. Causes no look answered in time leave it with no answer.
    public mutating func answer(now: Double, wrote: [Wrote], focus: Bool = false) -> [Cause] {
        prune(now: now)
        var answered: [Cause] = []
        pending.removeAll { c in
            let yes: Bool
            switch c.kind {
            case .key: yes = focus || !wrote.isEmpty
            case .switch: yes = c.workspace.map { n in wrote.contains { $0.workspace == n } } ?? !wrote.isEmpty
            case .new: yes = wrote.contains { $0.new && $0.pid == c.pid }
            case .close: yes = wrote.contains { $0.workspace == c.workspace }
            }
            if yes { answered.append(c) }
            return yes
        }
        return answered
    }

    /// How many looks wait for a window not drawn yet when no `new` cause of its app is pending.
    public static let lateLooks = 4

    /// How long `waitForLate` waits before checking again: one frame (16 ms) while a new window is still compositing,
    /// then stepping back to 50 ms and 100 ms so a stuck window never spins.
    public static func lateWait(looks: Int) -> Double {
        looks < 6 ? 0.016 : looks < 10 ? 0.05 : 0.1
    }

    /// Whether a `new` cause of `pid` is pending at `now`, younger than `keep`.
    public func waitsForNew(pid: Int32, now: Double) -> Bool {
        pending.contains { $0.kind == .new && $0.pid == pid && now - $0.at <= Self.keep }
    }

    /// R-TS13: whether a look waits again for a window of `pid` not drawn yet, after `looks` looks waited for it.
    public func keepsWaiting(pid: Int32, looks: Int, now: Double) -> Bool {
        looks < Self.lateLooks || waitsForNew(pid: pid, now: now)
    }

    /// `1795726000 tile=key looked=4 asked=21 landed=140 moves=3`, each mark in ms from the cause; `landed=-` when the
    /// settle never reported.
    public static func line(epoch: Int, _ c: Cause, looked: Double, asked: Double, landed: Double?, moves: Int) -> String {
        func ms(_ t: Double) -> String { String(max(0, Int(((t - c.at) * 1000).rounded()))) }
        return "\(epoch) tile=\(c.kind.rawValue) looked=\(ms(looked)) asked=\(ms(asked)) landed=\(landed.map(ms) ?? "-") moves=\(moves)"
    }
}
