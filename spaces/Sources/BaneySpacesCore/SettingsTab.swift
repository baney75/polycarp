import Foundation

/// The sidebar and launcher use the same names. A bare alias offers a row alongside
/// normal results. An explicit "settings …" search goes straight to the matching panes.
public enum SettingsTab: String, CaseIterable, Identifiable {
    case general = "General", keys = "Keys", windows = "Windows", defaults = "Default apps", agents = "Agents", appearance = "Appearance", launcher = "Launcher",
         automation = "Automation", permissions = "Permissions", updates = "Updates"
    public var id: Self { self }
    public var slug: String { rawValue.lowercased().replacingOccurrences(of: " ", with: "-") }

    private var aliases: [String] {
        switch self {
        case .general: ["setup", "startup", "login", "open at login"]
        case .keys: ["hotkeys", "shortcuts", "keyboard", "mission control"]
        case .windows: ["tiling", "gaps"]
        case .defaults: ["default browser", "default agent", "default terminal"]
        case .agents: ["agent activity", "hooks"]
        case .appearance: ["theme", "themes", "colors", "palette"]
        case .launcher: ["spotlight", "search engine", "web agent", "bangs"]
        case .automation: ["keep usable"]
        case .permissions: ["accessibility", "permission"]
        case .updates: ["update", "version"]
        }
    }

    private static let labels = allCases.map { ($0, [$0.rawValue.lowercased()] + $0.aliases) }

    public static func search(_ text: String) -> (direct: Bool, tabs: [SettingsTab]) {
        var words = text.lowercased().split(whereSeparator: \.isWhitespace)
        if words.starts(with: ["polycarp", "settings"]) { words.removeFirst() }
        let explicit = words.first == "settings"
        if explicit { words.removeFirst() }
        let q = words.joined(separator: " ")
        guard !q.isEmpty else { return (false, []) }
        let matches = labels.compactMap { tab, names in
            names.contains { explicit ? $0.hasPrefix(q) : $0 == q } ? tab : nil
        }
        return (explicit && !matches.isEmpty, matches)
    }

    public static func completesSetup(request: SettingsTab?, alreadyOpen: Bool, previous: Bool) -> Bool {
        request == nil || (alreadyOpen && previous)
    }

    public static func opening(_ requested: SettingsTab?, current: SettingsTab, trusted: Bool, ready: Bool) -> SettingsTab {
        requested ?? (ready ? current : trusted ? .general : .permissions)
    }
}
