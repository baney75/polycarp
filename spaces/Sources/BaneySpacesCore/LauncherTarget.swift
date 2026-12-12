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
/// Match the original row or the newly indexed app, never a different fallback.
public struct LauncherReturn {
    public final class Ticket {
        fileprivate let target: LauncherTarget?
        fileprivate var reveal: Bool
        fileprivate init(_ target: LauncherTarget?, reveal: Bool) {
            self.target = target
            self.reveal = reveal
        }
    }

    private var pending: Ticket?
    public init() {}

    /// Repeated presses keep the first deadline and the latest modifier.
    public mutating func schedule(_ target: LauncherTarget?, reveal: Bool) -> Ticket? {
        if let pending {
            pending.reveal = reveal
            return nil
        }
        let ticket = Ticket(target, reveal: reveal)
        pending = ticket
        return ticket
    }

    public mutating func cancel() { pending = nil }

    /// The scan and its timeout race for a single action. Old timeouts cannot
    /// cancel a new ticket, even when the user types the same query again.
    public mutating func take<C: Collection>(from rows: C, timeout: Ticket? = nil) -> Bool?
        where C.Element == LauncherTarget {
        guard let ticket = pending, timeout == nil || ticket === timeout else { return nil }
        pending = nil
        guard let first = rows.first else { return nil }
        let appArrived = first.id.hasPrefix("app:") && ticket.target?.id.hasPrefix("app:") != true
        let wanted = appArrived ? first : ticket.target
        return wanted?.resolve(in: rows) == rows.startIndex ? ticket.reveal : nil
    }
}
