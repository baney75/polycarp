import Foundation

/// The settings `baneyspaces set` and `baneyspaces get` reach, by the names the spec gives them
/// (spec/themes.md, "Settings"). These are stored choices, including temporary overrides by a theme.
public enum SettingKey: String, CaseIterable, Sendable {
    case theme = "appearance.theme"
    case palette = "appearance.palette"

    case accent = "appearance.accent"
    case workspacePalette = "appearance.workspace-palette"
    case panelStyle = "appearance.panel-style"
    case panelOpacity = "appearance.panel-opacity"
    case windowBorders = "appearance.window-borders"
    case otherWindowBorders = "appearance.other-window-borders"
    case themeWallpaper = "appearance.theme-wallpaper"
    case workspace1 = "appearance.workspace-1"
    case workspace2 = "appearance.workspace-2"
    case workspace3 = "appearance.workspace-3"
    case workspace4 = "appearance.workspace-4"
    case workspace5 = "appearance.workspace-5"
    case workspace6 = "appearance.workspace-6"
    case workspace7 = "appearance.workspace-7"
    case workspace8 = "appearance.workspace-8"
    case workspace9 = "appearance.workspace-9"

    /// Settings a Polycarp no longer has, each with why: asked for one, `set` and `get` say so instead of "no setting".
    public static let retired: [String: String] = [
        "dock.enabled": "dock.enabled is gone: the Workspace Dock was removed on 2026-11-23. Workspaces are on ⌘1-9 and the top bar, "
            + "the overview on the Mission Control key, and apps running with no window in the launcher (⌃⌘K).",
    ]

    public init?(name: String) { self.init(rawValue: name.trimmingCharacters(in: .whitespaces).lowercased()) }

    public var usage: String {
        switch self {
        case .theme: "\(rawValue) \(ThemeID.allCases.map(\.rawValue).joined(separator: "|"))"
        case .palette: "\(rawValue) auto|\(PaletteCatalog.shared.names.joined(separator: "|"))"
        case .accent: "\(rawValue) system|\(AccentPreset.allCases.map(\.rawValue).joined(separator: "|"))|#RRGGBB"
        case .workspacePalette: "\(rawValue) \(WorkspacePalette.allCases.map(\.rawValue).joined(separator: "|"))"
        case .panelStyle: "\(rawValue) \(PanelStyle.allCases.map(\.rawValue).joined(separator: "|"))"
        case .panelOpacity: "\(rawValue) 0.6...1"
        case .windowBorders, .otherWindowBorders, .themeWallpaper: "\(rawValue) true|false"
        default: "\(rawValue) inherit|#RRGGBB"
        }
    }

    // Color wells also store colors between 8-bit steps. Reading and restoring one must be lossless.
    private static func describe(_ c: RGB) -> String {
        RGB(hex: c.hex) == c ? c.hex : "rgb:\(c.r),\(c.g),\(c.b)"
    }

    private static func color(_ value: String) -> RGB? {
        if value.hasPrefix("#") { return RGB(hex: value) }
        guard value.hasPrefix("rgb:") else { return nil }
        let parts = value.dropFirst(4).split(separator: ",", omittingEmptySubsequences: false)
        guard parts.count == 3 else { return nil }
        let channels = parts.compactMap { Double($0) }
        guard channels.count == 3, channels.allSatisfy({ $0.isFinite && (0...1).contains($0) }) else { return nil }
        return RGB(r: channels[0], g: channels[1], b: channels[2])
    }

    private var workspace: Int? {
        guard rawValue.hasPrefix("appearance.workspace-") else { return nil }
        return Int(rawValue.suffix(1))
    }

    public func read(_ settings: AppearanceSettings) -> String {
        switch self {
        case .theme: return settings.theme.rawValue
        case .palette: return settings.colorPalette
        case .accent:
            switch settings.accent {
            case .system: return "system"
            case .preset(let p): return p.rawValue
            case .custom(let c): return Self.describe(c)
            }
        case .workspacePalette: return settings.palette.rawValue
        case .panelStyle: return settings.panelStyle.rawValue
        case .panelOpacity: return String(settings.panelOpacity)
        case .windowBorders: return String(settings.windowBorders)
        case .otherWindowBorders: return String(settings.otherWindowBorders)
        case .themeWallpaper: return String(settings.themeWallpaper)
        default: return workspace.flatMap { settings.overrides[$0] }.map(Self.describe) ?? "inherit"
        }
    }

    /// Return a new snapshot only after parsing the entire value. Reads and invalid writes have no side effects.
    public func applying(_ text: String, to original: AppearanceSettings) -> AppearanceSettings? {
        let v = text.trimmingCharacters(in: .whitespaces).lowercased()
        var s = original
        switch self {
        case .theme:
            guard let theme = ThemeID(rawValue: v) else { return nil }
            s.theme = theme
        case .palette:
            guard v == AppearanceSettings.autoPalette || PaletteCatalog.shared.named(v) != nil else { return nil }
            s.colorPalette = v
        case .accent:
            if v == "system" { s.accent = .system }
            else if let preset = AccentPreset(rawValue: v) { s.accent = .preset(preset) }
            else if let c = Self.color(v) { s.accent = .custom(c) }
            else { return nil }
        case .workspacePalette:
            guard let palette = WorkspacePalette(rawValue: v) else { return nil }
            s.palette = palette
        case .panelStyle:
            guard let style = PanelStyle(rawValue: v) else { return nil }
            s.panelStyle = style
        case .panelOpacity:
            guard let value = Double(v), value.isFinite, AppearanceSettings.panelOpacityRange.contains(value) else { return nil }
            s.panelOpacity = value
        case .windowBorders, .otherWindowBorders, .themeWallpaper:
            guard let enabled = Bool(v) else { return nil }
            if self == .windowBorders { s.windowBorders = enabled }
            else if self == .otherWindowBorders { s.otherWindowBorders = enabled }
            else { s.themeWallpaper = enabled }
        default:
            guard let n = workspace else { return nil }
            if v == "inherit" { s.overrides[n] = nil }
            else if let c = Self.color(v) { s.overrides[n] = c }
            else { return nil }
        }
        return s
    }

    public func normalized(_ text: String) -> String? {
        applying(text, to: AppearanceSettings()).map(read)
    }

    /// What `set` adds to its answer while a Polycarp theme is in force: the value is stored, and not drawn.
    public func polycarpNote(inForce: Bool) -> String? {
        guard inForce, self == .theme || self == .palette || self == .accent else { return nil }
        return "saved, but not drawn until the Polycarp theme is removed (polycarp theme off)"
    }

    /// What a `set` or `get` was asked, from the request's fields.
    public enum Ask: Equatable {
        case get(SettingKey)
        case set(SettingKey, String)
        case list
        case refused(String)
    }

    public static func ask(target: String?, text: String?) -> Ask {
        // A name that is empty (an unset variable in a script) is a mistake, never "list everything"
        // when a value came with it.
        if text != nil, target?.isEmpty ?? true { return .refused("no setting name; the settings are \(allCases.map(\.rawValue).joined(separator: ", "))") }
        guard let target, !target.isEmpty else { return .list }
        if let why = retired[target.trimmingCharacters(in: .whitespaces).lowercased()] { return .refused(why) }
        guard let key = SettingKey(name: target) else {
            return .refused("no setting \(target); the settings are \(allCases.map(\.rawValue).joined(separator: ", "))")
        }
        guard let text else { return .get(key) }
        guard let value = key.normalized(text) else { return .refused("\(text) isn't a value for \(key.rawValue): use \(key.usage)") }
        return .set(key, value)
    }
}
