import Foundation

public enum LauncherScope: String, CaseIterable {
    case root, web, apps, files, install, remove, update, system, workspaces, keys

    /// Only the opening menu changes order. Typed matches keep their original precedence.
    public static func menu(empty: Bool) -> [Self] {
        empty ? [.apps, .files, .workspaces, .web, .keys, .system, .install, .update, .remove] : allCases.filter { $0 != .root }
    }

    public func section(empty: Bool) -> String {
        guard empty else { return "Menu" }
        switch self {
        case .install, .update, .remove, .system: return "Manage"
        default: return "Search"
        }
    }

    public var title: String {
        switch self {
        case .root: "Search"
        case .web: "Search the Web"
        case .apps: "Apps"
        case .files: "Files"
        case .install: "Install"
        case .remove: "Remove"
        case .update: "Update"
        case .system: "System"
        case .workspaces: "Workspaces"
        case .keys: "Shortcuts"
        }
    }
    public var symbol: String {
        switch self {
        case .root: "magnifyingglass"
        case .web: "globe"
        case .apps: "square.grid.2x2"
        case .files: "doc.text.magnifyingglass"
        case .install: "arrow.down.circle"
        case .remove: "trash"
        case .update: "arrow.triangle.2.circlepath"
        case .system: "gearshape"
        case .workspaces: "rectangle.split.3x3"
        case .keys: "keyboard"
        }
    }
    public var blurb: String {
        switch self {
        case .root: ""
        case .web: "Search a site or ask an agent"
        case .apps: "Open an app on this Mac"
        case .files: "Search your home folder and iCloud Drive by name"
        case .install: "Find apps on Homebrew and the App Store"
        case .remove: "Uninstall Homebrew apps"
        case .update: "Homebrew apps, macOS and Polycarp"
        case .system: "Lock, sleep or change appearance"
        case .workspaces: "Type ws, then an app, window title or number"
        case .keys: "Find a shortcut by key or action"
        }
    }
    public var placeholder: String {
        switch self {
        case .root: "Search apps, files and the web"
        case .files: "Search files and folders by name"
        case .web: "Search the web or type ? to ask"
        case .install: "Search for an app to install"
        case .workspaces: "Search by app, window title or number"
        case .keys: "Search by key or action"
        default: "Search \(title.lowercased())"
        }
    }
}

/// The footer reads one row's metadata without touching its icon or invoking its actions.
public protocol LauncherHintRow {
    var id: String { get }
    var state: LauncherTarget.State { get }
    var returnHint: String? { get }
    var alternateHint: String? { get }
    var reveal: URL? { get }
    var pendingQuit: BackgroundApps.LauncherRow? { get }
}

/// Key equivalents for the current selection. Help never changes which result will run.
public struct LauncherHints {
    public enum Tab: Equatable { case menu(LauncherScope), install, completion }

    public static func tab(for id: String) -> Tab? {
        if id.hasPrefix("scope:"), let scope = LauncherScope(rawValue: String(id.dropFirst("scope:".count))) {
            return .menu(scope)
        }
        if id == "find-install" { return .install }
        if id.hasPrefix("bang-pick:") { return .completion }
        return nil
    }

    public struct Hint {
        public let keys: [String]
        public let action: String
        public let accessibilityLabel: String

        init(_ keys: [String], _ spoken: String, _ action: String) {
            self.keys = keys
            self.action = action
            accessibilityLabel = "\(spoken), \(action)"
        }
    }

    public let primary: Hint?
    public let alternate: Hint?
    public let escape: Hint

    public init<Row: LauncherHintRow>(scope: LauncherScope, empty: Bool, items: [Row], selected: Int) {
        let item = items.indices.contains(selected) ? items[selected] : nil
        let action = item?.state == .working || item?.pendingQuit == .quit ? nil : item?.returnHint
        // A pending alternate still owns Command Return. It cannot fall through to a reveal.
        let alternate = item?.pendingQuit == .app ? "" : item?.alternateHint
        self.init(scope: scope, empty: empty, id: item?.id, action: action, alternate: alternate, reveal: item?.reveal)
    }

    public init(scope: LauncherScope, empty: Bool, id: String?, action: String? = "Open",
                alternate title: String? = nil, reveal: URL? = nil) {
        if !empty { escape = Hint(["esc"], "Escape", "Clear") }
        else if scope != .root { escape = Hint(["⌫", "esc"], "Delete or Escape", "Back") }
        else { escape = Hint(["esc"], "Escape", "Close") }
        guard let id else { primary = nil; alternate = nil; return }

        switch Self.tab(for: id) {
        case .menu: primary = Hint(["↩", "⇥"], "Return or Tab", "Open menu")
        case .install: primary = Hint(["↩", "⇥"], "Return or Tab", "Search Install")
        case .completion: primary = Hint(["↩", "⇥"], "Return or Tab", "Complete")
        case nil: primary = action.map { Hint(["↩"], "Return", $0) }
        }

        // An alternate command takes precedence even when it has no name.
        if let title { alternate = title.isEmpty ? nil : Hint(["⌘↩"], "Command Return", title) }
        else if let reveal, reveal.isFileURL { alternate = Hint(["⌘↩"], "Command Return", "Show in Finder") }
        else if let reveal, let scheme = reveal.scheme?.lowercased(), scheme == "http" || scheme == "https",
                let host = reveal.host, !host.isEmpty {
            alternate = Hint(["⌘↩"], "Command Return", "Open website")
        } else { alternate = nil }
    }
}
