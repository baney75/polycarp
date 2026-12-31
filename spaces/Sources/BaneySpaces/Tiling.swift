import AppKit
import ApplicationServices
import BaneySpacesCore

/// Tiling in the app. It looks when something changed (a scan landed, a switch ended, a display, the settings), lets
/// `TilingEngine` decide, writes the frames off the main thread and reports where they landed. While no workspace in
/// sight tiles it reads nothing, and it never writes while a switch, a drag or a press of the mouse is under way.
final class Tiling {
    unowned let spaces: Spaces
    var engine = TilingEngine()
    /// What is shown of tiling changed (`TilingState`).
    var onChange: () -> Void = {}

    /// Apps are being asked, or frames written: a look asked for meanwhile comes as soon as that returns, never after a
    /// settle (spec/tiling-speed.md R-TS4).
    private var busy = false
    private var again = false
    private var soon: DispatchWorkItem?
    private var soonDue = 0.0
    private var answers: [WindowID: TilingAnswer] = [:]
    private var recovery = TilingRecovery()
    private var waitingForRelease = false
    private var releaseMonitor: Any?
    private var bundles: [pid_t: String] = [:]
    /// Windows drawn a moment after they were scanned, and how often they were waited for.
    private var waits: [WindowID: Int] = [:]
    /// What the looks answer, for timing.log (`TileCauses`), and the windows a frame was ever asked for.
    var causes = TileCauses()
    /// Each close and move, until its writes stop (spec/tiling-speed.md R-TS10).
    var actions = TileActions()
    private var flush: Timer?
    /// R-TS13: each app's windows when its `new` cause came, and the trace line each skipped new window last had.
    private var newBefore: [pid_t: Set<WindowID>] = [:]
    private var skips: [String: String] = [:]
    private var placed: Set<WindowID> = []
    private var writes = TilingWrites()
    func cancelConfirmation(_ id: WindowID) { writes.cancelConfirmation(id) }
    private var watching = false
    var loaded = false
    var titleKey = Data()
    var facts: [WindowID: TilingFacts] = [:]
    var saving: DispatchWorkItem?
    var savedLast: Data?
    /// The press on a tiled window under way, or just let go (`TilingDrags.swift`).
    var drag: TilingDrag?
    var dragLetGo = false
    var dragTimer: Timer?
    var escape: Any?
    lazy var outline = TilingOutline()
    lazy var hud = TilingHUD()
    lazy var probe = TilingProbeRun(tiling: self)
    var strips: TilingStrips?

    init(spaces: Spaces) { self.spaces = spaces }
    deinit { if let releaseMonitor { NSEvent.removeMonitor(releaseMonitor) } }

    /// Takes surfaces.json. Nothing is read or moved when it turns nothing on or off.
    func settingsChanged() {
        guard readSettings() else { return }
        onChange()
        look()
        drawStrips()
    }

    /// The layout or its state changed: what is kept, and what the bar shows.
    func changed() {
        saveSoon()
        onChange()
        drawStrips()
    }

    @discardableResult
    private func readSettings() -> Bool {
        let next = engine.options.reloaded(SurfacesStore.shared.current.tiling, agentWorkspace: Spaces.agentWorkspace)
        guard next != engine.options else { return false }
        engine.apply(next)
        return true
    }

    /// A window got the focus: the next one opened goes beside it.
    func focused(_ id: WindowID) {
        if engine.wanted(on: inSight), engine.focused(id) { lookSoon(0) }
    }

    /// A look a moment from now, the earliest asked for.
    func lookSoon(_ seconds: TimeInterval) {
        let due = CFAbsoluteTimeGetCurrent() + seconds
        guard TilingSoon.replaces(pending: soon == nil ? nil : soonDue, asked: due) else { return }
        soon?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.soon = nil
            self?.look()
        }
        (soon, soonDue) = (work, due)
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    /// Brings the workspaces in sight in line with their windows. Called whenever any of that may have changed.
    func look() {
        guard engine.wanted(on: inSight) else { return }
        guard !busy else { again = true; return }
        watch()
        // Mid-drag the window is the person's; the release looks again, and this in case it doesn't.
        guard NSEvent.pressedMouseButtons & 1 == 0, drag?.phase ?? .still == .still else {
            waitingForRelease = true
            return lookSoon(0.1)
        }
        waitingForRelease = false
        if engine.options.agentWorkspace != Spaces.agentWorkspace { readSettings() }
        load()
        guard let view = spaces.tilingView(bar: Self.reach) else { return }
        var facts = view.facts
        // Titles only of apps a rule asks words of; they stay in memory.
        let ruled = engine.options.ruled
        let titled = ruled.rules.contains { $0.title != nil }
        for i in facts.indices {
            let id = facts[i].id
            facts[i].answer = facts[i].usingCache(answers[id])
            answers[id] = facts[i].answer
            facts[i].bundle = bundle(of: facts[i].pid)
            if titled, ruled.readsTitles(of: facts[i].bundle) { facts[i].title = spaces.title(of: facts[i].id) }
        }
        let now = Self.uptime
        if let delay = recovery.next(after: now) { lookSoon(delay) }
        let ask = TilingRead.toAsk(facts, shown: Set(view.shown.keys), options: engine.options)
            .filter { Windows.isResponsive($0.pid) && !recovery.waiting($0.id, at: now, responsive: true) }
        guard ask.isEmpty else { return question(ask, view.windows) }
        let clock = OpenClock("tile"), looked = Self.uptime
        claim(facts)
        var shot = TilingRead.shot(facts, shown: view.shown, focused: view.focused)
        (shot.displays, shot.corner) = (view.displays, Geometry.hidingSpot(screens: view.displays))
        let moves = engine.plan(shot)
        spaces.stowed = engine.stowed
        for (old, new) in engine.swaps { spaces.model.tab(old, became: new) }
        let late = waitForLate(facts, Set(view.shown.keys))
        let at = Dictionary(facts.map { ($0.id, $0.workspace) }, uniquingKeysWith: { a, _ in a })
        forget(facts)
        saveSoon()
        var go: [TilingMove] = []
        for m in moves {
            if recovery.deferWrite(m, at: now, responsive: Windows.isResponsive(m.pid)) { engine.unsent(m.id) }
            else { go.append(m) }
        }
        causes.looked(shown: Set(view.shown.keys), wrote: go.map { TileCauses.Wrote(pid: $0.pid, workspace: at[$0.id] ?? 0, new: false) })
        traceSkips(facts, Set(view.shown.keys), wrote: Set(go.map(\.id)), waiting: late, now: now)
        // Let frame writes run in parallel with the main thread updating borders and tab strips.
        if !go.isEmpty {
            let answered = causes.answer(now: looked, wrote: go.map { TileCauses.Wrote(pid: $0.pid, workspace: at[$0.id] ?? 0, new: !placed.contains($0.id)) })
            placed.formUnion(go.map(\.id))
            write(go, view.windows, clock, Timed(causes: answered, looked: looked), at)
        }
        onChange()
        drawStrips()
    }

    /// A cause a look will answer (spec/tiling-speed.md R-TS2).
    func cause(_ c: TileCauses.Cause) {
        if c.kind == .new, let pid = c.pid, !causes.waitsForNew(pid: pid, now: c.at) {
            newBefore[pid] = Set(facts.values.filter { $0.pid == pid }.map(\.id))
        }
        causes.add(c)
    }

    /// R-TS13: a trace line for each window of a pending `new` cause this look wrote no frame for, when its reason changed.
    private func traceSkips(_ facts: [TilingFacts], _ shown: Set<Int>, wrote: Set<WindowID>, waiting: Set<WindowID>, now: Double) {
        let at = Self.uptime
        let pids = Set(causes.pending.compactMap { $0.kind == .new ? $0.pid : nil }).filter { causes.waitsForNew(pid: $0, now: at) }
        var seen: [String: String] = [:]
        for pid in pids {
            let fresh = facts.filter { $0.pid == pid && newBefore[pid]?.contains($0.id) != true && !placed.contains($0.id) }
            if fresh.isEmpty { seen["\(pid)"] = "id=- pid=\(pid) why=not-in-model" }
            for f in fresh where !wrote.contains(f.id) {
                let why = TilingRead.skipped(f, shown: shown, silent: recovery.waiting(f.id, at: now), waited: waiting.contains(f.id))
                seen["\(pid) \(f.id)"] = "id=\(f.id) pid=\(pid) why=\(why)"
            }
        }
        for (key, line) in seen where skips[key] != line { Trace.log("tile new skip \(line)") }
        skips = seen
        newBefore = newBefore.filter { pids.contains($0.key) }
    }

    static var uptime: Double { ProcessInfo.processInfo.systemUptime }

    /// A close or move whose writes are timed (R-TS10); its line comes once they stop.
    func action(_ kind: TileActions.Kind, how: String, at: Double, workspace: Int) {
        // A quit or a move of several windows at once is one action.
        guard !actions.open.contains(where: { $0.kind == kind && $0.how == how && $0.at == at && $0.workspace == workspace }) else { return }
        actions.begin(kind, how: how, at: at, workspace: workspace)
        guard flush == nil else { return }
        flush = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] timer in
            guard let self else { return timer.invalidate() }
            // A close whose workspace left sight before any write wasn't missed: nothing writes there out of sight.
            let shown = self.inSight
            let done = self.actions.due(now: Self.uptime).filter { $0.last != nil || shown.contains($0.workspace) }
            if self.actions.open.isEmpty { timer.invalidate(); self.flush = nil }
            guard !done.isEmpty else { return }
            let epoch = Int(Date().timeIntervalSince1970)
            // A probe's own actions are its numbers, not real use: they stay out of timing.log (R-TS12.12).
            let lines = done.filter { Self.probeHook?(.action($0)) != true }.map { TileActions.line(epoch: epoch, $0) }
            guard !lines.isEmpty else { return }
            let url = Spaces.folder.appendingPathComponent("timing.log")
            DispatchQueue.global(qos: .utility).async { TimingLog.append(lines.joined(separator: "\n"), to: url) }
        }
    }

    /// Windows leaving their workspaces together (a quit, a move of several): timed on each workspace in sight where
    /// one was tiled and another tiled window stays (R-TS10). Out of sight, no look writes there until it is shown.
    func left(_ ids: Set<WindowID>, how: String, at: Double) {
        let shown = inSight
        for (workspace, others) in engine.staying(after: ids) where others > 0 && shown.contains(workspace) {
            recovery.transition(at: Self.uptime)
            action(.close, how: how, at: at, workspace: workspace)
        }
        // The space is filled now: no lookSoon, no scan, no settle first (R-TS8).
        look()
    }

    /// The workspaces in sight, and the agent workspace while a probe runs (spec/tiling-speed.md R-TS12).
    var inSight: [Int] { spaces.shownWorkspaces + (spaces.probe.map { [$0.workspace] } ?? []) }

    /// What the probe hears of the timing results, on the main thread: the same ones timing.log gets. It answers true for
    /// its own, which timing.log doesn't get.
    enum ProbeHeard {
        case timed(TileCauses.Cause, asked: Double, landed: Double?)
        case action(TileActions.Action)
        case wrote([WindowID])
    }
    static var probeHook: ((ProbeHeard) -> Bool)?

    /// The causes one write answers, and when its look began; the rest of each line comes as the write goes on.
    struct Timed {
        var causes: [TileCauses.Cause]
        var looked: Double
        var asked = 0.0
        var moves = 0

        /// Off the main thread, as `OpenClock` does.
        func log(landed: Double?) {
            let causes = causes.filter { Tiling.probeHook?(.timed($0, asked: asked, landed: landed)) != true }
            guard !causes.isEmpty else { return }
            let epoch = Int(Date().timeIntervalSince1970)
            let lines = causes.map { TileCauses.line(epoch: epoch, $0, looked: looked, asked: asked, landed: landed, moves: moves) }
            let url = Spaces.folder.appendingPathComponent("timing.log")
            DispatchQueue.global(qos: .utility).async { TimingLog.append(lines.joined(separator: "\n"), to: url) }
        }
    }

    private func desktopChanged() {
        guard engine.wanted(on: inSight) else { return }
        recovery.transition(at: Self.uptime)
        lookSoon(0)
    }

    /// Off: nothing is watched. On: an app shown, hidden or taken to another desktop changes what is in sight.
    private func watch() {
        guard !watching else { return }
        watching = true
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didHideApplicationNotification, NSWorkspace.didUnhideApplicationNotification,
                     NSWorkspace.activeSpaceDidChangeNotification] {
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                // The strips are on every desktop: they go now, not only if the look gets as far as them.
                if note.name == NSWorkspace.activeSpaceDidChangeNotification { self?.drawStrips() }
                self?.desktopChanged()
            }
        }
        // A borderless video can leave full screen without changing Spaces. The bar reappears.
        NotificationCenter.default.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: nil, queue: .main) { [weak self] note in
            guard let bar = note.object as? NSWindow, Self.isBar(bar), bar.occlusionState.contains(.visible) else { return }
            self?.desktopChanged()
        }
        // The polling fallback also covers a missed mouse-up or a drag still settling.
        releaseMonitor = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseUp) { [weak self] _ in
            if self?.waitingForRelease == true { self?.lookSoon(0) }
        }
        // Polycarp's bar takes another height, comes or goes.
        for name in [SurfacesStore.didChange, StyleSheetStore.didChange, NSWindow.didResizeNotification] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                if (note.object as? NSWindow).map(Self.isBar) ?? true { self?.lookSoon(0.05) }
            }
        }
    }

    private static func isBar(_ w: NSWindow) -> Bool {
        w.level.rawValue == Int(CGWindowLevelForKey(.normalWindow)) + BarLayout.levelBelowWindows
    }

    /// How far Polycarp's bar reaches into a display, from its top. Uses `TopBar.reservedFrames` so a bar temporarily
    /// hidden for a full-screen app still keeps its place reserved for tiled windows behind it (`spec/bar.md`).
    static func reach(into display: DisplayKey) -> CGFloat {
        guard let screen = NSScreen.screens.first(where: { Windows.key(of: $0) == display }) else { return 0 }
        return TilingRead.reach(of: TopBar.reservedFrames, into: screen.frame)
    }

    private func bundle(of pid: pid_t) -> String {
        if let b = bundles[pid] { return b }
        let b = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier ?? ""
        bundles[pid] = b
        return b
    }

    private func forget(_ facts: [TilingFacts]) {
        self.facts = Dictionary(facts.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let ids = Set(facts.map(\.id)), pids = Set(facts.map(\.pid))
        placed.formIntersection(ids)
        answers = answers.filter { ids.contains($0.key) }
        recovery.keep(facts)
        waits = waits.filter { ids.contains($0.key) }
        bundles = bundles.filter { pids.contains($0.key) }
    }

    /// A window just opened may not be drawn yet, and no event says when it is. Four looks wait for it, or every look
    /// while its app's `new` cause is pending (R-TS13). The windows still waited for.
    private func waitForLate(_ facts: [TilingFacts], _ shown: Set<Int>) -> Set<WindowID> {
        let at = Self.uptime, pids = Dictionary(facts.map { ($0.id, $0.pid) }, uniquingKeysWith: { a, _ in a })
        let late = TilingRead.late(facts, shown: shown, known: { id in
            !causes.keepsWaiting(pid: pids[id] ?? 0, looks: waits[id, default: 0], now: at)
        })
        guard !late.isEmpty else { return late }
        let least = late.map { waits[$0, default: 0] }.min() ?? 0
        for id in late { waits[id, default: 0] += 1 }
        lookSoon(TileCauses.lateWait(looks: least))
        return late
    }

    // MARK: Asking and writing, off the main thread

    private func question(_ list: [TilingFacts], _ windows: [WindowID: Window]) {
        busy = true
        let ask = list.compactMap { f in windows[f.id].map { (f, $0) } }
        Spaces.axQueue.async { [weak self] in
            let read = Lanes.map(ask, by: \.0.pid) { f, w in (f.id, w.tilingAnswer(screenSized: f.screenSized)) }
            DispatchQueue.main.async {
                guard let self else { return }
                for (id, answer) in read {
                    self.answers[id] = answer ?? self.answers[id]
                    if answer != nil { self.recovery.answered(id) }
                    else { self.recovery.missed(id, at: Self.uptime, responsive: windows[id].map { Windows.isResponsive($0.pid) } ?? false) }
                }
                self.ready()
                self.look()
            }
        }
    }

    /// Asks for every frame, the apps side by side and each app's windows in turn; which were asked for whole.
    static func place(_ list: [(TilingMove, Window)], screens: [CGRect], while allowed: @escaping @Sendable () -> Bool) -> [(WindowID, Bool)] {
        Lanes.map(list, by: \.0.pid) { m, w in
            let display = screens.first { $0.contains(CGPoint(x: m.to.midX, y: m.to.midY)) }
            return (m.id, w.place(m.to, from: m.from, display: display, while: allowed))
        }
    }

    /// The left button is down, read on any thread.
    private static var pressed: Bool { CGEventSource.buttonState(.combinedSessionState, button: .left) }

    private func write(_ moves: [TilingMove], _ windows: [WindowID: Window], _ clock: OpenClock, _ timed: Timed, _ spots: [WindowID: Int]) {
        busy = true
        let list = moves.compactMap { m in windows[m.id].map { (m, $0) } }
        let gate = Window.gate
        let pass = gate.pass
        // The windows are this write's from its start, so an older settle watching them gives them up at once (R-TS4).
        let serial = writes.wrote(Set(list.map(\.0.id)))
        let screens = Windows.screens()
        Spaces.axQueue.async { [weak self] in
            let wrote = Tiling.place(list, screens: screens, while: { gate.open(pass) && !Tiling.pressed })
            DispatchQueue.main.async {
                guard let self else { return }
                clock.shown()
                var timed = timed
                (timed.asked, timed.moves) = (Self.uptime, moves.count)
                // One a switch or a press got in front of was never asked; one whose app didn't answer is asked later.
                // Cut off by a switch or a press: looked at again shortly, not at once, so a closed gate isn't spun on.
                let targets = Dictionary(uniqueKeysWithValues: moves.map { ($0.id, $0.to) })
                var cut = false
                for (id, whole) in wrote where !whole {
                    self.engine.unsent(id)
                    if gate.open(pass), !Tiling.pressed, let w = windows[id] {
                        self.recovery.missed(id, at: Self.uptime, responsive: Windows.isResponsive(w.pid), target: targets[id])
                    } else { cut = true }
                }
                let ids = Set(wrote.filter(\.1).map(\.0))
                for id in ids { self.recovery.answered(id) }
                if let delay = self.recovery.next(after: Self.uptime) { self.lookSoon(delay) }
                _ = Self.probeHook?(.wrote(Array(ids)))
                self.actions.wrote(wrote.filter(\.1).compactMap { w in spots[w.0].map { (id: w.0, workspace: $0) } }, looked: timed.looked, at: Self.uptime)
                self.writes.done(Set(wrote.filter { !$0.1 }.map(\.0)), serial)
                self.engine.flying(ids)
                let again = self.ready()
                self.settle(ids, targets,
                            from: Dictionary(uniqueKeysWithValues: moves.map { ($0.id, $0.from) }), pass, serial, timed)
                if again { self.look() } else if cut { self.lookSoon(0.03) }
            }
        }
    }

    /// Waits until the windows hold still, then tells the engine where they are. One on its tile at once is done; one
    /// that isn't is given a quarter of a second, since some apps lay out late. It only reports: looks go on meanwhile,
    /// and a window a newer write took is that write's to report (R-TS4).
    private func settle(_ all: Set<WindowID>, _ targets: [WindowID: CGRect], from: [WindowID: CGRect], _ pass: Int, _ serial: Int, _ timed: Timed,
                        last: [WindowID: CGRect] = [:], still: Int = 0, looks: Int = 0) {
        DispatchQueue.main.asyncAfter(deadline: .now() + TilingWrites.settleDelay(looks)) { [weak self] in
            guard let self else { return }
            let ids = self.writes.own(all, serial)
            guard !ids.isEmpty || all.isEmpty else { return timed.log(landed: nil) }
            // A switch or a drag owns the windows now: what is seen here isn't their app's answer.
            guard Window.gate.open(pass) else {
                timed.log(landed: nil)
                self.engine.grounded(ids)
                self.writes.done(ids, serial)
                return self.look()
            }
            let now = WindowMoves.bounds(of: ids)
            let complete = now.count == ids.count
            let there = complete && now.allSatisfy { id, f in targets[id].map { TilingEngine.near(f, $0) } ?? true }
            let held = now == last ? still + 1 : 0
            // Once every window moved from its prior frame and held still across two reads (~48 ms), a cell-grid or
            // minimum-size clamp has settled; an unmoved window gets one extra read in case its app is slow to start.
            let moved = !now.isEmpty && now.allSatisfy { id, f in from[id].map { !TilingEngine.near(f, $0) } ?? true }
            guard there || complete && held >= (moved ? 2 : 3) || looks >= 10 else {
                return self.settle(all, targets, from: from, pass, serial, timed, last: now, still: held, looks: looks + 1)
            }
            timed.log(landed: complete && !ids.isEmpty && ids.count == all.count ? Self.uptime : nil)
            // Graded first: grading reads whether a plan held a window back, and ends the flight of each it grades.
            let look = self.engine.landed(now, targets: targets)
            self.engine.grounded(ids.subtracting(now.keys))
            self.confirm(ids, pass, serial)
            if look || !complete { self.look() }
        }
    }

    private func confirm(_ ids: Set<WindowID>, _ pass: Int, _ serial: Int) {
        let check = Set(engine.confirming(ids).keys)
        writes.done(ids, serial, confirming: check)
        guard !check.isEmpty else { return }
        for delay in TilingWrites.checks {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self else { return }
                let allowed = self.spaces.active && Window.gate.open(pass) && !Self.pressed && self.drag == nil
                let targets = self.engine.confirming(check).filter { id, _ in
                    self.spaces.model.workspace(of: id).map(self.spaces.model.isShown) == true
                }
                if self.writes.needsLook(check, serial, final: delay == TilingWrites.checks.last,
                                         allowed: allowed, targets: targets, read: WindowMoves.bounds(of:)) {
                    self.look()
                }
            }
        }
    }

    /// The apps are done with; whether a look was asked for meanwhile.
    @discardableResult
    private func ready() -> Bool {
        defer { again = false }
        busy = false
        return again
    }
}

extension Window {
    /// Asks the app, off the main thread, whether this window can take a tile. Nil when it doesn't answer.
    func tilingAnswer(screenSized: Bool) -> TilingAnswer? {
        guard Windows.isResponsive(pid) else { return nil }
        var settable = DarwinBoolean(false)
        guard element.checked(AXUIElementIsAttributeSettable(element, kAXSizeAttribute as CFString, &settable), call: "size settable") else { return nil }
        return TilingAnswer(resizable: settable.boolValue, fullScreen: screenSized && isFullScreen, screenSized: screenSized)
    }
}
