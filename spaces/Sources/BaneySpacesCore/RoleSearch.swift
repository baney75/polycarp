import Foundation

/// The default apps in the launcher: a job by its name, "terminal here", "set default browser", and "> fix the build" for
/// your agent. Pure; the launcher draws the rows and carries them out.
public enum RoleSearch {
    public enum Action: Equatable, Sendable {
        case open(AppRole)
        /// A new window of the terminal where you were working.
        case terminalHere
        /// Settings, where it is chosen.
        case choose(AppRole)
        case ask(String)
    }

    public struct Row: Equatable, Sendable {
        public let id: String
        public let title: String
        public let subtitle: String
        public let action: Action
        public let app: DefaultCandidate?

        /// The job the row is about.
        public var role: AppRole {
            switch action {
            case .open(let r), .choose(let r): r
            case .terminalHere: .terminal
            case .ask: .agent
            }
        }
    }

    /// What people call a job, beside its own name.
    static let names: [AppRole: [String]] = [
        .agent: ["agent", "ai"], .browser: ["browser", "web"], .terminal: ["terminal", "shell"], .editor: ["editor", "code"],
        .files: ["files", "file manager"], .mail: ["mail", "email"], .messages: ["messages", "texts"], .calendar: ["calendar"],
        .notes: ["notes"], .music: ["music"], .video: ["video", "movies"], .passwords: ["passwords", "password manager"],
    ]

    /// "> fix the build" or "> agent fix the build". A ">" alone is the Do room's mark (`Room.mark`), so it needs words.
    public static func prompt(_ typed: String) -> String? {
        let t = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard t.hasPrefix(">") else { return nil }
        var words = t.dropFirst().drop(while: \.isWhitespace)
        if words.lowercased().hasPrefix("agent"), words.dropFirst(5).first?.isWhitespace == true {
            words = words.dropFirst(5).drop(while: \.isWhitespace)
        }
        return words.isEmpty ? nil : String(words)
    }

    /// The row for a prompt: Return sends it, nothing before that does.
    public static func ask(_ prompt: String, _ agent: ResolvedDefault?) -> Row {
        let name = agent?.app?.name
        let subtitle: String
        switch agent?.app?.app {
        case nil: subtitle = "Choose a local agent first"
        case .app: subtitle = "Opens the app and copies your prompt to paste with ⌘V"
        case .command(let id):
            subtitle = AgentLaunch.argv(id, at: id, prompt: prompt).clipboard == nil
                ? "Starts the agent with your prompt in Terminal" : "Opens the agent and copies your prompt to paste with ⌘V"
        }
        return Row(id: "role:ask", title: "Ask \(name ?? "your agent") “\(prompt)”",
                   subtitle: subtitle,
                   action: .ask(prompt), app: agent?.app)
    }

    /// `folder` is where you were working, as it is shown.
    public static func rows(_ typed: String, _ resolved: [AppRole: ResolvedDefault], folder: String?) -> [Row] {
        let q = typed.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
        guard let first = q.first, q.joined().count >= 3 else { return [] }
        var out: [Row] = []
        let setting = "set".hasPrefix(first) && q.count > 1 || "default".hasPrefix(first) && first.count > 2 || first == "choose"
        for role in AppRole.allCases {
            let called = names[role] ?? [role.rawValue], r = resolved[role]
            if r?.app != nil || role.asksWhenUnset, called.contains(where: { starts($0, q) || q.count > 1 && starts("open " + $0, q) }) {
                out.append(Row(id: "role:\(role.rawValue)", title: r?.app?.name ?? role.title,
                               subtitle: "Your \(role == .agent ? role.title : role.title.lowercased()) · \(r?.app == nil ? "asks which first" : r!.said)",
                               action: .open(role), app: r?.app))
            }
            if setting, called.contains(where: { starts("set default " + $0, q) || starts("default " + $0, q) || starts("choose " + $0, q) || starts("set " + $0, q) }) {
                out.append(Row(id: "role-set:\(role.rawValue)", title: "Set default \(role == .agent ? role.title : role.title.lowercased())…",
                               subtitle: r?.app.map { "Now \($0.name)" } ?? "None chosen", action: .choose(role), app: r?.app))
            }
        }
        if let t = resolved[.terminal]?.app, q.count > 1, ["open terminal here", "terminal here"].contains(where: { starts($0, q) }) {
            out.append(Row(id: "role:terminal-here", title: "Open terminal here", subtitle: "\(t.name) · \(folder ?? "~")", action: .terminalHere, app: t))
        }
        return out
    }

    /// Whether the words typed so far are the start of `name`: whole words, then the start of one.
    private static func starts(_ name: String, _ typed: [String]) -> Bool {
        let words = name.split(separator: " ").map(String.init)
        guard typed.count <= words.count, let last = typed.last else { return false }
        return zip(typed.dropLast(), words).allSatisfy { $0 == $1 } && words[typed.count - 1].hasPrefix(last)
    }

    /// The web agent a "?" question goes to when none was picked: the one your agent is, where it has a page that takes one.
    public static func browserAgent(choice: String, local: DefaultApp?, bangs: [Bang]) -> Bang? {
        if choice.isEmpty {
            // Following an app must not route a question to a custom site shadowing its trigger.
            guard let trigger = webAgent(local), let original = Bangs.find(trigger, in: Bangs.agents),
                  Bangs.find(trigger, in: bangs) == original else { return nil }
            return original
        }
        if choice.hasPrefix("custom:") {
            guard let data = Data(base64Encoded: String(choice.dropFirst(7))),
                  let saved = try? JSONDecoder().decode(Bang.self, from: data),
                  saved.isAgent, Bangs.find(saved.trigger, in: bangs) == saved else { return nil }
            return saved
        }
        guard let selected = Bangs.find(choice, in: Bangs.agents),
              Bangs.find(choice, in: bangs) == selected else { return nil }
        return selected
    }

    public static func webAgent(_ app: DefaultApp?) -> String? {
        switch app {
        case .command("claude"), .app("com.anthropic.claudefordesktop"): "claude"
        case .command("codex"), .app("com.openai.chat"), .app("com.openai.codex"): "chatgpt"
        case .command("gemini"): "gemini"
        case .command("grok"): "grok"
        case .command("copilot"): "copilot"
        default: nil
        }
    }
}
