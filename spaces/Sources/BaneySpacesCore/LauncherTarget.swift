/// Match the result the person saw, even if a refresh reordered the list.
/// IDs can contain paths and URLs. Keep them out of the spoken label.
public struct LauncherTarget: Equatable {
    public enum State { case idle, working, failed }
    public let state: State
    public let id: String
    public let section: String
    public let title: String
    public let subtitle: String
    public let badge: String
    public let workspaces: [Int]

    public init(id: String, section: String, title: String, subtitle: String, badge: String, workspaces: [Int], state: State) {
        self.state = state
        self.id = id
        self.section = section
        self.title = title
        self.subtitle = subtitle
        self.badge = badge
        self.workspaces = workspaces
    }

    public var label: String {
        let places = workspaces.map { "Workspace \($0)" }
        let status = switch state {
        case .idle: ""
        case .working: "In progress"
        case .failed: "Failed"
        }
        let detail = badge == "⇥" ? "" : badge
        return ([title, subtitle, section] + places + [detail, detail == status ? "" : status])
            .filter { !$0.isEmpty }.joined(separator: ", ")
    }

    /// Never run a captured closure after its row disappeared or changed meaning.
    public func resolve<C: Collection>(in rows: C) -> C.Index? where C.Element == LauncherTarget {
        guard let i = rows.firstIndex(where: { $0.id == id }), rows[i].id.utf8.elementsEqual(id.utf8), rows[i] == self,
              !rows[rows.index(after: i)...].contains(where: { $0.id == id }) else { return nil }
        return i
    }
}

/// A cold search may acquire an app before its provisional web or file result.
/// Match the last press or the newly indexed app, never a different fallback.
public final class LauncherReturn {
    public final class Ticket {
        fileprivate var target: LauncherTarget?
        fileprivate var reveal: Bool
        fileprivate init(_ target: LauncherTarget?, reveal: Bool) {
            self.target = target
            self.reveal = reveal
        }
    }

    private var pending: Ticket?
    public init() {}

    /// Let a second press choose a different result without extending the wait.
    public func press(wait: Bool, target: @autoclosure () -> LauncherTarget?, reveal: Bool,
                      schedule: (Ticket) -> Void, perform: (Bool) -> Void) {
        guard wait else {
            cancel()
            perform(reveal)
            return
        }
        if let pending {
            pending.target = target()
            pending.reveal = reveal
            return
        }
        let ticket = Ticket(target(), reveal: reveal)
        pending = ticket
        schedule(ticket)
    }

    public func cancel() { pending = nil }

    /// The scan and its timeout race for a single action. Old timeouts cannot
    /// cancel a new ticket, even when the user types the same query again.
    public func finish<C: Collection>(from rows: C, selected: Int, timeout: Ticket? = nil,
                                      perform: (Bool) -> Void)
        where C.Element == LauncherTarget {
        guard let ticket = pending, timeout == nil || ticket === timeout else { return }
        pending = nil
        guard selected == 0, let first = rows.first else { return }
        let appArrived = first.id.hasPrefix("app:") && ticket.target?.id.hasPrefix("app:") != true
        let wanted = appArrived ? first : ticket.target
        guard wanted?.resolve(in: rows) == rows.startIndex else { return }
        perform(ticket.reveal)
    }
}

/// A query can recur while its first App Store request is still running.
public struct StoreSearch<Row> {
    public struct Ticket: Equatable { fileprivate let generation: UInt64 }
    private var generation: UInt64 = 0
    public private(set) var rows: [Row] = []
    public init() {}
    @discardableResult public mutating func begin() -> Ticket {
        generation &+= 1
        rows = []
        return Ticket(generation: generation)
    }
    public mutating func accept(_ results: [Row], for ticket: Ticket) -> Bool {
        guard ticket.generation == generation else { return false }
        rows = results
        return true
    }
}
