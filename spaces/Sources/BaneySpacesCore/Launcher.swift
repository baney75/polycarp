import Foundation

/// How well a name answers what was typed, for the launcher. Higher is better; nil is no match.
/// A name that starts with the query beats one with a word that does ("Code" for "co" beats
/// "Visual Studio Code"), which beats initials ("vsc"), which beats letters found in order.
public enum Fuzzy {
    public static func score(_ query: String, _ name: String) -> Int? {
        score(folded: fold(query), key: SearchKey(name))
    }

    /// The same score against a name folded once, ahead of time (`SearchKey`): the launcher scores every app on each key
    /// press, and folding each name again cost more than the match.
    public static func score(folded q: String, key: SearchKey) -> Int? {
        guard !q.isEmpty else { return 0 }
        let n = key.folded
        if n == q { return 1000 }
        if n.hasPrefix(q) { return 900 - min(key.count, 99) }
        if key.words.contains(where: { $0.hasPrefix(q) }) { return 700 - min(key.count, 99) }
        if key.initials.hasPrefix(q) { return 600 - min(key.count, 99) }
        if n.contains(q) { return 500 - min(key.count, 99) }
        // Every letter in order: "sfr" finds Safari. Letters close together score higher.
        var gaps = 0
        var i = n.startIndex
        var last: String.Index?
        for ch in q where ch != " " {
            guard let at = n[i...].firstIndex(of: ch) else { return nil }
            if let last { gaps += n.distance(from: last, to: at) - 1 }
            last = at
            i = n.index(after: at)
        }
        return max(1, 300 - gaps * 10 - min(key.count, 99))
    }

    /// Lowercased, accents dropped: "Café" matches "cafe".
    public static func fold(_ s: String) -> String {
        s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).trimmingCharacters(in: .whitespaces)
    }
}

/// A launcher key press must draw its rows inside one frame. One that doesn't is written to trace.log, without what
/// was typed, so a slow search can be found after the fact (2026-11-21: search "glitchy and slow").
public enum KeyPressCheck {
    public static let budget: TimeInterval = 0.016

    /// The trace line for a key press that took `seconds` to rebuild `rows` rows for `typed` characters, or nil
    /// inside the budget.
    public static func slowLine(seconds: TimeInterval, typed: Int, rows: Int) -> String? {
        guard seconds >= budget else { return nil }
        return "launcher key: \(Int((seconds * 1000).rounded())) ms (budget 16), \(typed) characters, \(rows) rows"
    }
}

/// A name as `Fuzzy` matches it, folded and split once: the launcher keeps one per app, built off the main thread when
/// the app list is read, so a key press only compares.
public struct SearchKey: Equatable, Sendable {
    public let folded: String
    public let words: [String]
    public let initials: String
    /// Characters in `folded`, counted once.
    public let count: Int

    public init(_ name: String) {
        folded = Fuzzy.fold(name)
        words = folded.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
        initials = String(words.compactMap(\.first))
        count = folded.count
    }
}

/// An app Homebrew can install: one entry of formulae.brew.sh's cask list, slimmed to what the
/// launcher shows.
public struct Cask: Codable, Equatable, Sendable {
    public let token: String
    public let name: String
    public let desc: String
    public let homepage: String

    public init(token: String, name: String, desc: String, homepage: String) {
        self.token = token
        self.name = name
        self.desc = desc
        self.homepage = homepage
    }

    /// Parses Homebrew's full cask list (formulae.brew.sh/api/cask.json). Deprecated and
    /// disabled casks are left out: they no longer install.
    public static func parseCatalog(_ data: Data) -> [Cask] {
        guard let all = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return [] }
        return all.compactMap { c in
            guard let token = c["token"] as? String, isSafeToken(token) else { return nil }
            if (c["disabled"] as? Bool) == true || (c["deprecated"] as? Bool) == true { return nil }
            let name = (c["name"] as? [String])?.first ?? token
            return Cask(token: token, name: name, desc: c["desc"] as? String ?? "", homepage: c["homepage"] as? String ?? "")
        }
    }

    /// Cask tokens are lowercase letters, digits and - @ . _ only. Anything else is dropped
    /// before it can reach brew or a Terminal script.
    public static func isSafeToken(_ token: String) -> Bool {
        !token.isEmpty && !token.hasPrefix("-") && token.allSatisfy { $0.isASCII && ($0.isLowercase || $0.isNumber || "-@._".contains($0)) }
    }

    /// The best matches for a query: by name or token first, then by description.
    public static func search(_ query: String, in casks: [Cask], limit: Int = 30) -> [Cask] {
        CaskIndex.rank(query, limit: limit, using: CaskIndex(casks))
    }
}

/// One catalog snapshot. Its search keys and the rows they describe always travel together.
public struct CaskIndex: Sendable {
    public let casks: [Cask]
    private let keys: [Keys]

    public init(_ casks: [Cask]) {
        self.casks = casks
        keys = casks.map(Keys.init)
    }

    private struct Keys: Sendable {
        let name, token: SearchKey
        let description: String
        let nameMask, tokenMask, descriptionMask: UInt64
        let font: Bool

        init(_ cask: Cask) {
            name = SearchKey(cask.name)
            token = SearchKey(cask.token)
            description = Fuzzy.fold(cask.desc)
            nameMask = mask(name.folded) ?? .max
            tokenMask = mask(token.folded) ?? .max
            descriptionMask = mask(description) ?? .max
            font = cask.token.hasPrefix("font-")
        }
    }

    /// An ASCII letter or digit absent from a field rules it out. Spaces can be skipped.
    /// For non-ASCII queries or fields let the original matcher decide every time.
    private static func mask(_ folded: String) -> UInt64? {
        var bits: UInt64 = 0
        for byte in folded.utf8 {
            switch byte {
            case 97...122: bits |= 1 << (byte - 97) // a...z
            case 48...57: bits |= 1 << (byte - 48 + 26) // 0...9
            case 128...255: return nil
            default: break
            }
        }
        return bits
    }

    public func search(_ query: String, limit: Int = 30) -> [Cask] {
        Self.rank(query, limit: limit, using: self)
    }

    /// The one-off search also skips preparation when there is nothing to return.
    fileprivate static func rank(_ query: String, limit: Int, using prepared: @autoclosure () -> CaskIndex) -> [Cask] {
        guard limit > 0 else { return [] }
        let q = Fuzzy.fold(query)
        guard !q.isEmpty else { return [] }
        let index = prepared()
        let fonts = q.contains("font")
        let required = mask(q) ?? 0
        let scores = index.keys.indices.compactMap { i -> (Int, Int)? in
            let key = index.keys[i]
            if !fonts && key.font { return nil }
            let name = required & ~key.nameMask == 0 ? Fuzzy.score(folded: q, key: key.name) : nil
            let token = required & ~key.tokenMask == 0 ? Fuzzy.score(folded: q, key: key.token) : nil
            let byName = max(name ?? -1, token ?? -1)
            if byName >= 300 { return (i, byName) }
            // A description only counts for a real substring.
            if required & ~key.descriptionMask == 0 && key.description.contains(q) { return (i, 200) }
            return byName > 0 ? (i, byName) : nil
        }
        return scores.sorted {
            $0.1 != $1.1 ? $0.1 > $1.1 : index.casks[$0.0].token < index.casks[$1.0].token
        }.prefix(limit).map { index.casks[$0.0] }
    }

    /// Only the active load can publish. Its cached copy may arrive before the final answer.
    public struct Delivery {
        public final class Request: Sendable { fileprivate init() {} }
        private var active: Request?
        public private(set) var index = CaskIndex([])

        public init() {}

        public mutating func begin() -> Request {
            let request = Request()
            active = request
            return request
        }

        public mutating func reset() { self = Delivery() }

        public mutating func publish(_ prepared: CaskIndex, for request: Request, cached: Bool = false) -> Bool {
            guard active === request else { return false }
            index = prepared
            if !cached { active = nil }
            return true
        }
    }
}

/// Apps opened from the launcher, most recent first, so the ones you use come up first.
public struct Recents: Equatable, Sendable {
    public private(set) var paths: [String]
    public static let limit = 30

    public init(_ paths: [String] = []) { self.paths = Array(paths.prefix(Self.limit)) }

    public mutating func used(_ path: String) {
        paths.removeAll { $0 == path }
        paths.insert(path, at: 0)
        if paths.count > Self.limit { paths.removeLast(paths.count - Self.limit) }
    }

    /// A small lift for recent apps: enough to break near-ties, never enough to beat a better match.
    public func boost(_ path: String) -> Int {
        guard let i = paths.firstIndex(of: path) else { return 0 }
        return 60 - i * 2
    }
}

/// The ⌘Tab app list. An app split across workspaces gets one entry per workspace, so two
/// Ghostty windows on 1 and 4 are two choices, not one that guesses. Entries go most recently
/// used app first; within an app, the workspace it was last used on first, then the others in
/// the order they were last visited.
public enum AppSwitchList {
    public struct Entry: Equatable, Sendable {
        public let app: Int32
        public let workspace: Int
        public let windows: Int
        /// The app has windows on other workspaces too.
        public let isSplit: Bool
    }

    /// `windows` is (app, workspace) for every window. `appOrder` and `workspaceOrder` are most
    /// recent first; `lastWorkspace[app]` is where that app was last in front.
    public static func make(windows: [(app: Int32, workspace: Int)], appOrder: [Int32], workspaceOrder: [Int],
                            lastWorkspace: [Int32: Int]) -> [Entry] {
        var counts: [Int32: [Int: Int]] = [:]
        var seen: [Int32] = []
        for w in windows {
            if counts[w.app] == nil { seen.append(w.app) }
            counts[w.app, default: [:]][w.workspace, default: 0] += 1
        }
        let apps = appOrder.filter { counts[$0] != nil } + seen.filter { !appOrder.contains($0) }
        func rank(_ n: Int) -> Int { workspaceOrder.firstIndex(of: n) ?? (100 + n) }
        let grouped = apps.map { app -> [Entry] in
            let byWorkspace = counts[app]!
            let order = byWorkspace.keys.sorted { a, b in
                if a == lastWorkspace[app] { return true }
                if b == lastWorkspace[app] { return false }
                return rank(a) < rank(b)
            }
            return order.map { Entry(app: app, workspace: $0, windows: byWorkspace[$0]!, isSplit: byWorkspace.count > 1) }
        }
        // One tap of ⌘Tab goes back to the previous app, as on macOS: the front app's copies on
        // other workspaces wait until after that app instead of sitting between them.
        guard grouped.count > 1, grouped[0].count > 1 else { return grouped.flatMap { $0 } }
        return [grouped[0][0]] + grouped[1] + grouped[0].dropFirst() + grouped.dropFirst(2).flatMap { $0 }
    }
}

/// Holding Tab in the ⌘Tab switcher (instead of tapping it) opens or closes the window bar.
/// macOS sends repeats while a key is held, after the person's own repeat delay, which can be
/// very short; a hold counts only once the key has been down `threshold` seconds, and only
/// once per press.
///
/// A press doesn't move the selection when it goes down: it can't tell yet whether it's a tap or
/// a hold, and a hold has to stay on the app that's highlighted. The step waits, and `release()`
/// hands it over when Tab (or ⌘) comes up without the press having turned into a hold.
public struct TabHold: Sendable {
    /// Well past macOS's default repeat delay (about 0.375 s), so a slow, deliberate tap is still
    /// a tap: a lower value turned careful taps in the window bar into "go back".
    public static let threshold: Double = 0.6
    private var pressedAt: Double?
    private var fired = false
    /// The direction of a press whose step hasn't been taken yet (true is forward).
    private var pending: Bool?

    public init() {}

    /// A fresh Tab press (not a repeat). `deferStep` holds its step back until it's let go.
    public mutating func press(at t: Double, forward: Bool = true, deferStep: Bool = false) {
        pressedAt = t
        fired = false
        pending = deferStep ? forward : nil
    }

    /// A repeat of the held Tab. True exactly once per press, when it has been held long enough;
    /// a hold drops the step it was holding back.
    public mutating func repeated(at t: Double) -> Bool {
        guard let pressedAt, !fired, t - pressedAt >= Self.threshold else { return false }
        fired = true
        pending = nil
        return true
    }

    /// Tab or ⌘ came up: the step a tap still owes, if any (true is forward), given once.
    public mutating func release() -> Bool? {
        defer { pending = nil }
        return pending
    }
}

/// Window titles as people read them: "Inbox - Proton Mail - Helium" is "Inbox - Proton Mail"
/// once you already know it's Helium.
public enum WindowTitle {
    public static func clean(_ title: String, app: String) -> String {
        let t = title.trimmingCharacters(in: .whitespaces)
        guard !app.isEmpty else { return t }
        for sep in [" - ", " — ", " – ", " | "] {
            let suffix = sep + app
            if t.count > suffix.count, t.lowercased().hasSuffix(suffix.lowercased()) {
                return String(t.dropLast(suffix.count)).trimmingCharacters(in: .whitespaces)
            }
        }
        return t
    }
}
