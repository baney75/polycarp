import CoreGraphics

/// Why a window is over the workspace it shows on.
public enum TilingOver: Equatable, Sendable { case scratchpad, pinned }

/// One window as the engine's scan found it. Sheets, dialogs, panels and popovers never get this far: the scan lists
/// standard windows only.
public struct TilingWindow: Equatable, Sendable {
    public var id: WindowID
    public var pid: Int32
    /// Its app's bundle id, for the float rules.
    public var bundle: String
    /// Its title, for a rule with title words; held in memory only, never written down or traced.
    public var title: String
    public var workspace: Int
    public var frame: CGRect
    /// It can't be resized.
    public var fixed: Bool
    /// Minimized, hidden, in full screen or filled: it leaves the tree and comes back to its place.
    public var away: Bool
    /// Over the workspace, not in it: it floats whatever its app's rule or the person said.
    public var over: TilingOver?

    public init(id: WindowID, pid: Int32, bundle: String = "", title: String = "", workspace: Int, frame: CGRect, fixed: Bool = false,
                away: Bool = false, over: TilingOver? = nil) {
        self.id = id; self.pid = pid; self.bundle = bundle; self.title = title; self.workspace = workspace; self.frame = frame
        self.fixed = fixed; self.away = away; self.over = over
    }
}

/// What tiling looks at: the windows, and the area each workspace in sight may tile.
public struct TilingShot: Equatable, Sendable {
    public struct Place: Equatable, Sendable {
        public var display: DisplayKey
        /// The display's usable area, less the Dock, the menu bar and Polycarp's bar.
        public var area: CGRect
        public init(display: DisplayKey, area: CGRect) { self.display = display; self.area = area }
    }

    public var windows: [TilingWindow]
    /// The workspaces in sight, one a display.
    public var shown: [Int: Place]
    public var focused: WindowID?
    /// The displays' whole frames, and the corner Spaces parks windows in: what `scrolling` needs to put one out of sight.
    public var displays: [CGRect] = []
    public var corner: CGPoint?
    public init(windows: [TilingWindow], shown: [Int: Place], focused: WindowID? = nil) {
        self.windows = windows; self.shown = shown; self.focused = focused
    }
}

/// One frame to write.
public struct TilingMove: Equatable, Sendable {
    public var id: WindowID
    public var pid: Int32
    public var from: CGRect
    public var to: CGRect
}

public enum TilingSide: String, CaseIterable, Codable, Sendable { case after, before }

/// How wide a workspace's only window gets.
public enum TilingLone: Equatable, Sendable {
    case fill
    /// On a wide display, a 16:10 shape in the middle.
    case smart
    case points(Double)

    /// The widest, nil for all of the area.
    public func width(in area: CGRect) -> Double? {
        switch self {
        case .fill: nil
        case .points(let w): w
        // A 16:9 display less its bar is under 2 to 1; only an ultrawide is over.
        case .smart: area.width > area.height * 2 ? (area.height * 1.6).rounded() : nil
        }
    }
}

/// What Settings and surfaces.json choose.
public struct TilingOptions: Equatable, Sendable {
    /// Whether a workspace tiles that has no choice of its own, and the ones that have.
    public var everywhere = false
    public var on: Set<Int> = []
    public var off: Set<Int> = []
    public var style = TileStyle.dwindle
    public var gaps = TileGaps()
    public var lone = TilingLone.fill
    public var side = TilingSide.after
    /// Apps whose windows float, by bundle id.
    public var floatApps: Set<String> = []
    /// Window rules (`tiling.rules`).
    public var rules: [TileRule] = []
    public var ruled: TileRules { TileRules(rules, float: floatApps) }
    /// The workspace agents work on never tiles, except while a probe runs (spec/tiling-speed.md R-TS12).
    public var agentWorkspace: Int?
    /// A probe runs. No settings key sets it: only `TilingProbeRun`.
    public var probing = false

    public init() {}

    public func tiles(_ workspace: Int) -> Bool {
        if workspace == agentWorkspace { return probing }
        return on.contains(workspace) || everywhere && !off.contains(workspace)
    }
}

/// A workspace's layout is kept for each display it was on, so a display that comes back finds its own again.
public struct TilingKey: Hashable, Codable, Comparable, Sendable {
    public var workspace: Int
    public var display: DisplayKey
    public init(_ workspace: Int, _ display: DisplayKey) { self.workspace = workspace; self.display = display }
    public static func < (a: TilingKey, b: TilingKey) -> Bool { (a.workspace, a.display) < (b.workspace, b.display) }
}

/// Every decision tiling makes, with no window in reach: it takes what the scan saw and says which frames to write. The
/// app writes them and reports where the windows landed.
public struct TilingEngine: Equatable, Sendable {
    /// Writes of one target to one window before it is left where it is, so an app that keeps moving its window, or
    /// refuses to move it, never meets an endless correction.
    public static let mostTries = 3
    /// Times a window's minimum is learned before it is taken as it is.
    public static let mostLessons = 3
    /// Frames this close are the same frame: apps round to their own grid of points.
    public static let close = 1.0
    /// A window this much over its target at most rounded up to its own grid, as a terminal does to whole cells.
    public static let grid = 24.0

    /// A window that left the tree: for the Dock or hiding, or to float.
    struct Away: Equatable, Sendable {
        /// The layout it left, with it.
        var whole: TileLayout
        var beside: WindowID?
        /// The windows of the group it was in, itself among them.
        var mates: [WindowID] = []
        /// It floats: its place is kept on any workspace, and its frame from before tiling with it.
        var floating = false
        var before: CGRect?
    }

    struct Slot: Equatable, Sendable {
        var layout: TileLayout
        var area = CGRect.zero
        var away: [WindowID: Away] = [:]
        var focused: WindowID?
        var groups: [TilingGroup] = []
        var zoomed: [WindowID: TilingZoom] = [:]
        /// How wide the person made the only window (TilingWidth.swift).
        var width: Double?

        // Choosing a different tile does not itself change the split. A revealed group
        // or a scrolled strip still changes the groups or layout and starts a new request.
        func sameLayout(as other: Slot?) -> Bool {
            var copy = self
            copy.focused = other?.focused
            return copy == other
        }
    }

    /// What was last asked of a window.
    struct Asked: Equatable, Sendable {
        /// Where it was when it was asked.
        var from: CGRect
        var target: CGRect
        /// The original tile when fitting an aspect ratio.
        var tile: CGRect?
        /// The layout still wants this size, but a refused growth was omitted from the actual write.
        var limited: CGRect?
        var goal: CGRect { limited ?? target }
        var landed: CGRect?
        var tries: Int
        /// Its app moved it when asked, so it isn't busy.
        var answered: Bool
        /// Settling saw the exact frame before a smaller grid response or a rollback.
        var accepted = false
        /// It is on its way back to its frame from before tiling.
        var back: Bool
        /// Written, and its settle hasn't said where it landed (spec/tiling-speed.md R-TS5).
        var flying = false
        var incomplete = false
        var staged = false
        /// A plan wanted it on this target while it flew and asked nothing: its settle owes a look if it lands short.
        var heldBack = false
        var returned = false
        /// A revised tile can already be the third request for the same larger dimension.
        var priorWidthTries = 0
        var priorHeightTries = 0
    }

    public internal(set) var options = TilingOptions()
    var slots: [TilingKey: Slot] = [:]
    /// Where each workspace tiled last, for one that turns up on a display it never tiled on.
    var lastDisplay: [Int: DisplayKey] = [:]
    /// Each tiled window's frame from before tiling.
    var before: [WindowID: CGRect] = [:]
    /// Windows a person floated (true) or tiled against a rule (false).
    var choice: [WindowID: Bool] = [:]
    /// What the rules said of each window the first time it was seen, so a title that changes never moves it in or out.
    var ruling: [WindowID: Bool] = [:]
    var minimums: [WindowID: CGSize] = [:]
    /// The size a window rounded its last one up to: no minimum, and only in force for a tile that size.
    var rounded: [WindowID: CGSize] = [:]
    var lessons: [WindowID: Int] = [:]
    /// Times it rounded anew since a look last wrote nothing: more room for one can be what makes the next tile round.
    var roundings: [WindowID: Int] = [:]
    var asked: [WindowID: Asked] = [:]
    // Only a minimum learned within this layout can revise an in-progress size request.
    private var revising: [TilingKey: Slot] = [:]
    /// The windows at the last look: a tab swap is told by one that went as another came in its place.
    var seen: [WindowID: TilingWindow] = [:]
    /// The workspaces in sight at the last look.
    var inSight: Set<Int> = []
    /// Windows by last focus, the latest first.
    var recent: [WindowID] = []
    /// Where a window dragged to another display was let go, until it joins the layout there.
    var landing: [WindowID: CGPoint] = [:]
    /// Saved windows still to turn up, each under a number no window has, and the windows that were (TilingSaved.swift).
    var waiting: [WindowID: Waiting] = [:]
    var claimed: Set<WindowID> = []
    /// The widths a person kept, the latest last.
    var widths: [TilingWidth] = []
    /// Windows scrolled out of sight, and where each comes back in reach when tiling lets go of it.
    public internal(set) var stowed: [WindowID: CGRect] = [:]
    /// Windows over a workspace that are another native tab since the last look: the one before, and the one now.
    public private(set) var swaps: [WindowID: WindowID] = [:]

    public init() {}

    /// Whether anything is left to do for tiling: while false, the app takes no look at all.
    public func wanted(on shown: [Int]) -> Bool {
        shown.contains { options.tiles($0) } || !before.isEmpty || waiting.values.contains { $0.before != nil }
    }

    /// Takes new settings. A layout still in the old default style takes the new one.
    public mutating func apply(_ new: TilingOptions) {
        let old = options
        options = new
        if old.ruled != new.ruled { ruling = [:] }
        if old.style != new.style {
            for key in slots.keys where slots[key]!.layout.style == old.style {
                slots[key]!.layout.setStyle(new.style, area: slots[key]!.area)
            }
        }
        if old.lone != new.lone { for key in slots.keys { slots[key]!.width = nil } }
        // A new gap or width is a new target for every window, so the count of tries starts over by itself.
    }

    /// Whether a window ever takes a tile.
    func floats(_ w: TilingWindow) -> Bool {
        if w.fixed || w.over != nil { return true }
        return choice[w.id] ?? ruling[w.id] ?? options.ruled.floats(bundle: w.bundle, title: w.title)
    }

    /// Notes what the rules say of windows seen for the first time.
    mutating func rule(_ windows: some Sequence<TilingWindow>) {
        for w in windows where ruling[w.id] == nil {
            // A new window may not have its title yet: one whose app has a rule with title words waits for it.
            let words = options.rules.contains { $0.title != nil && $0.bundle.caseInsensitiveCompare(w.bundle) == .orderedSame }
            if words, w.title.isEmpty { continue }
            ruling[w.id] = options.ruled.floats(bundle: w.bundle, title: w.title)
        }
    }

    /// Brings every layout in sight in line with the windows there are and says which frames to write: none when nothing
    /// changed.
    public mutating func plan(_ shot: TilingShot) -> [TilingMove] {
        var shot = shot
        var windows = Dictionary(shot.windows.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        inSight = Set(shot.shown.keys)
        swaps = swapTabs(windows).filter { seen[$0.key]?.over != nil }
        for i in shot.windows.indices {
            guard let old = swaps.first(where: { $0.value == shot.windows[i].id })?.key else { continue }
            shot.windows[i].over = seen[old]!.over
            windows[shot.windows[i].id] = shot.windows[i]
        }
        forget(windows)
        rule(windows.values)
        if let f = shot.focused, windows[f] != nil, recent.first != f { recent = [f] + recent.filter { $0 != f } }
        var moves: [TilingMove] = []
        // A display on its way out can have no area left for a moment: its layouts wait for a real one.
        for (workspace, place) in shot.shown.sorted(by: { $0.key < $1.key }) where TileBox(place.area).usable {
            let here = shot.windows.filter { $0.workspace == workspace }
            if options.tiles(workspace) {
                arrange(workspace, place, here, focused: shot.focused)
                for w in here where !w.away {
                    // A restored window can ask for the same tile after any number of full-screen trips.
                    // The old refusal and fitted size belong to the previous presentation.
                    if seen[w.id]?.away == true, let a = asked[w.id], !a.back {
                        if a.flying { asked[w.id]?.returned = true } else { asked[w.id] = nil }
                    }
                    disprove(w)
                    noteBounce(w)
                }
                let targets = stow(frames(workspace), place.area, shot)
                let key = TilingKey(workspace, place.display)
                let revision = revising.removeValue(forKey: key)?.sameLayout(as: slots[key]) == true
                // An app receives its requests serially. Put the focused tile first, then follow
                // the layout (including group members), independent of the scan's dictionary order.
                func request(_ id: WindowID) {
                    if let w = windows[id], let t = targets[id], let m = move(w, to: t, revision: revision) { moves.append(m) }
                }
                if let f = shot.focused, targets[f] != nil { request(f) }
                for id in self.windows(of: workspace) where id != shot.focused { request(id) }
            }
            // A window that isn't tiled any more, on a workspace in sight, goes back where it was before.
            let tiled = options.tiles(workspace) && style(of: workspace) != .floating
            if !tiled { for w in here { stowed[w.id] = nil } }
            let restores = here.filter { !$0.away && before[$0.id] != nil && (!tiled || floats($0)) }
            for w in restores.sorted(by: { $0.id < $1.id }) {
                guard let was = before[w.id] else { continue }
                // On the display it is on now. The frame is owed until the window is there, or won't go there.
                let to = Geometry.restoreFrame(saved: was, size: was.size, screens: [place.area])
                if workspace != options.agentWorkspace, let m = move(w, to: to, back: true) {
                    moves.append(m)
                } else {
                    before[w.id] = nil
                    asked[w.id] = nil
                }
            }
            if !options.tiles(workspace), slots.keys.contains(where: { $0.workspace == workspace }) {
                slots = slots.filter { $0.key.workspace != workspace }
                dropUnneeded()
            }
        }
        // An unusable display skipped its entire planning pass. Keep that revision until
        // the same layout consumes it, but never transfer it to another display or layout.
        if !revising.isEmpty {
            revising = revising.filter { key, slot in
                slot.sameLayout(as: slots[key]) && key.display == lastDisplay[key.workspace] && options.tiles(key.workspace)
            }
        }
        seen = windows
        // A plan that held a window back for its flight didn't write nothing: the rounding count stands (R-TS5).
        if moves.isEmpty, !asked.values.contains(where: \.heldBack) { roundings = [:] }
        return moves
    }

    /// Where the windows ended up after a write. True when something was learned, so the layouts are solved once more, or
    /// when one didn't move at all: its app may have been busy, so it is asked again. With `targets`, the write's own,
    /// a window asked for another target since is a newer write's to report and is skipped (R-TS4).
    public mutating func landed(_ frames: [WindowID: CGRect], targets: [WindowID: CGRect]? = nil, reached: Set<WindowID> = []) -> Bool {
        var learned = false
        for (id, now) in frames {
            if let targets, let a = asked[id], let t = targets[id], !Self.near(a.target, t) { continue }
            guard var a = asked[id] else { continue }
            if a.returned { asked[id] = nil; learned = true; continue }
            a.accepted = reached.contains(id)
            let held = a.heldBack
            (a.flying, a.heldBack) = (false, false)
            asked[id] = a
            if !a.back, a.tries < Self.mostTries,
               Self.missedPosition(from: a.from, to: a.target, now: now)
                || reached.contains(id) && Self.shrank(now, below: a.target) {
                learned = true
                continue
            }
            let there = Self.near(now, a.target)
            // A grid can round the shrinking axis during staging. Grade the missing growth independently.
            let stuckAtStage = a.staged && abs(now.minX - a.target.minX) <= Self.close
                && abs(now.minY - a.target.minY) <= Self.close
                && ((a.target.width - now.width > Self.grid && abs(now.width - a.from.width) <= Self.close)
                    || (a.target.height - now.height > Self.grid && abs(now.height - a.from.height) <= Self.close))
            if (a.incomplete || stuckAtStage) && !there {
                // A prerequisite was dropped. Count this attempt, but never learn a floor from the staging size.
                if a.tries < Self.mostTries { learned = true }
                else { asked[id]?.landed = now }
                continue
            }
            let over = CGSize(width: now.width - a.target.width, height: now.height - a.target.height)
            // An app takes a place and a size one after the other: a side it left as it was may only be late.
            let late = Self.near(now, a.from) || over.width > Self.grid && abs(now.width - a.from.width) <= Self.close
                || over.height > Self.grid && abs(now.height - a.from.height) <= Self.close
            // A move can succeed while the app ignores a larger size. Recording that smaller
            // frame as final would suppress further attempts until the user drags the window.
            let placed = abs(now.minX - a.target.minX) <= Self.close && abs(now.minY - a.target.minY) <= Self.close
            let shortWidth = over.width < -Self.grid && abs(now.width - a.from.width) <= Self.close
            let shortHeight = over.height < -Self.grid && abs(now.height - a.from.height) <= Self.close
            a.answered = a.answered || !Self.near(now, a.from)
            asked[id] = a
            let retry: Bool
            // Give the original split its full chance before inferring a minimum on the other axis.
            if placed, shortWidth || shortHeight {
                retry = shortWidth && a.priorWidthTries + a.tries < Self.mostTries
                    || shortHeight && a.priorHeightTries + a.tries < Self.mostTries
            } else {
                retry = late && (a.tries < 2 || !a.answered)
            }
            if !there, a.tries < Self.mostTries, a.back || retry {
                // Use the last tile attempt even when there is no other event to trigger a look.
                if !a.back || a.tries < 2 || held { learned = true }
                continue
            }
            if a.back {
                before[id] = nil
                asked[id] = nil
                continue
            }
            if !there, fitMovie(id, a, now) { learned = true; continue }
            a.landed = now
            asked[id] = a
            // A refused growth can exhaust its budget on the very first request for a new
            // width or height. One dropped request is no evidence of a new minimum.
            if placed, a.tries == 1, shortWidth || shortHeight { continue }
            if learn(id, now: now, target: a.goal) { learned = true }
        }
        return learned
    }

    private mutating func fitMovie(_ id: WindowID, _ a: Asked, _ now: CGRect) -> Bool {
        guard a.tile == nil, a.limited == nil, stowed[id] == nil, let fit = Self.fitted(from: a.from, now: now, tile: a.target) else { return false }
        asked[id] = Asked(from: now, target: fit, tile: a.target, tries: 0, answered: false, back: false)
        return true
    }

    /// A movie can follow either requested axis. Require a real resize at the same aspect, with one
    /// axis accepted and the other off by more than a grid cell, before treating it as a movie.
    static func fitted(from: CGRect, now: CGRect, tile: CGRect) -> CGRect? {
        let dx = abs(now.width - tile.width), dy = abs(now.height - tile.height)
        guard from.width > 0, from.height > 0, now.width > 0, now.height > 0,
              min(dx, dy) <= close, max(dx, dy) > grid,
              abs(now.width - from.width) > close, abs(now.height - from.height) > close,
              abs(now.width * from.height - from.width * now.height) <= max(from.width, from.height) * 2 else { return nil }
        let scale = min(tile.width / now.width, tile.height / now.height)
        let w = (now.width * scale).rounded(), h = (now.height * scale).rounded()
        guard w > 0, h > 0 else { return nil }
        return CGRect(x: (tile.midX - w / 2).rounded(), y: (tile.midY - h / 2).rounded(), width: w, height: h)
    }

    /// Records a minimum or rounding floor when a window settles (or bounces back asynchronously) larger than `target`.
    @discardableResult
    private mutating func learn(_ id: WindowID, now: CGRect, target: CGRect) -> Bool {
        let over = CGSize(width: now.width - target.width, height: now.height - target.height)
        var least = minimums[id] ?? .zero, round = rounded[id] ?? .zero
        let was = (least, round), learns = lessons[id, default: 0] < Self.mostLessons, rounds = roundings[id, default: 0] < Self.mostLessons
        if over.width > Self.grid { if learns { least.width = max(least.width, now.width) } } else if over.width > Self.close, rounds { round.width = now.width }
        if over.height > Self.grid { if learns { least.height = max(least.height, now.height) } } else if over.height > Self.close, rounds { round.height = now.height }
        guard (least, round) != was else { return false }
        if least != was.0 { lessons[id, default: 0] += 1 }
        if round != was.1 { roundings[id, default: 0] += 1 }
        minimums[id] = least == .zero ? nil : least
        rounded[id] = round == .zero ? nil : round
        // A bounce seen while planning can revise a neighbor just like a settled write.
        if let workspace = seen[id]?.workspace, let k = key(workspace) { revising[k] = slots[k] }
        return true
    }

    /// AX sends size and position separately. Do not remember a half-applied request as a permanent constraint.
    static func missedPosition(from: CGRect, to: CGRect, now: CGRect) -> Bool {
        return abs(now.minX - from.minX) <= close && abs(now.minY - from.minY) <= close
            && abs(now.width - to.width) <= close && abs(now.height - to.height) <= close
            && (abs(now.minX - to.minX) > close || abs(now.minY - to.minY) > close)
    }

    static func shrank(_ frame: CGRect, below target: CGRect) -> Bool {
        target.width - frame.width > grid || target.height - frame.height > grid
    }

    private static func roundedDown(_ frame: CGRect, _ target: CGRect) -> Bool {
        abs(frame.minX - target.minX) <= close && abs(frame.minY - target.minY) <= close
            && frame.width <= target.width + close && frame.height <= target.height + close
            && !shrank(frame, below: target)
    }

    /// Read only successful, current tiles. The callback can request a new plan, never replay a saved frame.
    public func confirming(_ ids: Set<WindowID>) -> [WindowID: CGRect] {
        var result: [WindowID: CGRect] = [:]
        for id in ids {
            guard let a = asked[id], !a.flying, !a.back, a.tries < Self.mostTries, let f = a.landed,
                  Self.near(f, a.target) || a.accepted && Self.roundedDown(f, a.target),
                  let w = seen[id], !w.away, inSight.contains(w.workspace), options.tiles(w.workspace),
                  stowed[id] == nil else { continue }
            result[id] = a.target
        }
        return result
    }

    /// Frames written to these windows, on their way (R-TS5): a plan asks for the same target again only once they land.
    public mutating func flying(_ ids: Set<WindowID>, incomplete: Set<WindowID> = [], staged: Set<WindowID> = []) {
        for id in ids {
            asked[id]?.flying = true
            asked[id]?.incomplete = incomplete.contains(id)
            asked[id]?.staged = staged.contains(id)
        }
    }

    /// These windows' settle ended without a word on where they are: a plan may ask for their targets again.
    public mutating func grounded(_ ids: Set<WindowID>) {
        for id in ids {
            if asked[id]?.returned == true { asked[id] = nil }
            else { asked[id]?.flying = false; asked[id]?.heldBack = false }
        }
    }

    /// The app never received the whole request. Keep the fitted target or saved restore frame.
    public mutating func unsent(_ id: WindowID) {
        guard let a = asked[id], a.tries > 0 else { return }
        asked[id]?.tries = a.tries - 1
    }

    /// The person took hold of a window: what was asked of it before no longer counts, its way back neither.
    public mutating func touched(_ id: WindowID) {
        if asked.removeValue(forKey: id)?.back == true { before[id] = nil }
    }

    // MARK: The layouts

    /// The key of a workspace's layout now.
    func key(_ workspace: Int) -> TilingKey? { lastDisplay[workspace].map { TilingKey(workspace, $0) } }

    private mutating func arrange(_ workspace: Int, _ place: TilingShot.Place, _ here: [TilingWindow], focused: WindowID?) {
        let key = TilingKey(workspace, place.display)
        var slot = slots[key] ?? self.key(workspace).flatMap { slots[$0] } ?? Slot(layout: TileLayout(style: options.style))
        let fresh = slot.layout.windows.isEmpty && slot.away.values.allSatisfy(\.floating)
        slot.area = place.area
        let tiling = here.filter { !floats($0) }
        let gone = Set(tiling.filter(\.away).map(\.id)).union(waiting.keys), present = Set(tiling.filter { !$0.away }.map(\.id))
        // Windows that leave together each remember the layout with all of them in it.
        let whole = slot.layout
        if !gone.isEmpty { slot.remember(gone, beside: { Self.sibling(of: $0, in: whole) }) }
        if !slot.groups.isEmpty { slot.ungroup(Set(slot.all).subtracting(present)) }
        for id in slot.layout.windows where !present.contains(id) { slot.layout.remove(id, area: place.area) }
        slot.away = slot.away.filter { gone.contains($0.key) || present.contains($0.key) || $0.value.floating }
        // Restore neighbors before the windows that followed them, even after an edit while hidden.
        // Memories from different layouts can have the same position, so break ties by window ID.
        let returning = slot.away.compactMap { id, was -> (Int, WindowID)? in
            guard present.contains(id) else { return nil }
            return (was.whole.windows.firstIndex(of: id) ?? Int.max, id)
        }
        for (_, id) in returning.sorted(by: <) {
            guard let was = slot.away.removeValue(forKey: id) else { continue }
            bring(id, back: was, present, &slot)
            if let b = was.before { before[id] = b }
        }
        // Windows tiled for the first time keep the order they stand in; later ones come beside the focused one.
        let held = Set(slot.all)
        let new = tiling.filter { !$0.away && !held.contains($0.id) }
        let order = fresh ? new.sorted { ($0.frame.minX, $0.frame.minY, $0.id) < ($1.frame.minX, $1.frame.minY, $1.id) }
                          : new.sorted { $0.id < $1.id }
        var beside = fresh ? nil : slot.focused
        for w in order {
            insert(w.id, beside: beside, mirrored: !fresh && options.side == .before, &slot)
            beside = w.id
        }
        // In `floating` a window stays where it is put, so there is no frame to go back to.
        for w in tiling where !w.away && before[w.id] == nil && slot.layout.style != .floating { before[w.id] = w.frame }
        if !slot.zoomed.isEmpty { slot.zoomed = slot.zoomed.filter { slot.holds($0.key) || slot.away[$0.key]?.floating == false } }
        // Membership is already current. Only the area's shape can still change the splits.
        slot.layout.settle(place.area)
        if let f = focused, slot.holds(f) {
            slot.show(f)
            slot.focused = f
        }
        if let f = slot.focused, !slot.layout.contains(f) { slot.focused = nil }
        if slot.layout.style == .scrolling {
            slot.layout.reveal(slot.focused, area: place.area, gaps: options.gaps, minimums: needs(slot))
        }
        slots[key] = slot
        lastDisplay[workspace] = place.display
    }

    /// The frames to write: a window whose place in a scrolled strip is out of sight waits in the corner, at its size.
    private mutating func stow(_ frames: [WindowID: CGRect], _ area: CGRect, _ shot: TilingShot) -> [WindowID: CGRect] {
        var out = frames
        for (id, f) in frames {
            stowed[id] = nil
            guard let corner = shot.corner, id != shot.focused, !TileLayout.shows(f, in: area, displays: shot.displays) else { continue }
            out[id] = CGRect(origin: corner, size: f.size)
            stowed[id] = CGRect(x: area.midX - f.width / 2, y: f.minY, width: f.width, height: f.height).integral
        }
        return out
    }

    mutating func insert(_ id: WindowID, beside: WindowID?, mirrored: Bool, _ slot: inout Slot) {
        let neighbor = beside.flatMap { slot.layout.contains($0) ? $0 : nil } ?? slot.layout.windows.last
        // A window opened in a group joins it.
        if landing[id] == nil, let beside, slot.group(beside) != nil { return slot.join(id, to: beside, showing: false) }
        slot.layout.insert(id, beside: beside, area: slot.area)
        if let point = landing.removeValue(forKey: id), let drop = slot.layout.drop(id, at: point, area: slot.area, gaps: options.gaps, minimums: needs(slot)) {
            slot.layout.apply(drop, to: id, area: slot.area)
        } else if mirrored, let neighbor, neighbor != id {
            slot.layout.swap(id, neighbor)
        }
    }

    /// A window back from the Dock or from hiding takes the place it left, when the rest of the layout is as it was.
    /// Else it goes beside the window it was beside.
    func bring(_ id: WindowID, back was: Away, _ present: Set<WindowID>, _ slot: inout Slot) {
        if let mate = was.mates.last(where: { $0 != id && slot.holds($0) }) { return slot.join(id, to: mate, showing: false, mates: was.mates) }
        defer {
            // Whatever its memory held, it has a tile.
            if slot.group(id) == nil, !slot.layout.contains(id) { slot.layout.insert(id, beside: was.beside, area: slot.area) }
            if !was.mates.isEmpty, slot.group(id) == nil { slot.groups.append(TilingGroup(members: [id])) }
        }
        var whole = was.whole
        let now = Set(slot.layout.windows)
        for other in whole.windows where other != id && !now.contains(other) { whole.remove(other, area: slot.area) }
        var without = whole
        without.remove(id, area: slot.area)
        // How it is looked at, full or scrolled, is as it is now.
        (without.full, without.scroll) = (slot.layout.full, slot.layout.scroll)
        (whole.full, whole.scroll) = (slot.layout.full, slot.layout.scroll)
        guard without == slot.layout else { return slot.layout.insert(id, beside: was.beside, area: slot.area) }
        slot.layout = whole
        // Others still away left a layout without this one: theirs has it again too, so they find their places as well.
        for other in slot.away.keys where was.whole.contains(other) {
            var back = was.whole
            (back.full, back.scroll) = (whole.full, whole.scroll)
            var trimmed = back
            for id in back.windows where !whole.contains(id) { trimmed.remove(id, area: slot.area) }
            if trimmed == whole { slot.away[other]!.whole = back }
        }
    }

    static func sibling(of id: WindowID, in layout: TileLayout) -> WindowID? {
        let order = layout.windows
        guard let i = order.firstIndex(of: id) else { return nil }
        return i > 0 ? order[i - 1] : order.dropFirst().first
    }

    /// Where a workspace's windows go. Windows whose minimums don't fit side by side stack: the one used least shares its
    /// neighbor's tile until there is room again; the tree stays as it was asked for.
    public func frames(_ workspace: Int) -> [WindowID: CGRect] {
        guard let key = key(workspace), let slot = slots[key] else { return [:] }
        var (out, stacked) = tiles(workspace)
        if Self.strips(slot) { for g in slot.groups { if let f = slot.front(of: g), let t = out[f] { out[f] = TilingGroup.inner(t) } } }
        let order = slot.layout.windows
        for id in stacked {
            let i = order.firstIndex(of: id)!
            let host = order[..<i].last { out[$0] != nil && !stacked.contains($0) } ?? order[i...].first { out[$0] != nil && !stacked.contains($0) }
            guard let host, var f = out[host] else { continue }
            // One wider or higher than that tile lies over the next, and not off the display.
            if let m = minimums[id], let box = options.gaps.inset(slot.area) {
                let end = CGPoint(x: max(box.x0 + box.width, f.maxX), y: max(box.y0 + box.height, f.maxY))
                f.size = CGSize(width: max(f.width, min(m.width, box.width)), height: max(f.height, min(m.height, box.height)))
                f.origin = CGPoint(x: min(f.minX, end.x - f.width), y: min(f.minY, end.y - f.height))
            }
            out[id] = f
        }
        for g in slot.groups { if let f = slot.front(of: g).flatMap({ out[$0] }) { for m in g.members { out[m] = f } } }
        return slot.zoomed.isEmpty ? out : zoomed(out, slot)
    }

    /// The tiles of the windows that have one of their own, and the windows that share another's.
    func tiles(_ workspace: Int) -> (own: [WindowID: CGRect], stacked: [WindowID]) {
        guard let key = key(workspace), let slot = slots[key], slot.layout.style != .floating else { return ([:], []) }
        let lone = self.lone(slot)
        let least = needs(slot)
        func solve(_ l: TileLayout) -> [WindowID: CGRect] {
            // A strip scrolls on what is solved: a window stacked or rounded up moves the columns after it.
            var l = l
            if l.style == .scrolling { l.reveal(slot.focused, area: slot.area, gaps: options.gaps, minimums: least) }
            let out = l.frames(in: slot.area, gaps: options.gaps, minimums: least, loneMax: lone)
            guard !l.full, let more = roundedUp(l, out, slot, least) else { return out }
            l.reveal(slot.focused, area: slot.area, gaps: options.gaps, minimums: more)
            return l.frames(in: slot.area, gaps: options.gaps, minimums: more, loneMax: lone)
        }
        guard !slot.layout.full, !fits(slot.layout, slot.area, least) else { return (solve(slot.layout), []) }
        let order = slot.layout.windows
        var rank = Dictionary(uniqueKeysWithValues: order.enumerated().map { ($0.element, recent.count + $0.offset) })
        for (i, id) in recent.enumerated().reversed() where rank[id] != nil { rank[id] = i }
        if let f = slot.focused { rank[f] = -1 }
        let byUse = order.sorted { rank[$0]! > rank[$1]! }
        var out = Set<WindowID>()
        func left() -> TileLayout {
            var l = slot.layout
            for id in order where out.contains(id) { l.remove(id, area: slot.area) }
            return l
        }
        // Stop at the first fit. Rebuilding that same tree for every surviving window
        // used to cost the most when just one window needed to share a tile.
        var kept = slot.layout
        for id in byUse {
            out.insert(id)
            kept = left()
            if fits(kept, slot.area, least) { break }
        }
        // The last removal was necessary. Try the earlier ones again in reverse order.
        for id in byUse.prefix(out.count - 1).reversed() {
            out.remove(id)
            let candidate = left()
            if fits(candidate, slot.area, least) { kept = candidate } else { out.insert(id) }
        }
        return (solve(kept), byUse.filter(out.contains))
    }

    /// The minimums with what windows rounded these tiles up to, as far as there is room. Nil when none did.
    private func roundedUp(_ layout: TileLayout, _ tiles: [WindowID: CGRect], _ slot: Slot, _ least: [WindowID: CGSize]) -> [WindowID: CGSize]? {
        var out = least
        for (id, r) in rounded.sorted(by: { $0.key < $1.key }) {
            guard let t = tiles[id] else { continue }
            // A group's window is its strip less high than its tile.
            let strip = slot.group(id) != nil && Self.strips(slot) ? t.height - TilingGroup.inner(t).height : 0
            for (side, length, tile) in [(\CGSize.width, r.width, t.width), (\.height, r.height + strip, t.height)] where length > tile && length - tile <= Self.grid {
                var more = out
                more[id, default: .zero][keyPath: side] = length
                if fits(layout, slot.area, more) { out = more }
            }
        }
        return out == least ? nil : out
    }

    private func fits(_ layout: TileLayout, _ area: CGRect, _ minimums: [WindowID: CGSize]) -> Bool {
        guard !minimums.isEmpty, let root = layout.root, let box = options.gaps.inset(area),
              layout.windows.contains(where: { minimums[$0] != nil }) else { return true }
        if case .window = root { return true }
        let solver = TileSolver(root, in: box, gap: options.gaps.inner, minimums: minimums)
        return solver.fits(root, in: box, scrolling: layout.style == .scrolling)
    }

    /// The write that puts a window on its tile, or nil when it is there, stays where it landed when asked, or has been
    /// asked often enough.
    private mutating func move(_ w: TilingWindow, to target: CGRect, back: Bool = false, revision: Bool = false) -> TilingMove? {
        // Tiled again before it was back: its frame from before is owed as any tile's is.
        if !back, asked[w.id]?.back == true { asked[w.id] = nil }
        let a = asked[w.id].flatMap { $0.back == back && Self.near($0.tile ?? $0.goal, target) ? $0 : nil }
        let target = a?.tile == nil ? target : (a?.target ?? target)
        if Self.near(w.frame, target) { return nil }
        if let a, let landed = a.landed, Self.near(w.frame, landed) { return nil }
        // Another window's rollback can wake the whole workspace. Leave a late cell-grid rounding alone.
        if let a, !back, let landed = a.landed, Self.near(landed, target),
           Self.roundedDown(w.frame, target) { return nil }
        // On its way there already: asking again would only use up a try.
        if a?.flying == true {
            asked[w.id]?.heldBack = true
            return nil
        }
        let tries = a?.tries ?? 0
        guard tries < Self.mostTries else { return nil }
        var next = Asked(from: w.frame, target: target, tile: a?.tile, landed: nil, tries: tries + 1, answered: a?.answered ?? false, back: back)
        if let a {
            next.priorWidthTries = a.priorWidthTries
            next.priorHeightTries = a.priorHeightTries
        } else if revision, let prior = asked[w.id], !prior.back {
            let landed = w.frame
            // A new width after learning a minimum must not reset the budget for an unchanged height.
            func priorTries(_ side: KeyPath<CGRect, CGFloat>, _ spent: Int) -> Int {
                // A slow write can land between scans and roll back during the revised request.
                let start = min(landed[keyPath: side], prior.from[keyPath: side])
                guard spent > 0 || target[keyPath: side] - start > Self.grid,
                      abs(target[keyPath: side] - prior.goal[keyPath: side]) <= Self.close else { return 0 }
                return min(Self.mostTries, spent + prior.tries)
            }
            next.priorWidthTries = priorTries(\.width, prior.priorWidthTries)
            next.priorHeightTries = priorTries(\.height, prior.priorHeightTries)
        }
        // Every path (including a rollback or a staged write) goes through this final
        // check. A changed width can still be tried without asking for height again.
        if next.priorWidthTries + tries >= Self.mostTries, target.width > w.frame.width {
            next.target.size.width = w.frame.width
        }
        if next.priorHeightTries + tries >= Self.mostTries, target.height > w.frame.height {
            next.target.size.height = w.frame.height
        }
        if next.target != target {
            next.limited = target
            if Self.near(w.frame, next.target) {
                next.landed = w.frame
                next.tries = tries
                asked[w.id] = next
                return nil
            }
        }
        asked[w.id] = next
        return TilingMove(id: w.id, pid: w.pid, from: w.frame, to: next.target)
    }

    /// Seen smaller than the minimum learned: it was busy then, not at its least.
    private mutating func disprove(_ w: TilingWindow) {
        guard asked[w.id]?.flying != true, let m = minimums[w.id], w.frame.width < m.width - Self.close || w.frame.height < m.height - Self.close else { return }
        minimums[w.id] = CGSize(width: min(m.width, w.frame.width), height: min(m.height, w.frame.height))
    }

    /// Electron and Chromium apps can accept `AXSize` synchronously, report the target frame during settle, and clamp
    /// wider or taller 40 to 100 ms later. Catching that in-place bounce before solving learns the floor in one pass
    /// instead of flickering the rejected target back onto the window.
    private mutating func noteBounce(_ w: TilingWindow) {
        guard var a = asked[w.id], !a.flying, !a.back, let landed = a.landed, Self.near(landed, a.target),
              abs(w.frame.minX - landed.minX) <= Self.grid, abs(w.frame.minY - landed.minY) <= Self.grid else { return }
        // An exact landing followed by a loss can look like both a movie and a larger floor on the other axis.
        // Keep the original target and attempt count. A real minimum still participates in the next layout.
        if a.accepted && Self.shrank(w.frame, below: a.goal) {
            if w.frame.width > a.goal.width + Self.grid || w.frame.height > a.goal.height + Self.grid {
                _ = learn(w.id, now: w.frame, target: a.goal)
            }
            return
        }
        if fitMovie(w.id, a, w.frame) { return }
        guard w.frame.width > a.goal.width + Self.close || w.frame.height > a.goal.height + Self.close else { return }
        learn(w.id, now: w.frame, target: a.goal)
        a.landed = w.frame
        asked[w.id] = a
    }

    // MARK: Windows that come and go

    /// Native tabs in Finder, Ghostty, and Safari can differ by cell-grid rounding or a tab/status bar height when
    /// switching tabs. Tiled siblings on the same workspace occupy disjoint tiles, so this keeps tab swaps unambiguous.
    public static func tabNear(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) <= 8 && abs(a.minY - b.minY) <= 8
            && abs(a.width - b.width) <= 8 && abs(a.height - b.height) <= 36
    }

    /// A native tab that comes to the front is another window of the app at the place of one that went (closed, or no
    /// longer drawn): it takes its slot.
    private mutating func swapTabs(_ now: [WindowID: TilingWindow]) -> [WindowID: WindowID] {
        var swapped: [WindowID: WindowID] = [:]
        var came = now.values.filter { !$0.away && seen[$0.id]?.away != false }.sorted { $0.id < $1.id }
        guard !came.isEmpty else { return swapped }
        for gone in seen.values.filter({ !$0.away && now[$0.id]?.away != false }).sorted(by: { $0.id < $1.id }) {
            let spots = [gone.frame, asked[gone.id]?.target, asked[gone.id]?.landed].compactMap { $0 }
            guard let i = came.firstIndex(where: { w in
                w.pid == gone.pid && w.workspace == gone.workspace && spots.contains { Self.tabNear($0, w.frame) }
            }) else { continue }
            let new = came.remove(at: i).id
            swapped[gone.id] = new
            rename(gone.id, to: new)
        }
        return swapped
    }

    /// `new` has the place of `old`, and floats as it did: to a person they are one window. What else is known of `new`
    /// stays, and of `old` too, which can be a tab that isn't in front and comes out again.
    mutating func rename(_ old: WindowID, to new: WindowID) {
        for key in slots.keys {
            slots[key]!.away[new] = nil
            // Two windows of one group once, tabs of one now: one place is enough.
            if slots[key]!.holds(old) { slots[key]!.take(new) }
            slots[key]!.layout.replace(old, with: new)
            for i in slots[key]!.groups.indices { slots[key]!.groups[i].members = slots[key]!.groups[i].members.map { $0 == old ? new : $0 } }
            if slots[key]!.focused == old { slots[key]!.focused = new }
            if let z = slots[key]!.zoomed.removeValue(forKey: old) { slots[key]!.zoomed[new] = z }
            if let a = slots[key]!.away.removeValue(forKey: old) {
                var whole = a.whole
                whole.replace(old, with: new)
                slots[key]!.away[new] = Away(whole: whole, beside: a.beside, mates: a.mates, floating: a.floating, before: a.before)
            }
            for id in slots[key]!.away.keys {
                slots[key]!.away[id]!.whole.replace(old, with: new)
                if slots[key]!.away[id]!.beside == old { slots[key]!.away[id]!.beside = new }
                slots[key]!.away[id]!.mates = slots[key]!.away[id]!.mates.map { $0 == old ? new : $0 }
            }
        }
        func carry<T>(_ d: inout [WindowID: T]) { if d[new] == nil, let v = d[old] { d[new] = v } }
        choice[new] = choice[old]
        carry(&ruling)
        // A window owed nothing is where the person has it, its other tabs too.
        if before[old] == nil { before[new] = nil }
        if let s = stowed.removeValue(forKey: old) { stowed[new] = s }
        carry(&before); carry(&minimums); carry(&rounded); carry(&lessons); carry(&roundings); carry(&asked); carry(&landing)
        // The old tab's settle watches the old id: no settle ends the new one's flight, so it isn't in flight (R-TS5).
        asked[new]?.flying = false
        asked[new]?.heldBack = false
        recent = recent.map { $0 == old ? new : $0 }
    }

    /// Drops what is known of windows that closed, and their places on workspaces they left.
    private mutating func forget(_ now: [WindowID: TilingWindow]) {
        func alive<T>(_ d: inout [WindowID: T]) { if d.keys.contains(where: { now[$0] == nil }) { d = d.filter { now[$0.key] != nil } } }
        alive(&before); alive(&choice); alive(&ruling); alive(&minimums); alive(&rounded); alive(&lessons); alive(&roundings); alive(&asked); alive(&landing); alive(&stowed)
        recent.removeAll { now[$0] == nil }
        claimed.formIntersection(now.keys)
        for key in slots.keys {
            // Removing one window can turn an automatic split. Always remove in layout order.
            let left = slots[key]!.all.filter { now[$0]?.workspace != key.workspace && waiting[$0] == nil }
            if !left.isEmpty { slots[key]!.ungroup(Set(left)) }
            for id in left {
                slots[key]!.layout.remove(id, area: slots[key]!.area)
                slots[key]!.zoomed[id] = nil
            }
            slots[key]!.away = slots[key]!.away.filter { $0.value.floating ? now[$0.key] != nil : now[$0.key]?.workspace == key.workspace || waiting[$0.key] != nil }
        }
    }

    /// Whether two frames are the same to a person and to an app's grid.
    public static func near(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) <= close && abs(a.minY - b.minY) <= close
            && abs(a.width - b.width) <= close && abs(a.height - b.height) <= close
    }
}
