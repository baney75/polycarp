import AppKit
import BaneySpacesCore

/// Moves real windows to match the workspace model. Hidden windows wait at the bottom-right
/// corner of the screen, so every app keeps running and nothing is minimized or closed.
///
/// A window is hidden exactly when `saved` holds its frame. That record, not where the window
/// happens to sit, decides what to show, so a display change or an app nudging its own window
/// can't make BaneySpaces lose track of it.
final class Spaces {
    var model = Workspaces()
    private var saved: SavedFrames
    private var windows: [WindowID: Window] = [:]
    private(set) var switching = false { didSet { updateGate() } }
    /// Set once the target workspace's windows are shown and focused (`done`) while leaving windows park in the background.
    /// Tiling can arrange the target workspace immediately without waiting on the previous workspace's park settle.
    private(set) var parking = false { didSet { updateGate() } }
    private func updateGate() { Window.gate.set(shut: switching && !parking) }
    /// Last WindowServer snapshot captured by `refresh`, reused by `fullScreen(among:)` and `scanStart`.
    private var lastSnapshot: Windows.Snapshot?
    private var reusableSnapshot: (snap: Windows.Snapshot, pids: Set<pid_t>)?
    /// Windows that sent `kAXUIElementDestroyed`; pruned with `snap.alive` so closed Ghostty/Music windows kept by the
    /// window server never enter `dormant` and block R-TS8 close-fill as false hidden tabs.
    private var destroyedIDs = Set<WindowID>()
    /// Set with `switching` while a switch (or a key press held in order with switches) waits on a background scan
    /// before anything moves: a scan landing then is applied, since nothing it saw has moved yet.
    private var holding = false
    /// False after `suspend()`: nothing moves until `start()` runs again.
    private(set) var active = false { didSet { syncGen() } }
    private let genLock = NSLock()
    private var safeGen = 0
    private var safeActive = false
    private func syncGen() {
        genLock.lock()
        safeGen = generation
        safeActive = active
        genLock.unlock()
    }
    private func isCurrent(gen: Int) -> Bool {
        genLock.lock()
        let ok = safeActive && safeGen == gen
        genLock.unlock()
        return ok
    }
    /// Timing of the switch in progress, for timing.log.
    private var clock = SwitchClock()
    /// Work requested mid-switch runs in order once it finishes. Workspace switches collapse to
    /// the last one pressed, so ⌘2 ⌘3 ⌘4 in quick succession lands on 4 without stopping at 2 and 3.
    private var queued: [Queued] = []
    private enum Queued {
        case switchTo(n: Int, focus: Bool, announce: Bool, reapply: Bool)
        case action(() -> Void)
    }
    /// Bumped by every switch and by `suspend()`. A timer or callback from an earlier switch
    /// checks it and stands down, so late work never lands on top of newer work.
    private var generation = 0 { didSet { staging = [:]; hiddenCheck = HideVerification(); syncGen() } }
    private var hiddenCheck = HideVerification()
    /// An app activation arrived mid-switch that BaneySpaces didn't cause: check once afterwards.
    private var followPending = false
    /// The app our own switch is bringing forward. Its activation is ours, not the person's.
    private var expectedFront: pid_t?
    private var settleUntil = Date.distantPast
    /// Window layer-0 numbers and app pids at the last full Accessibility scan.
    /// `unsure` holds apps that scan couldn't read; once one is willing to answer again, scan again.
    /// `offscreen` is the known windows of shown apps that weren't on screen: one joining them
    /// may have been closed (see `closedWindows`), so it's worth a scan.
    private var lastScan: (windows: Set<WindowID>, pids: Set<pid_t>, unsure: Set<pid_t>, offscreen: Set<WindowID>)?
    /// Each app window the window server listed at the last scan, with its app: the next scan asks only the apps whose
    /// windows changed (`ScanPlan`).
    private var lastScanWindows: [WindowID: pid_t]?
    /// Each app's last answer to a scan. An app a scan didn't ask keeps its answer; one with no window now has none.
    private var answers: [pid_t: Windows.Answer] = [:]
    /// Each window's title and minimized state from the last background read, for the dock, the overview and the
    /// launcher, which never ask an app on the main thread.
    private var details: [WindowID: WindowDetails] = [:]
    /// Resizability and full-screen flags captured during window scans so tiling skips a second round-trip.
    var scannedTiling: [WindowID: (resizable: Bool, fullScreen: Bool)] = [:]
    /// Scans asked for and the code waiting on them (`whenFresh`). One runs at a time, on `scanQueue`.
    private var scans = ScanRequests<() -> Void>()
    /// Numbers each scan as it starts. One that lands after a newer one was applied (`refreshNow`) only runs its waiters.
    private var scanSerial = 0
    private var appliedSerial = 0
    /// The scan running on `scanQueue` now, if any.
    private var scanning: ScanStart?
    /// The apps outside the regular list that drew a window on screen at the last refresh (`ScanApps.listStale`).
    private var outsiders = Set<pid_t>()
    /// The app windows on screen at the last refresh, by app: a switch holds the ones no workspace has yet whose app
    /// didn't answer (`UnansweredWindows`).
    private var seenOnScreen: [WindowID: pid_t] = [:]
    /// The windows in `pendingLayout` a switch held because their app didn't answer (`holdUnanswered`), not saved ones.
    private var heldWindows = Set<WindowID>()
    /// How often a workspace was applied again for a window its switch couldn't bring home (`LeftAway`).
    private var awayTries: [WindowID: Int] = [:]
    /// Accessibility scans run here, never on the main thread (2026-11-21, `ScanPlan`).
    private static let scanQueue = DispatchQueue(label: "com.baney.polycarp.scan", qos: .userInitiated)
    /// Short Accessibility questions (which window has focus, has a new window appeared), asked off the main thread.
    static let axQueue = DispatchQueue(label: "com.baney.polycarp.ax", qos: .userInitiated, attributes: .concurrent)
    /// When titles were last read for the dock, and whether a read runs now (`refreshDetails`).
    private var detailsReadAt = Date.distantPast
    private var readingDetails = false
    /// When hidden apps were last asked for their windows (`whenFreshWithHidden`).
    private var hiddenAskedAt = Date.distantPast
    /// What the last scan listed that isn't a standard window, so a skipped refresh can tell a
    /// window the scan missed (see `ScanCheck`) from a sheet or panel; and the on-screen windows
    /// scans couldn't place, each with its next look.
    private var notWindows = Set<WindowID>()
    /// What the last scan listed that waits on you (`WaitingWindow`): a claim keeps a modal with its app.
    private var asking: [WaitingWindow.Seen] = []
    private var unplaced = UnplacedWindows()
    private var heal: DispatchWorkItem?
    /// Windows that ignored every request to leave macOS full screen. Asking again only stalls.
    private var refusedFullScreen = Set<WindowID>()
    private lazy var watcher = FocusWatcher(onChange: { [weak self] pid in self?.focusMovedWithin(pid) },
                                            onWindow: { [weak self] pid, note, element in self?.windowNote(pid, note, element) })
    /// A window opened or closed, as its app said: tiling times its look from here (spec/tiling-speed.md R-TS2).
    var onWindowNote: (TileCauses.Cause) -> Void = { _ in }
    /// A window is leaving its workspace (id, how, uptime), told before the model changes: tiling times the close from
    /// here (spec/tiling-speed.md R-TS10).
    var onWindowsLeft: (Set<WindowID>, String, Double) -> Void = { _, _, _ in }
    private let hud = SwitchHUD()
    /// Saved workspaces for windows not seen yet this launch. A hidden or busy app may not answer
    /// at startup; when its window shows up later it goes back where it was, and until then its
    /// entry stays in the saved layout instead of being forgotten.
    private var pendingLayout: [WindowID: SavedLayout.Entry] = [:]
    /// Windows dropped as closed (see `closedWindows`), with their workspace and parked frame. A
    /// tab behind another tab looks closed too. When its app lists it again out of sight (the
    /// tab in front of a parked window closed), it goes back to its workspace. One that comes back
    /// in sight was opened or picked here, and joins the workspace you're on; it had a workspace
    /// before, so new-window rules leave it alone (`placedBefore`).
    private var dormant: [WindowID: (pid: pid_t, workspace: Int, frame: CGRect?)] = [:]
    /// Windows taken out of the model on a note before the window server dropped them (R-TS8), with the workspace each
    /// left. One its app still lists at a scan goes back there; one the window server dropped is gone for good.
    private var leftEarly: [WindowID: LeftEarly.Left] = [:]
    /// Windows their app said it minimized, while the window server may still draw them for the animation (R-TS8).
    private var minimizedAt: [WindowID: Date] = [:]
    /// Every window that has had a workspace, until the window server says it's gone. One coming
    /// back after Accessibility dropped it is never treated as new: new-window rules could send
    /// it to another workspace and hide it.
    private var placedBefore = Set<WindowID>()
    /// Windows that had a workspace, or will once they answer: placed before, waiting in the saved
    /// layout at launch, or dormant. Each heals on the fast back-off (r5: a launch during an outage
    /// left saved-layout windows on the 60 s one).
    private var knownWindows: Set<WindowID> { placedBefore.union(pendingLayout.keys).union(dormant.keys) }
    /// Workspaces from most to least recently visited, for the ⌘Tab switcher.
    private(set) var recent: [Int] = [1]
    /// When each app last had the focus on each workspace, by process id: the dock's tiles and
    /// ⌘Tab's cards put the one used last first.
    private(set) var activations = AppActivations()
    /// Windows in the order they were last in front, for ⌘Tab's window cards.
    private var windowOrder = WindowSwitchOrder()
    /// Windows claimed for a workspace: the next window each
    /// process opens goes to that workspace, until the time runs out.
    private var claims: [pid_t: [Claim]] = [:]
    private struct Claim {
        let id = UUID()
        let workspace: Int
        let until: Date
        let title: String?
        /// Polycarp started this process for the claim, so its windows go even if the app brought itself forward.
        var newProcess = false
    }

    /// The agent workspace (see `AgentWorkspace`), or nil when it's off.
    static var agentWorkspace: Int? {
        get { AgentWorkspace.number(setting: UserDefaults.standard.integer(forKey: "agentWorkspace")) }
        set { UserDefaults.standard.set(newValue ?? 0, forKey: "agentWorkspace") }
    }
    private var screensWork: DispatchWorkItem?
    /// A display change macOS may still be moving windows for.
    var displaysSettling: Bool { screensWork != nil }
    var onChange: (() -> Void)?
    /// A scan was applied or a switch ended: the window list is as new as it gets. For tiling (`Tiling.look`).
    var onSettled: () -> Void = {}
    /// A tiling probe that runs (spec/tiling-speed.md R-TS12): the agent workspace it tiles off screen, and its helpers.
    var probe: (workspace: Int, pids: Set<pid_t>)?
    /// Windows tiling keeps in the corner on a workspace in sight (`scrolling`), and where each goes when Polycarp lets go.
    var stowed: [WindowID: CGRect] = [:]
    /// A window got the focus on its workspace.
    var onFocus: (WindowID) -> Void = { _ in }
    /// A switch was asked for, at this system uptime: tiling times its look after it (spec/tiling-speed.md R-TS2).
    var onSwitchAsked: (Double, Int) -> Void = { _, _ in }

    static let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Polycarp")
    static let framesURL = folder.appendingPathComponent("frames.json")
    static let stateURL = folder.appendingPathComponent("state.json")
    static let layoutURL = folder.appendingPathComponent("layout.json")
    static let writer = DispatchQueue(label: "com.baney.polycarp.persist", qos: .utility)

    init() {
        saved = SavedFrames.load(from: Spaces.framesURL)
    }

    /// Takes stock of every window. Windows a crash left hidden go back to their saved frame;
    /// any other window that is mostly off screen (another window manager's leftovers, an
    /// unplugged display) is centered.
    func start() {
        active = true
        for pid in saved.hiddenApps { NSRunningApplication(processIdentifier: pid)?.unhide() }
        refreshNow()
        let screens = Windows.screens()
        var unreached: [WindowID: CGRect] = [:]
        let server = Windows.serverWindows()
        for w in windows.values {
            // Only stranded windows move. Window numbers are reused after a logout, so a saved
            // frame must never move a window that is already in plain sight.
            guard let f = w.frame else {
                // A busy app keeps its parked window's record, so a later switch brings it back.
                // Only a window really sitting at the hiding spot: numbers are reused after a restart.
                if let s = saved.frames[w.id], let b = server[w.id]?.bounds, Geometry.isStranded(b, screens: screens) { unreached[w.id] = s }
                continue
            }
            guard !w.isMinimized, Geometry.isStranded(f, screens: screens) else { continue }
            w.setFrame(Geometry.restoreFrame(saved: saved.frames[w.id], size: f.size, screens: screens))
        }
        saved = SavedFrames()
        saved.frames = unreached
        noteDisplays()
        // Put every window back on the workspace it had before this launch (an update, a crash,
        // a restart), and return to the workspace you were on, on each display.
        if let layout = SavedLayout.load(from: Spaces.layoutURL) {
            model.restore(current: layout.current, home: layout.homes(livePids: windows.mapValues(\.pid)),
                          lastFocused: layout.lastFocused, displays: layout.displays ?? [:],
                          pinned: layout.pins(livePids: windows.mapValues(\.pid)))
            // Window numbers are reused after a restart, so a waiting window must still belong
            // to the same app; otherwise its entry would unhide a stranger.
            let server = Windows.serverWindows()
            pendingLayout = Dictionary(uniqueKeysWithValues: layout.entries
                .filter { model.workspace(of: $0.window) == nil && server[$0.window]?.pid == $0.pid }.map { ($0.window, $0) })
        }
        persist()
        switchTo(model.current, takeFocus: false, announce: false, reapply: true)
        flattenFullScreen()
    }

    /// Puts every window back and stops managing them, for when macOS withdraws permission.
    /// `start()` picks up again.
    func suspend() {
        guard active else { return }
        restoreAll()
        active = false
        switching = false
        parking = false
        queued.removeAll()
        followPending = false
        generation += 1
        scans.reset()
        scanning = nil
        watcher.removeAll()
        emptyHolder.orderOut(nil)
    }

    /// Brings the window list up to date without waiting on any app. When the window server's list of app windows is
    /// what it was at the last scan and no app launched or quit, nothing needs asking. Otherwise windows the server
    /// says are gone leave now, and a background scan asks the apps whose windows changed (`ScanPlan`); its answer
    /// lands a moment later and calls `onChange`. Code that must act on the new list uses `whenFresh`.
    /// Until 2026-11-21 this asked every app on the main thread: a scan nearly always paid one app's 0.25 s timeout
    /// (p50 255 ms), and the dock, the launcher and each key press waited behind it.
    func refresh(full: Bool = false) { refresh(full: full, asking: [], then: nil) }

    /// Runs `body` on the main thread once the window list is at least as new as this call: at once when nothing
    /// changed, else when a background scan that started after this call lands. Mid-switch it waits for the switch.
    /// `asking` are apps to ask even if their windows look unchanged (a hidden app's window closing changes nothing
    /// the window server shows).
    func whenFresh(full: Bool = false, asking: Set<pid_t> = [], _ body: @escaping () -> Void) {
        if switching { return enqueue { [weak self] in self?.whenFresh(full: full, asking: asking, body) } }
        // A switch that started while the scan ran: wait for it, then look again, since windows moved meanwhile.
        refresh(full: full, asking: asking, then: { [weak self] in
            guard let self else { return }
            if self.switching { self.enqueue { [weak self] in self?.whenFresh(full: full, asking: asking, body) } } else { body() }
        })
    }

    private func refresh(full: Bool, asking: Set<pid_t>, then body: (() -> Void)?) {
        var pids = scanApps()
        var snap = Windows.snapshot(apps: pids)
        // An app outside the cached list draws a window it didn't before: it may have turned regular with no launch or
        // activation to say so (Silas, opened from the menu bar). The list is read again before anything is skipped.
        if ScanApps.listStale(outsiders: snap.outsiders, before: outsiders) {
            RunningApps.invalidate()
            let again = scanApps()
            if again != pids {
                pids = again
                snap = Windows.snapshot(apps: pids)
            }
        }
        outsiders = snap.outsiders
        seenOnScreen = snap.onScreen
        lastSnapshot = snap
        clock.mark(.snap)
        let offKnown = offscreenKnown(snap.offscreen)
        let stray = ScanCheck.unplaced(onScreen: snap.onScreen, placed: Set(model.home.keys),
                                       notWindows: notWindows, unsure: lastScan?.unsure ?? [])
        let now = Date()
        if !full, asking.isEmpty, let last = lastScan, last.windows == snap.appWindows, last.pids == pids,
           last.offscreen == offKnown, !unplaced.due(stray, now: now) {
            prune(alive: snap.alive)
            unplaced.keep(stray)
            scheduleHeal()
            clock.scan = "skip"
            body?()
            return
        }
        clock.scan = lastScan.map { full ? "full" : last($0, snap.appWindows, pids, offKnown, asked: !asking.isEmpty) } ?? "first"
        // A window the window server no longer has is gone: no app needs asking for that.
        prune(alive: snap.alive)
        let due = Set(stray.filter { unplaced.due([$0], now: now) }.compactMap { snap.onScreen[$0] })
        // The scan running now started from this same window list: its answer is as new as this call needs.
        if let body, !full, asking.isEmpty, let running = scanning, running.snap.appWindows == snap.appWindows,
           running.pids == pids, Set(running.snap.offscreen.keys) == Set(snap.offscreen.keys), scans.join(body) {
            if !due.isEmpty { scans.request(full: false, pids: due) }
            return
        }
        scans.request(full: full, pids: asking.union(due), waiter: body)
        let postPids = scanApps()
        reusableSnapshot = (!full && postPids == pids) ? (snap: snap, pids: pids) : nil
        startScan()
        reusableSnapshot = nil
    }

    /// The apps scans ask (`ScanApps.covered`): the regular ones, and any still running that owns a window a workspace
    /// holds, so an app that turned accessory (Silas, its window closed) can still say that window is gone.
    private func scanApps() -> Set<pid_t> {
        // A probe's helpers are accessory apps: scanned while it runs.
        let regular = RunningApps.regular.union(probe?.pids ?? [])
        let tracked = Set(model.home.keys.compactMap { windows[$0]?.pid })
        return ScanApps.covered(regular: regular, tracked: tracked) { pid in
            NSRunningApplication(processIdentifier: pid).map { !$0.isTerminated } ?? false
        }
    }

    /// What a scan starts from, read on the main thread from the window server (never an app): its list of windows,
    /// the regular apps, and the apps to ask.
    private struct ScanStart {
        let serial: Int
        let snap: Windows.Snapshot
        let pids: Set<pid_t>
        let owners: Set<pid_t>
        let ask: Set<pid_t>
    }

    private func scanStart(full: Bool, extra: Set<pid_t>) -> ScanStart {
        let reused = full ? nil : reusableSnapshot
        reusableSnapshot = nil
        if full { RunningApps.invalidate() }
        let pidsNow = reused?.pids ?? scanApps()
        Windows.keepBench(pidsNow)
        let snap = reused?.snap ?? Windows.snapshot(apps: pidsNow)
        outsiders = snap.outsiders
        lastSnapshot = snap
        // Only apps that own a window are asked. A running app with no windows is often frozen by
        // macOS and never answers, which would cost a full timeout on every scan.
        let owners = pidsNow.intersection(snap.owners)
        let complete = Set(answers.filter { $0.value.answered && !$0.value.partial }.keys)
        let ask = ScanPlan.appsToAsk(full: full, owners: owners, now: snap.offscreen.merging(snap.onScreen) { a, _ in a },
                                     before: lastScanWindows, offscreenNow: offscreenKnown(snap.offscreen),
                                     offscreenBefore: lastScan?.offscreen ?? [], complete: complete, extra: extra)
        scanSerial += 1
        return ScanStart(serial: scanSerial, snap: snap, pids: pidsNow, owners: owners, ask: ask)
    }

    /// Starts the next scan asked for, on `scanQueue`, unless one runs. Mid-switch only one the switch waits on starts:
    /// windows are on the move, so any other answer would be thrown away.
    private func startScan() {
        guard active, let (ticket, ask) = scans.start(onlyIfWaitedOn: switching) else { return }
        let plan = scanStart(full: ask.full, extra: ask.pids)
        scanning = plan
        let kind = clock.scan, mid = switching
        Spaces.scanQueue.async { [weak self] in
            let started = ProcessInfo.processInfo.systemUptime
            let fresh = Windows.all(asking: plan.ask)
            let missed = plan.ask.filter { fresh[$0]?.answered != true }.map { NSRunningApplication(processIdentifier: $0)?.localizedName ?? "pid \($0)" }
            if let line = ScanCheck.slowScanLine(seconds: ProcessInfo.processInfo.systemUptime - started, kind: kind,
                                                  switching: mid, missed: missed, onMain: false) { Trace.log(line) }
            DispatchQueue.main.async { self?.scanLanded(ticket: ticket, plan: plan, fresh: fresh) }
        }
    }

    /// A background scan's answer, on the main thread: applied, then the code that waited on it runs.
    private func scanLanded(ticket: Int, plan: ScanStart, fresh: [pid_t: Windows.Answer]) {
        let waiters = scans.landed(ticket)
        if scanning?.serial == plan.serial { scanning = nil }
        guard active else { return }
        // Mid-switch, windows are on the move and what this scan saw of them is already old: its apps are asked again
        // once the switch is done (`finish`). A scan the switch itself waits on started before anything moved.
        // Its waiters (`whenFresh`) see the switch and wait for it.
        if switching, !holding {
            scans.request(full: false, pids: plan.ask)
            for run in waiters { run() }
            return startScan()
        }
        let before = model, titles = details
        if plan.serial > appliedSerial { applyScan(plan, fresh: fresh) }
        for run in waiters { run() }
        startScan()
        guard !switching else { return }
        // Capture what changed before tiling can swap tabs. Give frames a head start on the bar redraw.
        let changed = model != before || details != titles
        if changed { persist() }
        onSettled()
        if changed { onChange?() }
    }

    /// Launch, quit and lost permission only: every app asked, with the main thread waiting. `start` places every
    /// window before the first switch, and `restoreAll` must reach every parked window before Polycarp lets go.
    private func refreshNow() {
        let plan = scanStart(full: true, extra: [])
        let started = ProcessInfo.processInfo.systemUptime
        let fresh = Windows.all(asking: plan.ask)
        let missed = plan.ask.filter { fresh[$0]?.answered != true }.map { NSRunningApplication(processIdentifier: $0)?.localizedName ?? "pid \($0)" }
        if let line = ScanCheck.slowScanLine(seconds: ProcessInfo.processInfo.systemUptime - started, kind: lastScan == nil ? "first" : "full",
                                              switching: switching, missed: missed, onMain: true) { Trace.log(line) }
        applyScan(plan, fresh: fresh)
    }

    /// Titles change with every tab and never show in the window server's list, so the dock and the overview read
    /// them again in the background when they open; a change reloads them. At most one read runs, and not more often
    /// than every half second.
    /// `pid` reads only that app's windows, unthrottled: the app in front, whose tab or window just changed.
    /// `then` runs on the main thread once `pid`'s titles are read, changed or not.
    func refreshDetails(of pid: pid_t? = nil, then: (() -> Void)? = nil) {
        guard active else { return }
        if pid == nil {
            guard !readingDetails, Date().timeIntervalSince(detailsReadAt) > 0.5 else { return }
            readingDetails = true
            detailsReadAt = Date()
        }
        let list = windows.values.filter { w in
            if let pid { return w.pid == pid }
            return !saved.hiddenApps.contains(w.pid) && NSRunningApplication(processIdentifier: w.pid)?.isHidden != true
        }
        Spaces.axQueue.async { [weak self] in
            let read = Windows.details(of: list)
            DispatchQueue.main.async {
                guard let self else { return }
                if pid == nil { self.readingDetails = false }
                let merged = self.details.merging(read) { _, new in new }.filter { self.windows[$0.key] != nil }
                defer { then?() }
                guard merged != self.details else { return }
                self.details = merged
                if !self.switching { self.onChange?() }
            }
        }
    }

    /// `whenFresh`, having asked the hidden apps too: a hidden app's window closing changes nothing the window server
    /// shows, so no scan notices it. They are asked at most every two seconds.
    func whenFreshWithHidden(_ body: @escaping () -> Void) {
        var hidden: Set<pid_t> = []
        if Date().timeIntervalSince(hiddenAskedAt) > 2 {
            hidden = RunningApps.hidden(among: Set(windows.values.map(\.pid)))
            if !hidden.isEmpty { hiddenAskedAt = Date() }
        }
        whenFresh(asking: hidden, body)
    }

    /// One scan's answer, applied to the model. Main thread; it asks no app (frames come from the window server, titles
    /// and minimized state from the scan).
    private func applyScan(_ plan: ScanStart, fresh: [pid_t: Windows.Answer]) {
        appliedSerial = plan.serial
        let snap = plan.snap, pidsNow = plan.pids
        let firstScan = lastScan == nil
        // Each app asked has its new answer; the rest keep their last one. An app with no window now has none.
        for (pid, a) in fresh { answers[pid] = a }
        answers = answers.filter { plan.owners.contains($0.key) }
        for a in fresh.values {
            details.merge(a.details) { _, new in new }
            scannedTiling.merge(a.tiling) { _, new in new }
        }
        let list = answers.values.flatMap(\.windows)
        let unsure = plan.owners.filter { answers[$0]?.answered != true }
        let listed = Set(answers.values.flatMap(\.listed))
        // Fresh geometry after AX replied, including parked windows its answer missed.
        // Asking for the entire desktop here used to delay every layout and switch.
        let server = WindowMoves.bounds(of: Set(list.map(\.id)).union(saved.frames.keys))
        func bounds(_ id: WindowID) -> CGRect? { server[id] }
        func minimized(_ id: WindowID) -> Bool { details[id]?.minimized ?? false }
        notWindows = Set(answers.values.flatMap(\.notWindows))
        asking = answers.values.flatMap(\.asking)
        // A window the app closed but kept isn't one any more, though the window server says it's alive. Only an app
        // asked just now, that answered in full, can say a window it didn't list is closed.
        let answered = Set(fresh.filter { $0.value.answered && !$0.value.partial }.keys)
        let closed = closedWindows(listed: listed, answered: answered, offscreen: snap.offscreen)
        destroyedIDs.formIntersection(snap.alive)
        destroyedIDs.subtract(listed)
        var closedInfo: [WindowID: (pid: pid_t, workspace: Int, frame: CGRect?)] = [:]
        for id in closed {
            guard let ws = model.workspace(of: id) ?? leftEarly[id]?.workspace, let pid = snap.offscreen[id] else { continue }
            closedInfo[id] = (pid, ws, saved.frames[id])
            if !destroyedIDs.contains(id) { dormant[id] = (pid, ws, saved.frames[id]) }
        }
        let alive = snap.alive.subtracting(closed)
        dormant = dormant.filter { snap.alive.contains($0.key) && !destroyedIDs.contains($0.key) }
        // Accessibility lists only the windows on the macOS desktop being shown. A window it
        // missed keeps the handle from an earlier listing; that handle still moves the window.
        var next = windows.filter { alive.contains($0.key) }
        // An incomplete answer must not turn a known dialog back into a tile.
        // Keep the observation on the live handle so it expires with the window.
        for var w in list {
            if w.temporaryForTiling == nil, let old = next[w.id], old.pid == w.pid {
                w.temporaryForTiling = old.temporaryForTiling
            }
            next[w.id] = w
        }
        for (pid, answer) in fresh {
            for id in answer.notWindows where next[id]?.pid == pid {
                next[id]?.temporaryForTiling = true
            }
        }
        windows = next
        placedBefore.formIntersection(snap.alive)
        let displays = Windows.displays()
        // A display came or went before screensChanged's settled work ran: the model hears of it
        // now, so a window macOS moved off an unplugged display isn't taken for one you dragged.
        if !model.order.isEmpty, displays.map(\.key) != model.order { noteDisplays() }
        let frames = Dictionary(displays.map { ($0.key, $0.frame) }, uniquingKeysWith: { a, _ in a })
        var appeared: [WindowID: DisplayKey] = [:]
        if model.shown.count > 1 {
            for w in list where model.workspace(of: w.id) == nil {
                if let f = bounds(w.id), let d = Geometry.display(of: f, in: frames) { appeared[w.id] = d }
            }
        }
        // A window a note took out comes back only when a scan begun after it left lists it in full (R-TS8).
        let relisted = Set(fresh.filter { $0.value.answered && !$0.value.partial }.values.flatMap(\.listed))
        let held = LeftEarly.held(leftEarly, scan: plan.serial, relisted: relisted)
        let added = model.sync(seen: list.map(\.id).filter { !held.contains($0) }, alive: alive, on: appeared)
        // A probe helper's window joins the probe's workspace before any look sees it (R-TS12.7), and nothing else moves it.
        let probed = TilingProbe.homes(added.compactMap { id in windows[id].map { (id, $0.pid) } }, probe: probe?.pids ?? [], agent: probe?.workspace)
        for (id, n) in probed { model.assign(id, to: n, focus: false) }
        if model.shown.count > 1, !switching || holding {
            noteMovedAcrossDisplays(list, frames: frames, act: Date() > displaysSettleUntil, bounds: bounds, minimized: minimized)
        }
        prune(alive: alive)
        // A scan that skipped a busy app can't vouch for that app's windows. It's remembered, and
        // the next refresh scans again as soon as that app is willing to answer.
        lastScan = (snap.appWindows, pidsNow, unsure, offscreenKnown(snap.offscreen))
        lastScanWindows = snap.offscreen.merging(snap.onScreen) { a, _ in a }
        details = details.filter { windows[$0.key] != nil }
        scannedTiling = scannedTiling.filter { windows[$0.key] != nil }
        watcher.sync(snap.owners)
        watcher.watchWindows(windows.values.map { ($0.pid, $0.id, $0.element) })
        if !unsure.isEmpty || watcher.missing { scheduleRetry() }
        let screens = Windows.screens()
        // A window from the saved layout that only now answered goes back to its workspace.
        var returned = false
        var fromLayout = Set<WindowID>()
        for id in added {
            // A note said it left, yet its app still lists it: it was not closed, and goes back where it was.
            if let n = leftEarly.removeValue(forKey: id)?.workspace {
                model.putBack(id, on: n)
                fromLayout.insert(id)
                returned = returned || !model.isShown(n)
                continue
            }
            if let d = dormant.removeValue(forKey: id), windows[id]?.pid == d.pid,
               snap.offscreen[id] != nil || bounds(id).map({ Geometry.isStranded($0, screens: screens) }) == true {
                // A tab came back because the tab in front of it just closed: that one knows where
                // the window lives now (it may have been moved since) and holds its parked frame.
                let sibling = closed.compactMap { closedInfo[$0] }.first { $0.pid == d.pid }
                let home = sibling?.workspace ?? d.workspace
                model.putBack(id, on: home)
                if !model.isShown(home), let frame = sibling?.frame ?? d.frame { saved.frames[id] = frame }
                fromLayout.insert(id)
                returned = returned || !model.isShown(home)
                continue
            }
            guard let entry = pendingLayout.removeValue(forKey: id), windows[id]?.pid == entry.pid else { continue }
            model.putBack(id, on: entry.workspace)
            if entry.pinned == true { model.pin(id, true) }
            // A held window is a new one: a claim or an agent's app may still send it elsewhere. A saved one isn't.
            if heldWindows.remove(id) == nil { fromLayout.insert(id) }
            // Its app hidden while it waited (it had windows elsewhere), the window landing here must come back.
            let hiddenByUs = saved.hiddenApps.contains(entry.pid) && NSRunningApplication(processIdentifier: entry.pid)?.isHidden == true
            returned = returned || UnansweredWindows.appliesAgain(workspaceShown: model.isShown(entry.workspace), appHiddenByUs: hiddenByUs)
        }
        // An app that answers now had a window the last switch couldn't bring home: the workspace applies again.
        if !switching {
            let away = leftAway()
            let back = LeftAway.ready(away, owner: windows.mapValues(\.pid), fresh: fresh.mapValues(\.answered))
            awayTries = LeftAway.counted(awayTries, tried: back, waiting: parkedInSight())
            returned = returned || !back.isEmpty
            // One whose app wasn't asked by this scan (it waits longer) still has its turn coming.
            if back.count < away.count { scheduleRetry() }
        }
        // A held window its app answered for in full without listing it as a window isn't one (an overlay): let it go.
        for id in Array(heldWindows) where pendingLayout[id].map({ answered.contains($0.pid) }) ?? true {
            pendingLayout[id] = nil
            heldWindows.remove(id)
        }
        // At launch every window is new; the saved layout decides where they go. A window that sat
        // unplaced in plain sight while Accessibility was out isn't new either.
        let now = Date()
        if !firstScan {
            let fresh = added.filter { !fromLayout.contains($0) && probed[$0] == nil && unplaced.isNew($0, known: knownWindows, now: now) }
            var claimed = Set<WindowID>()
            returned = placeClaimed(fresh, claimed: &claimed) || returned
            returned = placeByRule(fresh.filter { !claimed.contains($0) }) || returned
            adoptBackgroundWindows(fresh)
        }
        if returned {
            let again: () -> Void = { [weak self] in
                guard let self, self.active, !self.switching else { return }
                self.switchTo(self.model.current, takeFocus: false, announce: false, reapply: true)
            }
            // Mid-switch (its own scan) the window goes out of sight once the switch is done.
            if switching { enqueue(again) } else { DispatchQueue.main.async(execute: again) }
        }
        // An app that autosaves its window position can reopen a window at the hiding spot.
        // One that belongs on another workspace isn't moved into sight here: it's recorded as
        // parked, to come back to the middle of the screen when you go there.
        for id in added where probed[id] == nil {
            guard let w = windows[id], !minimized(id), let f = bounds(id), Geometry.isStranded(f, screens: screens) else { continue }
            let to = Geometry.restoreFrame(saved: nil, size: f.size, screens: screens)
            if model.workspace(of: id).map(model.isShown) == true { w.setFrame(to) } else if saved.frames[id] == nil { saved.frames[id] = to }
        }
        // A window recorded as parked on the workspace being shown, yet back in plain sight
        // (an app that applied our move late), is simply shown. Its old record would otherwise
        // send it back to a stale spot later.
        for id in saved.frames.keys where model.workspace(of: id).map(model.isShown) == true {
            if windows[id] != nil, let f = bounds(id), !Geometry.isStranded(f, screens: screens) { saved.frames[id] = nil }
        }
        unplaced.scanned(unplaced: ScanCheck.unplaced(onScreen: snap.onScreen, placed: Set(model.home.keys),
                                                      notWindows: notWindows, unsure: unsure),
                         known: knownWindows, now: now)
        placedBefore.formUnion(model.home.keys)
        scheduleHeal()
    }

    /// A window that opens in a parked app (see `ParkedApps`) while that app stays in the
    /// background was opened by automation, not by you: it joins the app's other windows instead
    /// of landing on the workspace you're looking at. Decided a moment later, so a link you
    /// click (which brings the app forward) still opens the window where you are.
    private func adoptBackgroundWindows(_ added: [WindowID]) {
        let ids = ParkedApps.bundleIDs
        let agent = Self.agentWorkspace
        let candidates = added.filter { id in
            guard let w = windows[id] else { return false }
            if NSRunningApplication(processIdentifier: w.pid)?.bundleIdentifier.map(ids.contains) == true { return true }
            // An app that lives on the agent workspace, too.
            return agent != nil && windows.values.contains { $0.pid == w.pid && $0.id != id && model.workspace(of: $0.id) == agent }
        }
        guard !candidates.isEmpty else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            guard let self, self.active else { return }
            let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
            var moved = false
            for id in candidates {
                // A window of the app you're in is yours (you may have just pressed New Window in it).
                guard let w = self.windows[id], let here = self.model.workspace(of: id), self.model.isShown(here), w.pid != front else { continue }
                let others = self.windows.values.filter { $0.pid == w.pid && $0.id != id }.compactMap { self.model.workspace(of: $0.id) }
                if let to = AgentWorkspace.homeForNewWindow(appFront: false, appWorkspaces: Set(others), claimed: nil,
                                                            current: here, agent: agent) {
                    Trace.log("agent window \(id) of \(w.appName) joins workspace \(to)")
                    self.model.assign(id, to: to, focus: false)
                    moved = true
                    continue
                }
                guard !others.contains(here),
                      let home = self.recent.first(where: others.contains) ?? others.min() else { continue }
                self.model.assign(id, to: home, focus: false)
                moved = true
            }
            if moved { self.reapply() }
        }
    }

    /// The next window `pid` opens goes to workspace `n` instead of the one you're on, for a
    /// process Polycarp is about to start there. Unclaimed after `within` seconds, the claim lapses.
    /// `newProcess`: Polycarp just started this process, so every window it already has goes
    /// too (it may have opened one before its pid reached us). Never for an app you were
    /// already using: that would take your windows.
    /// `title`: only a window whose title contains it (the file an agent opened), so a window
    /// you open in the same app meanwhile stays yours.
    func claimNextWindow(of pid: pid_t, for n: Int, within: TimeInterval = 8, newProcess: Bool = false, title: String? = nil) {
        // Added now, so `cancelClaim` right after always finds it.
        let claim = Claim(workspace: n, until: Date().addingTimeInterval(within), title: title, newProcess: newProcess)
        claims[pid, default: []].append(claim)
        look(for: claim, of: pid, within: within, newProcess: newProcess)
    }

    /// Finds a claimed window that's already open, or opens with its title a moment late.
    private func look(for claim: Claim, of pid: pid_t, within: TimeInterval, newProcess: Bool) {
        // Mid-switch the window list is in flux: look once the switch is done.
        if switching { return enqueue { [weak self] in self?.look(for: claim, of: pid, within: within, newProcess: newProcess) } }
        guard has(claim, of: pid) else { return }
        let n = claim.workspace, title = claim.title
        // A window with the file's name, not in front, is the agent's. It may show its name only a
        // moment after it opens (Terminal titles a window once its script starts): keep looking
        // until then. Only a window that wasn't there before the claim, and only one: your own
        // window of the same file, or one whose title merely contains the name, stays yours.
        if let title, !title.isEmpty {
            // An app the agent just started has only the agent's windows (the claim comes once it's up).
            let launched = NSRunningApplication(processIdentifier: pid)?.launchDate.map { -$0.timeIntervalSinceNow < 10 } ?? false
            let before = newProcess || launched ? [] : Set(windows.values.filter { $0.pid == pid }.map(\.id))
            var found: WindowID?
            waitUntil(timeout: within, interval: 0.15, { [weak self] in
                guard let self, self.has(claim, of: pid) else { return true }
                // Mid-switch the window list is in flux, and a scan would hold up the switch.
                if self.switching { return false }
                self.refresh()
                let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
                found = self.windows.values.first {
                    $0.pid == pid && $0.pid != front && !before.contains($0.id)
                        && self.model.workspace(of: $0.id) != n && $0.title.localizedCaseInsensitiveContains(title)
                }?.id
                return found != nil
            }) { [weak self] in
                guard let self, let id = found, self.has(claim, of: pid) else { return }
                self.drop(claim, of: pid)
                Trace.log("claimed window \(id) for workspace \(n) by its title")
                self.move([id], to: n)
            }
        }
        guard newProcess else { return }
        refresh()
        let early = windows.values.filter { $0.pid == pid && model.workspace(of: $0.id) != n }.map(\.id)
        guard !early.isEmpty else { return }
        drop(claim, of: pid)
        Trace.log("claimed \(early.count) window(s) \(early.map(String.init).joined(separator: ",")) of pid \(pid) for workspace \(n): open before the claim")
        move(early, to: n)
    }

    /// A request that came to nothing: its claim goes, so it can't take your next window.
    func cancelClaim(of pid: pid_t) {
        guard let last = claims[pid]?.last(where: { $0.title == nil }) else { return }
        drop(last, of: pid)
    }

    private func has(_ c: Claim, of pid: pid_t) -> Bool { claims[pid]?.contains { $0.id == c.id } ?? false }

    private func drop(_ c: Claim, of pid: pid_t) {
        claims[pid]?.removeAll { $0.id == c.id }
        if claims[pid]?.isEmpty == true { claims[pid] = nil }
    }

    /// Claimed windows go straight to their workspace, before the next switch would show them.
    /// A window of the app you're in is yours (⌘N), unless Polycarp started that process for the claim. True when one went
    /// somewhere other than here.
    private func placeClaimed(_ added: [WindowID], claimed: inout Set<WindowID>) -> Bool {
        let now = Date()
        claims = claims.compactMapValues { l in
            let live = l.filter { $0.until > now }
            return live.isEmpty ? nil : live
        }
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        var away = false
        for id in added {
            guard let w = windows[id],
                  // A brand-new window may not have its title yet.
                  let c = claims[w.pid]?.first(where: { c in
                      (c.newProcess || w.pid != front)
                          && (c.title.map { t in title(of: id).isEmpty || title(of: id).localizedCaseInsensitiveContains(t) } ?? true)
                  }) else { continue }
            // A modal window (a standard window that blocks its app) waits on you: it stays with its
            // app's windows, never sent off alone by a claim (`WaitingWindow.claimTakes`). A process
            // the agent started is the agent's whole: its modal goes with the claim, not onto your
            // workspace (`WaitingWindow.claimKeeps`).
            // Read by the scan: a standard window it found modal is among `asking`.
            let modal = asking.contains { $0.id == id && $0.modal == true }
            claimed.insert(id)
            guard WaitingWindow.claimKeeps(agentStartedProcess: c.newProcess, subrole: kAXStandardWindowSubrole as String, modal: modal) else {
                let parents = Set(windows.values.filter { $0.pid == w.pid && $0.id != id }.compactMap { model.workspace(of: $0.id) })
                switch WaitingWindow.place(asks: true, parents: parents, shown: Set(Workspaces.range.filter(model.isShown)), recent: recent) {
                case .withParent(let n), .needsAttention(let n):
                    model.assign(id, to: n, focus: false)
                    away = away || !model.isShown(n)
                    Trace.log("claim skipped window \(id) of \(w.appName): it waits on you, so it joins the app's workspace \(n)")
                case .ordinary:
                    Trace.log("claim skipped window \(id) of \(w.appName): it waits on you")
                }
                continue
            }
            drop(c, of: w.pid)
            model.assign(id, to: c.workspace, focus: false)
            Trace.log("claimed window \(id) of \(windows[id]?.appName ?? "?") for workspace \(c.workspace)")
            away = away || !model.isShown(c.workspace)
        }
        return away
    }

    /// New windows a pin or workspace rule names (`tiling.rules`). True when one went somewhere out of sight.
    /// A new window held back by placeByRule until it has the title its app's rule needs, and since when.
    private var titleWait: [WindowID: Date] = [:]
    private var titleAsked = false

    private func placeByRule(_ added: [WindowID]) -> Bool {
        let rules = TileRules(lines: SurfacesStore.shared.current.tiling.rules, float: [])
        guard !rules.rules.isEmpty else { titleWait = [:]; return false }
        let agent = Self.agentWorkspace
        let now = Date()
        var away = false
        for id in added {
            let since = titleWait.removeValue(forKey: id) ?? now
            guard let w = windows[id], let here = model.workspace(of: id),
                  let bundle = NSRunningApplication(processIdentifier: w.pid)?.bundleIdentifier else { continue }
            let title = rules.readsTitles(of: bundle) ? title(of: id) : ""
            if rules.waitsForTitle(bundle: bundle, title: title, waited: now.timeIntervalSince(since)) {
                titleWait[id] = since
                continue
            }
            let agentApp = agent.map { a in windows.values.contains { $0.pid == w.pid && $0.id != id && model.workspace(of: $0.id) == a } } ?? false
            let waits = asking.contains { $0.id == id && $0.modal == true }
            switch rules.place(bundle: bundle, title: title, at: here, agent: agent, agentApp: agentApp, waits: waits) {
            case .stay: continue
            case .pin:
                pin(id, true)
                Trace.log("rule pins window \(id) of \(w.appName)")
            case .to(let n):
                model.assign(id, to: n, focus: false)
                Trace.log("rule sends window \(id) of \(w.appName) to workspace \(n)")
                away = away || !model.isShown(n)
            }
        }
        if !titleWait.isEmpty { askTitles() }
        return away
    }

    /// Reads the titles of windows placeByRule holds, a quarter second on, and places them again: once titled, or once
    /// they have waited `TileRules.titleWait`.
    private func askTitles() {
        guard !titleAsked else { return }
        titleAsked = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            guard let self else { return }
            self.titleAsked = false
            guard self.active else { self.titleWait = [:]; return }
            for pid in Set(self.titleWait.keys.compactMap { self.windows[$0]?.pid }) {
                self.refreshDetails(of: pid) { [weak self] in
                    guard let self, self.active else { return }
                    let held = self.titleWait.keys.filter { self.windows[$0]?.pid == pid }
                    guard !held.isEmpty, self.placeByRule(held) else { return }
                    let again: () -> Void = { [weak self] in
                        guard let self, self.active, !self.switching else { return }
                        self.switchTo(self.model.current, takeFocus: false, announce: false, reapply: true)
                    }
                    if self.switching { self.enqueue(again) } else { again() }
                }
            }
            // A held window that closed has no app to ask.
            self.titleWait = self.titleWait.filter { self.windows[$0.key] != nil }
            if !self.titleWait.isEmpty { self.askTitles() }
        }
    }

    /// Whether workspace `n` holds any window: `agent on N` refuses a workspace someone is using.
    func isOccupied(_ n: Int) -> Bool { !model.windows(on: n).isEmpty }

    /// Windows on the agent workspace, for the agent workspace API's `windows` (docs/agent-workspace-api.md).
    func agentWindows() -> [AgentAPI.Window] {
        guard let n = Self.agentWorkspace else { return [] }
        // A window of a process that has exited is gone, though the model keeps it until the next scan (#311).
        let rows = model.windows(on: n).compactMap { id in windows[id].map { AgentAPI.Window(id: id, pid: $0.pid, app: $0.appName, title: $0.title) } }
        return AgentStatusRows.live(rows, pid: { $0.pid })
    }

    /// Window `id` as the API's `move` sees it, or nil when Polycarp doesn't place it.
    func moveCandidate(_ id: WindowID) -> AgentAPI.Candidate? {
        guard let w = windows[id], let n = model.workspace(of: id) else { return nil }
        return AgentAPI.Candidate(workspace: n, pid: w.pid, started: Self.processStart(w.pid))
    }

    /// When a process started: its launch date, or the kernel's start time for one launchd started (no launch date).
    static func processStart(_ pid: pid_t) -> Date? {
        if let d = NSRunningApplication(processIdentifier: pid)?.launchDate { return d }
        var info = kinfo_proc(), size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0 else { return nil }
        let t = info.kp_proc.p_un.__p_starttime
        return Date(timeIntervalSince1970: Double(t.tv_sec) + Double(t.tv_usec) / 1_000_000)
    }

    /// Why a full scan ran, for timing.log.
    private func last(_ l: (windows: Set<WindowID>, pids: Set<pid_t>, unsure: Set<pid_t>, offscreen: Set<WindowID>), _ w: Set<WindowID>, _ p: Set<pid_t>, _ off: Set<WindowID>, asked: Bool) -> String {
        ScanPlan.reason(pidsChanged: l.pids != p, added: w.subtracting(l.windows).count, removed: l.windows.subtracting(w).count,
                        offscreenChanged: l.offscreen != off, asked: asked)
    }

    /// Known windows (and saved-layout ones still waiting) that their app closed but keeps:
    /// Ghostty keeps every window it closes, and a tab behind another tab is one too. The window
    /// server still counts them, so without this they stayed on their workspace for good, and
    /// ⌘Tab, the docks and the launcher sent you there for a window that never came forward.
    /// A window is closed only when its app answered and didn't list it, it isn't on screen, and
    /// it's on no macOS desktop or on one being shown. A minimized window, and a hidden app's,
    /// is still listed; one on another desktop, or in full screen, is on a desktop not shown.
    private func closedWindows(listed: Set<WindowID>, answered: Set<pid_t>, offscreen: [WindowID: pid_t]) -> Set<WindowID> {
        Set(Set(model.home.keys).union(pendingLayout.keys).filter { id in
            guard !listed.contains(id), let pid = offscreen[id], answered.contains(pid) else { return false }
            return Windows.onNoOtherDesktop(id)
        })
    }

    /// The known windows that are off screen while their app is shown, the ones `closedWindows`
    /// looks at. A hidden app's windows don't count: they leave the screen on every switch.
    private func offscreenKnown(_ offscreen: [WindowID: pid_t]) -> Set<WindowID> {
        var shown: [pid_t: Bool] = [:]
        return Set(offscreen.filter { id, pid in
            guard model.workspace(of: id) != nil || pendingLayout[id] != nil else { return false }
            if shown[pid] == nil { shown[pid] = NSRunningApplication(processIdentifier: pid)?.isHidden == false }
            return shown[pid]!
        }.keys)
    }

    /// The parked windows of the workspaces in sight: home in a moment, or left away.
    private func parkedInSight() -> Set<WindowID> {
        Set(saved.frames.keys.filter { windows[$0] != nil && model.workspace(of: $0).map(model.isShown) == true })
    }

    /// The windows of a workspace in sight that its switch couldn't bring home (`LeftAway`). It asks no app.
    private func leftAway(evenOutOfTries: Bool = false) -> Set<WindowID> {
        let shown = parkedInSight()
        guard !shown.isEmpty else { return [] }
        return LeftAway.windows(parked: Set(saved.frames.keys), shown: shown, frames: Windows.serverWindows().compactMapValues(\.bounds),
                                screens: Windows.screens(), minimized: Set(details.filter(\.value.minimized).keys),
                                tries: evenOutOfTries ? [:] : awayTries)
    }

    /// At the end of a switch: says which windows it left away, and asks their apps again when they may be asked.
    private func noteLeftAway() {
        awayTries = LeftAway.counted(awayTries, tried: [], waiting: parkedInSight())
        let away = leftAway(evenOutOfTries: true)
        guard !away.isEmpty else { return }
        let again = !leftAway().isEmpty
        Trace.log(LeftAway.line(apps: Array(Set(away.compactMap { windows[$0]?.appName })), windows: away.count,
                                workspaces: Array(Set(away.compactMap { model.workspace(of: $0) })), again: again))
        if again { scheduleRetry() }
    }

    /// Re-reads apps that a scan couldn't, once they're willing to answer again, in the
    /// background between switches, so the wait never lands on a key press.
    private var directAfterUnhide: DirectParking?
    private var waitingDirect: DirectParking?
    private var retry: (work: DispatchWorkItem, due: Date)?
    private func scheduleRetry() {
        // When the first app that didn't answer may be asked again: within a second for one still starting. A timer
        // already set for later (a hung app's) gives way to the sooner one.
        let trying = waitingDirect?.owners.contains { id, pid in
            !heldWindows.contains(id) && Windows.isResponsive(pid)
        } == true
        let delay = trying ? ParkRecheck.afterUnhide : Windows.retryDelay()
        let due = Date().addingTimeInterval(delay)
        if let r = retry, r.due.timeIntervalSince(due.addingTimeInterval(0.05)) <= 0 { return }
        retry?.work.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.retry = nil
            guard self.active else { return }
            self.watcher.retry()
            var waiting = (self.lastScan?.unsure ?? []).union(self.leftAway().compactMap { self.windows[$0]?.pid })
            if let job = self.waitingDirect {
                if self.switching { return self.scheduleRetry() }
                self.waitingDirect = nil
                if job.generation == self.generation {
                    for (id, pid) in job.owners where self.heldWindows.contains(id) && self.pendingLayout[id]?.pid == pid {
                        waiting.insert(pid)
                    }
                    self.recheckDirect(job)
                }
            }
            guard waiting.contains(where: Windows.isResponsive) else {
                if !waiting.isEmpty || self.watcher.missing { self.scheduleRetry() }
                return
            }
            if self.switching { return self.scheduleRetry() }
            // Only the apps that didn't answer are asked; the scan runs in the background and saves what it changes.
            self.refresh(full: false, asking: waiting.filter(Windows.isResponsive), then: nil)
        }
        retry = (work, due)
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    /// Looks again at unplaced windows when the first is due, without waiting for a switch or the
    /// dock to ask. Each scan moves the time, so the timer follows the latest one.
    private func scheduleHeal() {
        heal?.cancel()
        heal = nil
        guard let due = unplaced.nextDue else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.active else { return }
            if self.switching { return self.scheduleHeal() }
            // The scan lands in the background, saves and reloads the dock if anything moved, and sets the next look.
            self.refresh()
            self.scheduleHeal()
        }
        heal = work
        // An overdue look waiting for a scan or switch must not spin the timer.
        let delay = UnplacedWindows.timerDelay(until: due, now: Date(), busy: switching || scanning != nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func prune(alive: Set<WindowID>) {
        // The app in front closing its window here (⌘W) hands focus to another app.
        // One a note already took out (R-TS8) still counts from the workspace it left.
        if windows.contains(where: { !alive.contains($0.key) && $0.value.pid == frontPid && (model.workspace(of: $0.key) ?? leftEarly[$0.key]?.workspace).map(model.isShown) == true }) {
            leftAt = Date()
        }
        // The server can beat the destroy notification. Once pruned, the AX callback can no
        // longer match the element. Reflow before the scan, unless it may reveal a sibling tab.
        let lost = Set(model.home.compactMap { id, n in
            !switching && !alive.contains(id) && model.isShown(n) && !mayBeTab(id) ? id : nil
        })
        leftEarly = leftEarly.filter { alive.contains($0.key) }
        minimizedAt = minimizedAt.filter { alive.contains($0.key) }
        windows = windows.filter { alive.contains($0.key) }
        model.sync(seen: [], alive: alive)
        windowOrder.forget(except: alive)
        saved.frames = saved.frames.filter { alive.contains($0.key) }
        saved.hiddenApps = saved.hiddenApps.filter { NSRunningApplication(processIdentifier: $0).map { !$0.isTerminated } ?? false }
        refusedFullScreen.formIntersection(alive)
        pendingLayout = pendingLayout.filter { alive.contains($0.key) }
        heldWindows.formIntersection(pendingLayout.keys)
        if !lost.isEmpty { onWindowsLeft(lost, "destroyed", ProcessInfo.processInfo.systemUptime) }
    }

    /// `takeFocus: false` rearranges windows without touching focus, for moves made from the
    /// viewer while it holds the keyboard. `announce` flashes the workspace HUD, only when
    /// `showSwitchHUD` is on (off by default, `SwitchHUDPolicy`).
    /// `reapply`: Polycarp applying the workspace you are on again on its own (a rescan, a window coming back),
    /// never a switch you asked for.
    func switchTo(_ n: Int, takeFocus: Bool = true, announce: Bool = true, reapply: Bool = false) {
        let moveFocus = takeFocus
        if active, n == Workspaces.scratchpad { return showScratchpad() }
        guard active, Workspaces.range.contains(n) else { return }
        onSwitchAsked(ProcessInfo.processInfo.systemUptime, n)
        if switching {
            // Presses keep their order; only back-to-back switches collapse to the last one.
            if case .switchTo = queued.last { queued.removeLast() }
            queued.append(.switchTo(n: n, focus: moveFocus, announce: announce, reapply: reapply))
            return
        }
        // The HUD is drawn after the switch is under way, never in front of it, from the windows
        // the switch's own scan found.
        if SwitchHUDPolicy.shows(announce: announce, takeFocus: moveFocus, stored: SwitchHUD.stored) {
            DispatchQueue.main.async { [self] in
                var seen = Set<pid_t>()
                let icons = model.windows(on: n).compactMap { windows[$0]?.pid }.filter { seen.insert($0).inserted }
                    .prefix(5).compactMap { NSRunningApplication(processIdentifier: $0)?.icon }
                hud.show(n, occupied: Set(Workspaces.range.filter { !model.windows(on: $0).isEmpty }), icons: Array(icons),
                         display: model.shown.count > 1 ? model.display(showing: n) : nil)
            }
        }
        generation += 1
        clock = SwitchClock(target: n)
        // From here every other request queues behind this switch. It plans from the last scan when the window server
        // says nothing changed since; otherwise from a background scan of the apps whose windows changed, waited for
        // without holding the main thread (`whenFresh`).
        parking = false
        switching = true
        holding = true
        let gen = generation
        refresh(full: false, asking: [], then: { [self] in
            guard gen == generation, active else { return }
            holding = false
            let keep = keptFront(reapplying: reapply && n == model.current, on: n)
            plan(n, moveFocus: moveFocus && keep == nil, keep: keep)
        })
    }

    /// R-F5, decided after the switch's own scan so a window that just appeared here counts: Polycarp applying the
    /// workspace you are on again on its own, before it has decided where a browser you just brought forward goes (a
    /// link opened it), leaves that browser in front and unhidden, and follows it once the switch is done. Hiding it
    /// would hand focus back to the app you clicked in.
    private func keptFront(reapplying: Bool, on n: Int) -> pid_t? {
        guard reapplying, let front = NSWorkspace.shared.frontmostApplication else { return nil }
        let pid = front.processIdentifier
        let agents = AgentWorkspace.parkedApps(owners: windows.mapValues(\.pid), home: model.home, agent: Self.agentWorkspace)
        let keep = FocusKeep.keepsFront(reapply: true,
                                        frontIsBrowser: Catalog.isBrowser(front.bundleIdentifier, defaultBrowser: Self.defaultBrowserID),
                                        frontIsOurs: pid == getpid() || pid == expectedFront,
                                        frontIsAgents: agents.contains(pid),
                                        decided: decidedAt == activatedAt,
                                        sinceActivation: Date().timeIntervalSince(activatedAt),
                                        frontHasWindowHere: model.windows(on: n).contains { windows[$0]?.pid == pid })
        guard keep else { return nil }
        Trace.log("switch to \(n) keeps \(front.localizedName ?? "pid \(pid)") in front: it just came forward")
        followPending = true
        return pid
    }

    /// The switch, once the window list is fresh.
    /// `keep`: an app left in front and unhidden (R-F5).
    private func plan(_ n: Int, moveFocus: Bool, keep: pid_t? = nil) {
        clock.mark(.scanned)
        // The window in front, from the window server's stacking order: asking its app could wait on it.
        let focused = Windows.front(in: windows) { [self] id in saved.frames[id] == nil }
        if let f = focused, model.workspace(of: f.id) == model.current { noteFocus(f.id) }
        let leaving = model.current
        clock.from = leaving
        holdUnanswered()
        let plan = model.switchTo(n)
        recent.removeAll { $0 == n }
        recent.insert(n, at: 0)
        // The menu bar number changes the moment the plan is made, not when the work is done.
        onChange?()

        // Full screen lives on a macOS desktop of its own, which BaneySpaces can't hide. Any window
        // left behind in full screen (a video, a presentation), focused or not, leaves full screen
        // first. One that refused before comes along instead of staying stranded on its desktop.
        let full = fullScreen(among: plan.hide)
        // Rearranging the workspace you're on (a move from the overview) is on purpose: no carrying.
        let carried = n == leaving ? [] : full.filter { refusedFullScreen.contains($0.id) }
        for w in carried { model.assign(w.id, to: n, focus: false) }
        let asking = full.filter { !refusedFullScreen.contains($0.id) }
        guard !asking.isEmpty else {
            return apply(carried.isEmpty ? plan : model.switchTo(n), moveFocus: moveFocus, keep: keep)
        }
        let gen = generation
        let known = Set(model.home.keys).union(pendingLayout.keys)
        // macOS puts each window back where it was before full screen.
        leaveFullScreen(asking, fill: false) { [self] refused in
            guard gen == generation, active else { return }
            clock.mark(.fullscreen)
            for w in refused { model.assign(w.id, to: n, focus: false) }
            // Back on the regular desktop, Accessibility can list windows it couldn't see from the
            // full-screen one. Those opened while you were on the workspace you just left. Every app is asked, in the
            // background; nothing moves until it lands.
            holding = true
            refresh(full: true, asking: [], then: { [self] in
                holding = false
                guard gen == generation, active else { return }
                for id in Set(model.home.keys).subtracting(known) { model.assign(id, to: leaving, focus: false) }
                apply(model.switchTo(n), moveFocus: moveFocus, keep: keep)
            })
        }
    }

    /// A window on screen that no workspace holds because its app didn't answer the last scan (Finder, benched 5 s after
    /// one slow answer just as the launcher opened its window) belongs to the workspace it's seen on. Held there like a
    /// saved-layout window, it leaves with that workspace and lands on it when the app answers, instead of riding along
    /// to the next workspace and joining it (`UnansweredWindows`).
    private func holdUnanswered() {
        let held = UnansweredWindows.held(onScreen: seenOnScreen, placed: Set(model.home.keys), waiting: Set(pendingLayout.keys),
                                          notWindows: notWindows, unsure: lastScan?.unsure ?? [])
        guard !held.isEmpty else { return }
        // With one display it's the workspace you're on; with more, the one on the display it's on.
        let several = model.shown.count > 1
        let frames = several ? Dictionary(Windows.displays().map { ($0.key, $0.frame) }, uniquingKeysWith: { a, _ in a }) : [:]
        let server = several ? Windows.serverWindows() : [:]
        var on = Set<Int>()
        for (id, pid) in held {
            let display = server[id]?.bounds.flatMap { Geometry.display(of: $0, in: frames) }
            let n = display.flatMap { model.shown[$0] } ?? model.current
            pendingLayout[id] = SavedLayout.Entry(window: id, pid: pid, workspace: n)
            heldWindows.insert(id)
            on.insert(n)
        }
        let apps = Set(held.values).map { NSRunningApplication(processIdentifier: $0)?.localizedName ?? "pid \($0)" }.sorted()
        Trace.log("unanswered: \(held.count) window(s) of \(apps.joined(separator: ", ")) held on workspace \(on.sorted().map(String.init).joined(separator: ","))")
    }

    /// The windows among `ids` in macOS full screen. Only windows exactly the size of a screen are
    /// asked, so a switch with no full screen costs one window-server read. A window seen out
    /// of full screen is asked again next time, even if it once refused to leave.
    private func fullScreen(among ids: [WindowID]) -> [Window] {
        guard !ids.isEmpty else { return [] }
        let sizes = Windows.fullScreenFrames()
        let cached = lastSnapshot?.bounds
        let missing = Set(ids.filter { cached?[$0] == nil })
        let fallback = missing.isEmpty ? [:] : WindowMoves.bounds(of: missing)
        func screenSized(_ b: CGRect) -> Bool {
            sizes.contains { abs($0.minX - b.minX) < 1 && abs($0.minY - b.minY) < 1 && abs($0.width - b.width) < 1 && abs($0.height - b.height) < 1 }
        }
        var found: [Window] = []
        for id in ids {
            // A hidden app's windows aren't on screen, and a hidden app can be slow to answer.
            guard let w = windows[id], NSRunningApplication(processIdentifier: w.pid)?.isHidden != true else { continue }
            let rect = cached?[id] ?? fallback[id]
            guard let b = rect, screenSized(b), w.isFullScreen else {
                if rect.map(screenSized) == false { refusedFullScreen.remove(id) }
                continue
            }
            found.append(w)
        }
        return found
    }

    /// The green button or ⌃⌘F: the window fills the screen on its own workspace, or goes back where it was
    /// (`FullScreenFill`). No Space, no slide, nothing to wait for.
    func toggleFill(_ target: AXUIElement?) {
        guard active else { return }
        if switching { return enqueue { [weak self] in self?.toggleFill(target) } }
        refresh()
        // A window just opened may not be tracked yet, so the element the gesture found is used as it is.
        var w: Window?
        if let target, let id = target.windowID {
            var pid: pid_t = 0
            AXUIElementGetPid(target, &pid)
            w = windows[id] ?? Window(id: id, element: target, pid: pid, appName: NSRunningApplication(processIdentifier: pid)?.localizedName ?? "")
        } else {
            // The front window by the window server's order, not by asking the app.
            w = Windows.front(in: windows)
        }
        guard let w, let current = w.frame else { return NSSound.beep() }
        let fill = Windows.visibleArea(near: current)
        let next = FullScreenFill.target(current: current, fill: fill, record: filled[w.id])
        let filling = next == fill
        w.setFrame(next)
        // At its largest size already, short of the screen (character cells, a maximum): the fill changed nothing.
        let stuck = filling && filled[w.id] == nil && (w.frame.map { FullScreenFill.isFilling($0, current) } ?? false)
        if stuck { w.setFrame(FullScreenFill.smaller(fill)) }
        setFill(filling && !stuck ? FullScreenFill.Record(from: current, landed: w.frame ?? next) : nil, for: w.id)
        // A green button on a window behind the front one: the click never reached it, so it comes forward here.
        AXUIElementPerformAction(w.element, kAXRaiseAction as CFString)
        NSRunningApplication(processIdentifier: w.pid)?.activate()
        Trace.log("fill window=\(w.id) \(filling ? "on" : "off")")
    }

    /// A window's title bar started moving: a window this filled goes back to its earlier size under the pointer.
    func unfillForDrag(_ id: WindowID, at pointer: CGPoint) {
        guard active, !switching, FullScreenGestures.isEnabled else { return }
        refresh()
        guard let w = windows[id], let current = w.frame else { return }
        switch FullScreenFill.dragStart(current: current, fill: Windows.visibleArea(near: current), record: filled[id], pointer: pointer) {
        case let .unfill(next):
            w.setFrame(next)
            setFill(nil, for: id)
            Trace.log("fill window=\(id) off: dragged away from=\(current) to=\(next)")
        case .forget:
            setFill(nil, for: id)
            Trace.log("fill window=\(id) record dropped: resized since it filled, frame=\(current)")
        case .leftToMacOS:
            Trace.log("fill window=\(id) drag left to macOS: full size, no record, frame=\(current)")
        case .ordinary:
            break
        }
    }

    /// Each display's whole frame and visible area in window-server coordinates, as `DragRelease` takes them.
    static func dragDisplays() -> [(frame: CGRect, visible: CGRect)] {
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        return NSScreen.screens.map { (frame: Geometry.toAX($0.frame, primaryHeight: primaryHeight),
                                       visible: Geometry.toAX($0.visibleFrame, primaryHeight: primaryHeight)) }
    }

    /// A drag of a window ended and it has held still: one the overview covered and that dropped nowhere goes back to its
    /// frame from before the overview, and one whose title bar is out of reach comes back far enough to grab. Anything
    /// else stays where the person put it. Only a window on the workspace you're on.
    func correctAfterDrag(_ id: WindowID, end: DragEnd) {
        guard active, !switching, let w = windows[id], model.workspace(of: id).map(model.isShown) == true,
              !w.isMinimized, let f = w.frame else { return }
        guard let fix = DragRelease.correction(for: f, after: end, displays: Self.dragDisplays()) else { return }
        let next = fix.frame
        if next.size == f.size { w.setOrigin(next.origin) } else { w.setFrame(next) }
        switch fix {
        case .backToBeforeOverview: Trace.log("drag end window=\(id) back to its frame before the overview: \(f) to \(next)")
        case .titleBarBackInReach: Trace.log("drag end window=\(id) title bar out of reach at \(f), moved to \(next.origin)")
        }
    }

    /// Whether Polycarp filled window `id` and it still has the size it landed at: a record kept after a resize by hand
    /// doesn't count (`FullScreenFill.DragStart.forget`).
    func filledHere(_ id: WindowID, frame: CGRect) -> Bool {
        guard let landed = filled[id]?.landed else { return false }
        return abs(frame.width - landed.width) <= 3 && abs(frame.height - landed.height) <= 3
    }

    /// Windows this filled, so a second press puts each back. Kept across launches: an update or a restart must not leave
    /// a filled window with a green button that does nothing.
    private lazy var filled: [WindowID: FullScreenFill.Record] = Self.loadFilled()
    private static let filledURL = folder.appendingPathComponent("filled.json")

    private static func loadFilled() -> [WindowID: FullScreenFill.Record] {
        guard let data = try? Data(contentsOf: filledURL) else { return [:] }
        return (try? JSONDecoder().decode([WindowID: FullScreenFill.Record].self, from: data)) ?? [:]
    }

    private func setFill(_ record: FullScreenFill.Record?, for id: WindowID) {
        filled[id] = record
        // A filled window has no tile at mouse-down. Its drag cannot trigger a tile drop, and a frame
        // change alone can skip the scan. Tiling defers this look until the button comes up.
        if record == nil { onSettled() }

        let alive = Set(windows.keys)
        let kept = filled.filter { alive.contains($0.key) }
        guard let data = try? JSONEncoder().encode(kept) else { return }
        Spaces.writer.async { try? data.write(to: Spaces.filledURL, options: .atomic) }
    }

    /// macOS full screen moves a window to a desktop of its own, where BaneySpaces can't hide or
    /// show it. Full screen you choose (a video, a presentation) stays until you switch
    /// workspaces; a window left in full screen from before BaneySpaces started comes back out
    /// at launch and fills the screen.
    func flattenFullScreen() {
        guard active else { return }
        if switching { return enqueue { [weak self] in self?.flattenFullScreen() } }
        whenFresh(full: true) { [self] in
            // Each window's full-screen flag is asked of its app off the main thread.
            let list = windows.values.filter { !refusedFullScreen.contains($0.id) }
            Spaces.axQueue.async { [weak self] in
                let fullScreen = list.filter(\.isFullScreen)
                DispatchQueue.main.async {
                    guard let self, self.active, !fullScreen.isEmpty else { return }
                    if self.switching { return self.enqueue { [weak self] in self?.flattenFullScreen() } }
                    self.flatten(fullScreen)
                }
            }
        }
    }

    private func flatten(_ fullScreen: [Window]) {
        parking = false
        switching = true
        generation += 1
        let gen = generation
        leaveFullScreen(fullScreen, fill: true) { [self] _ in
            guard gen == generation, active else { return }
            holding = true
            refresh(full: true, asking: [], then: { [self] in
                holding = false
                persist()
                finish()
            })
        }
    }

    /// Takes windows out of full screen, and with `fill` fills the screen with each. Calls back
    /// with the windows that refused, which are remembered so they aren't asked again.
    private func leaveFullScreen(_ fullScreen: [Window], fill: Bool, then: @escaping ([Window]) -> Void) {
        let chromiumIDs = Set(["net.imput.helium", "com.baney.polycarp.browser", "com.google.Chrome",
                               "org.chromium.Chromium", "com.brave.Browser", "com.microsoft.edgemac",
                               "com.vivaldi.Vivaldi", "company.thebrowser.Browser"])
        var chromium: [Window] = []
        var nonChromium: [Window] = []
        for w in fullScreen {
            if let bid = NSRunningApplication(processIdentifier: w.pid)?.bundleIdentifier, chromiumIDs.contains(bid) {
                chromium.append(w)
            } else {
                nonChromium.append(w)
            }
        }
        // Chromium browsers ignore AXFullScreen = false; press their fullscreen button once without stalling 0.8 s.
        for w in chromium { w.pressFullScreenButton() }
        for w in nonChromium { w.exitFullScreen() }
        // Any non-Chromium app that ignored AXFullScreen gets the green button fallback.
        if !nonChromium.isEmpty {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                nonChromium.filter(\.isFullScreen).forEach { $0.pressFullScreenButton() }
            }
        }
        waitUntil(timeout: 4, interval: 0.05, { fullScreen.allSatisfy { !$0.isFullScreen } }) {
            // The exit animation keeps resizing the window for a moment after the flag flips.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [self] in
                var refused: [Window] = []
                for w in fullScreen {
                    if w.isFullScreen {
                        refused.append(w)
                        refusedFullScreen.insert(w.id)
                        NSSound.beep()
                    } else if fill, let f = w.frame {
                        w.setFrame(Windows.visibleArea(near: f))
                    }
                }
                then(refused)
            }
        }
    }

    /// Sends the focused window to workspace `n` and follows it there.
    func moveFocused(to n: Int) {
        guard active, Workspaces.range.contains(n) else { return }
        if switching { return enqueue { [weak self] in self?.moveFocused(to: n) } }
        // A window opened a moment ago is scanned first; the window in front comes from the window server.
        holdUntilFresh { [self] in
            guard let w = Windows.front(in: windows) else {
                NSLog("Polycarp: no window to move (focused app pid %d)", NSWorkspace.shared.frontmostApplication?.processIdentifier ?? -1)
                return NSSound.beep()
            }
            model.assign(w.id, to: n)
            switchTo(n)
        }
    }

    /// Runs `body` once the window list is fresh, holding every other request meanwhile (they queue as during a
    /// switch), so key presses keep their order though the scan runs in the background. Whatever queued runs after
    /// `body`, or after the switch it starts.
    func holdUntilFresh(full: Bool = false, asking: Set<pid_t> = [], _ body: @escaping () -> Void) {
        parking = false
        switching = true
        holding = true
        let gen = generation
        refresh(full: full, asking: asking, then: { [weak self] in
            guard let self, gen == self.generation, self.active else { return }
            self.holding = false
            self.switching = false
            body()
            if !self.switching { self.finish() }
        })
    }

    /// Asks apps something through Accessibility off the main thread; `then` gets the answer on the main thread,
    /// unless Polycarp stopped or a switch started meanwhile (the answer is about a desktop that's gone): then `dropped`.
    private func ask<T>(_ question: @escaping () -> T, then: @escaping (T) -> Void, dropped: (() -> Void)? = nil) {
        let gen = generation
        Spaces.axQueue.async { [weak self] in
            let answer = question()
            DispatchQueue.main.async {
                guard let self, self.active else { return }
                guard gen == self.generation else { dropped?(); return }
                then(answer)
            }
        }
    }

    /// Clicking a Dock icon or using ⌘Tab can focus a window on another workspace. Go there,
    /// and land on the window that was picked. Activations BaneySpaces caused are ignored.
    func appActivated(_ app: NSRunningApplication) {
        let pid = app.processIdentifier
        guard active, pid != getpid() else { return }
        defer { frontPid = pid }
        hiddenCheck.cancel(pid)
        Windows.markResponsive(pid)
        // Its title may have changed while it was in back (a tab switch): the switcher and the dock show the new one.
        refreshDetails(of: pid)
        // Asked for by `openWindowHere`: its window is on the way, here.
        let name = app.localizedName ?? "pid \(pid)"
        if let o = opening, o.pid == pid, Date() < o.until { return Trace.log("activated \(name): its window opens here") }
        activatedAt = Date()
        if switching {
            if pid != expectedFront { followPending = true }
            return Trace.log("activated \(name) mid-switch: \(pid == expectedFront ? "ours" : "looked at after")")
        }
        if Date() < settleUntil, pid == expectedFront || verifiedMenuHandoff() { return Trace.log("activated \(name): ours, settling") }
        Trace.log("activated \(name) on \(model.current)")
        followFocus()
    }

    /// The window each app last had in focus, to tell a window closing (⌘W) from the person
    /// picking another window of the same app.
    private var lastKey: [pid_t: WindowID] = [:]
    /// A window a switch tried and failed to raise, until when. Focus moving elsewhere in that
    /// app meanwhile is the app catching up, not a choice.
    private var intended: [pid_t: (id: WindowID, until: Date)] = [:]

    /// The app's window on this workspace that should take focus, if it has one: the one used
    /// last here, or any visible one.
    /// `minimized` defaults to asking each window; the focus paths pass what they asked off the main thread.
    private func windowHere(of pid: pid_t, minimized: ((WindowID) -> Bool)? = nil) -> Window? {
        let minimized = minimized ?? { [windows] id in windows[id]?.isMinimized ?? false }
        // This display's workspace first, then the other displays'.
        let order = [model.current] + model.shown.values.sorted().filter { $0 != model.current }
        for n in order {
            let here = model.windows(on: n).compactMap { windows[$0] }
                .filter { $0.pid == pid && !minimized($0.id) && saved.frames[$0.id] == nil }
            if let last = model.lastFocused[n], let w = here.first(where: { $0.id == last }) { return w }
            if let w = here.first { return w }
        }
        return nil
    }

    /// The window in focus on its workspace, and its app the one used there last.
    func noteFocus(_ id: WindowID) {
        model.noteFocus(id)
        windowOrder.note(id)
        onFocus(id)
        guard let pid = windows[id]?.pid, let n = model.workspace(of: id) else { return }
        activations.note("\(pid)", on: n, at: Date().timeIntervalSinceReferenceDate)
    }

    /// Stamps the activation, then tells the dock. The stamp comes first so the reload reads the new
    /// order: a same-app window change sends no `didActivateApplication` to reload it later. A
    /// display change already notifies; any other case notifies here.
    private func noteFocusAndReload(_ id: WindowID) {
        noteFocus(id)
        if !noteFocusedDisplay(of: id) { onChange?() }
    }

    /// An app that quit loses its place in the order: its process id may come back as another app.
    func appQuit(_ pid: pid_t) {
        let at = ProcessInfo.processInfo.systemUptime
        if active { leaveNow(Set(windows.filter { $0.value.pid == pid }.keys), how: "quit", at: at) }
        activations.forget("\(pid)")
    }

    /// Focuses a window on this workspace, marking the activation as BaneySpaces' own.
    private func stay(on w: Window) {
        expectedFront = w.pid
        settleUntil = Date().addingTimeInterval(0.3)
        noteFocusAndReload(w.id)
        // Only a raise that landed makes this the window you were in.
        if w.focus() { lastKey[w.pid] = w.id }
    }

    /// An app came to the front (Dock click, ⌘Tab, a link opening it). If it has a window on this
    /// workspace, stay here and use that one: macOS tends to focus the app's most recent window,
    /// which may belong to another workspace. Only an app with nothing here takes you to its
    /// workspace.
    private func followFocus() {
        guard let app = NSWorkspace.shared.frontmostApplication, app.processIdentifier != getpid() else {
            return Trace.log("followFocus none: front is \(NSWorkspace.shared.frontmostApplication?.localizedName ?? "none")")
        }
        // A newly activated app may have just become a regular app: re-read the app list, which
        // forces a scan only if it changed.
        RunningApps.invalidate()
        let pid = app.processIdentifier
        // Its focused window and standard windows are asked of the app off the main thread, once a window it opened a
        // moment ago is scanned.
        whenFresh { [self] in
            let mine = windows.values.filter { $0.pid == pid }
            ask({ Windows.look(at: pid, windows: mine) }) { [self] look in
                // A switch that started meanwhile looks again when it's done.
                if switching { followPending = true; return Trace.log("followFocus waits: a switch started during the look") }
                guard let w = look.focused.flatMap({ windows[$0] }), let n = model.workspace(of: w.id) else {
                    return Trace.log("followFocus none: \(app.localizedName ?? "pid \(pid)") has no known focused window")
                }
                followed(w, on: n, pid: pid, look: look)
            } dropped: { [self] in
                // A switch overtook the look (one `applyScan` queued, say): follow once it's done, as `finish` does.
                Trace.log("followFocus waits: a switch overtook the look")
                followPending = true
                if !switching { followIfPending() }
            }
        }
    }

    /// The rest of `followFocus`, with the app's focused window `w` on workspace `n` and what the app said about its
    /// windows (`look`), asked off the main thread. Nothing here asks the app again.
    private func followed(_ w: Window, on n: Int, pid: pid_t, look: Windows.FocusLook) {
        decidedAt = activatedAt
        let known = look.standard
        let minimized: (WindowID) -> Bool = { look.minimized[$0] ?? false }
        // An agent action on this very window (for its whole run and a moment after), or an app the agent
        // launched, caused this: it is not you picking the app. Your own windows of the same app are never
        // ignored: only the window the action works on.
        if model.isShown(n) && saved.frames[w.id] == nil {
            // The app in front just closed its last window here, quit or hid, and macOS handed
            // focus to an app on the other display: you're still on this one.
            if model.shown.count > 1, let d = model.display(showing: n), d != model.focusedDisplay,
               activatedAt.timeIntervalSince(max(leftAt, handedOffAt)) < 0.5 {
                Trace.log("followFocus stayed on this display: \(w.appName) came forward after the front app left")
                if let id = model.lastFocused[model.current], let t = windows[id], saved.frames[id] == nil, t.pid != pid {
                    stay(on: t)
                } else {
                    takeFocus()
                }
                return
            }
            lastKey[pid] = w.id
            noteFocusedDisplay(of: w.id)
            noteFocus(w.id)
            // An app BaneySpaces hid, opening a window here: macOS unhid all of it, so its windows
            // from other workspaces are in sight too. They go back out of view.
            if strayed(pid, minimized: minimized) {
                Trace.log("followFocus here: \(w.appName) on \(n); its other windows go back out of view")
                return switchTo(model.current, announce: false, reapply: true)
            }
            Trace.log("followFocus here: \(w.appName) on \(n)")
            return persist()
        }
        // A window its own app had put away, shown again now: a screenshot tool's result, say. It comes here, and you stay.
        let away = ReappearedWindow.isAway(hasRecord: saved.frames[w.id] != nil,
                                           atHidingSpot: look.frame.map { Geometry.isStranded($0, screens: Windows.screens()) } ?? true,
                                           justSwitched: activatedAt.timeIntervalSince(max(leftAt, handedOffAt)) < 0.5)
        if ReappearedWindow.belongsHere(workspaceShown: model.isShown(n), onAgentWorkspace: n == Self.agentWorkspace,
                                        parked: away, appHiddenByUs: saved.hiddenApps.contains(pid),
                                        minimized: minimized(w.id), fullScreen: look.fullScreen,
                                        onScreen: !Windows.allOffscreen([w.id])) {
            Trace.log("followFocus stayed: \(w.appName) showed a window it had put away; it comes here")
            if n == Workspaces.scratchpad { return showScratchpad() }
            saved.frames[w.id] = nil
            model.assign(w.id, to: model.current, focus: true)
            lastKey[pid] = w.id
            noteFocus(w.id)
            return switchTo(model.current, announce: false, reapply: true)
        }
        if let here = windowHere(of: pid, minimized: minimized) {
            Trace.log("followFocus stayed: \(w.appName) has a window here")
            return stay(on: here)
        }
        // When the app in front closes its last window here, quits or hides (a switch hiding it
        // too), macOS hands focus to the next app in line on its own: often one BaneySpaces just
        // put away, parked or hidden. That isn't you picking it: stay here, and an app the
        // activation unhid goes back into hiding. Following it pulled you off the workspace you
        // had just gone to, Finder or Ghostty a moment after you arrived.
        let putAway = (saved.frames[w.id] != nil && parkedPids().contains(pid)) || saved.hiddenApps.contains(pid)
        // Timed from when the activation arrived: one that came mid-switch is only looked at once
        // the switch, parking included, is over.
        if putAway, activatedAt.timeIntervalSince(max(leftAt, handedOffAt)) < 0.5 {
            Trace.log("followFocus stayed: \(w.appName) came forward after the front app left")
            if let id = model.lastFocused[model.current], let t = windows[id], saved.frames[id] == nil, t.pid != pid {
                stay(on: t)
            } else {
                takeFocus()
            }
            if saved.hiddenApps.contains(pid) { hideOnceBehind(pid) }
            // Unless it came forward to open a window here after all (its New Window key, pressed
            // right after the switch): that window shows.
            waitOffMain(timeout: 0.5, interval: 0.02, { !Windows.standardIDs(of: pid).subtracting(known).isEmpty }) { [self] in
                guard active, !switching else { return }
                showNewWindow(of: pid, besides: known) { _ in }
            }
            return
        }
        // A browser brought forward with nothing of it here is opening a link in a window it already has
        // (R-F4): go there at once, without the new-window wait below. A browser set to open links in a new
        // window shows it on the workspace you were taken to, beside its other windows.
        if Catalog.isBrowser(NSRunningApplication(processIdentifier: pid)?.bundleIdentifier,
                             defaultBrowser: Self.defaultBrowserID) {
            following += 1
            Trace.log("followFocus at once: \(w.appName) is a browser")
            return followAway(w, to: n, pid: pid)
        }
        // An app opening a new window (a global New Window key, a file opened in it) comes
        // forward before the window exists, still focused on its window elsewhere: Ghostty's
        // came 54 ms after it activated. Give the window that long to show up here before
        // following the app away.
        let gen = generation
        following += 1
        let ticket = following
        waitOffMain(timeout: Self.newWindowGrace, interval: 0.02, {
            !Windows.standardIDs(of: pid).subtracting(known).isEmpty
        }) { [self] in
            let front = NSWorkspace.shared.frontmostApplication
            guard following == ticket, gen == generation, active, !switching, front?.processIdentifier == pid else {
                return Trace.log("followFocus dropped: \(w.appName) to \(n); front now \(front?.localizedName ?? "none")"
                                 + (following == ticket ? "" : ", a later activation") + (switching ? ", mid-switch" : "")
                                 + (gen == generation ? "" : ", a switch ran") + (active ? "" : ", inactive"))
            }
            showNewWindow(of: pid, besides: known) { [self] shown in
                guard !shown else { return Trace.log("followFocus stayed: \(w.appName) opened a window here") }
                guard following == ticket, active, !switching else {
                    return Trace.log("followFocus dropped: \(w.appName) to \(n) after its new-window wait"
                                     + (following == ticket ? "" : ", a later activation") + (switching ? ", mid-switch" : "")
                                     + (active ? "" : ", inactive"))
                }
                followAway(w, to: n, pid: pid)
            }
        }
    }

    /// `followFocus`'s last step: the app came forward with nothing of it here and opened no window here.
    private func followAway(_ w: Window, to n: Int, pid: pid_t) {
        // Something on the agent workspace came forward on its own (an agent's click fell
        // back to the foreground, an app took focus): you stay where you are, and so does your
        // typing, which must never go into a window out of sight.
        if !AgentWorkspace.mayFollow(to: n, current: model.current, agent: Self.agentWorkspace) {
            Trace.log("followFocus stayed: \(w.appName) is on the agent workspace")
            if let id = model.lastFocused[model.current], let t = windows[id], saved.frames[id] == nil, t.pid != pid {
                stay(on: t)
            } else {
                takeFocus()
            }
            return
        }
        Trace.log("followFocus \(w.appName) to \(n)")
        lastKey[pid] = w.id
        noteFocus(w.id)
        switchTo(n, announce: true)
    }

    /// Hides an app BaneySpaces put away that came forward on its own, once it's out of the front:
    /// hiding the app in front makes macOS pick yet another app. Not if it has a window here by
    /// then (one it opened).
    private func hideOnceBehind(_ pid: pid_t) {
        waitUntil(timeout: 0.3, interval: 0.01, { NSWorkspace.shared.frontmostApplication?.processIdentifier != pid }) { [self] in
            guard active, !model.visibleWindows.contains(where: { windows[$0]?.pid == pid }) else { return }
            // Still in front (focus didn't move here): the workspace is applied again instead,
            // which hides it the usual way.
            guard NSWorkspace.shared.frontmostApplication?.processIdentifier != pid else {
                return switching ? () : switchTo(model.current, announce: false)
            }
            guard let app = NSRunningApplication(processIdentifier: pid), !app.isHidden else { return }
            ownHides.insert(pid)
            ownHidesUntil = Date().addingTimeInterval(1)
            app.hide()
            saved.hiddenApps.insert(pid)
        }
    }

    /// How long an app that came forward gets to open a window here before BaneySpaces follows
    /// it to its workspace. Long enough for an app to make a window after activating, short
    /// enough that a Dock click on an app elsewhere still feels immediate.
    private static let newWindowGrace: TimeInterval = 0.2
    /// The app that opens https links, by bundle ID.
    private static func defaultBrowserID() -> String? {
        guard let url = URL(string: "https://example.com"),
              let app = NSWorkspace.shared.urlForApplication(toOpen: url) else { return nil }
        return Bundle(url: app)?.bundleIdentifier
    }
    /// Counts followFocus calls; one waiting out `newWindowGrace` stands down for a newer one.
    private var following = 0

    /// The app has windows on other workspaces that aren't out of view: it was unhidden.
    private func strayed(_ pid: pid_t, minimized: (WindowID) -> Bool) -> Bool {
        guard NSRunningApplication(processIdentifier: pid)?.isHidden == false else { return false }
        return windows.values.contains { $0.pid == pid && model.workspace(of: $0.id).map { !model.isShown($0) } == true
            && saved.frames[$0.id] == nil && !minimized($0.id) }
    }

    /// When the app in front last closed a window here, quit or hid. An activation right after
    /// that is macOS picking the next app, not you.
    private var leftAt = Date.distantPast
    /// When a switch last handed focus away from the app in front (hid it, left a parked app,
    /// or went to an empty workspace). macOS then picks an app to put in front on its own.
    private var handedOffAt = Date.distantPast
    /// When the last app activation BaneySpaces didn't ask for arrived.
    private var activatedAt = Date.distantPast
    /// The `activatedAt` a follow decision was last made for (`followed`): a re-apply after it carries that decision.
    private var decidedAt = Date.distantPast
    /// An app `openWindowHere` asked for a window, until when: its coming forward isn't followed.
    private var opening: (pid: pid_t, until: Date)?
    /// The app in front, as of the last activation.
    private var frontPid: pid_t?
    /// Apps BaneySpaces itself just hid; their hide notifications arrive late.
    private var ownHides: Set<pid_t> = []
    private var ownHidesUntil = Date.distantPast

    /// An app quit or hid (⌘Q, ⌘H). Only the app in front counts, and not BaneySpaces' own hiding.
    func appLeft(_ pid: pid_t) {
        guard pid == frontPid, !(ownHides.contains(pid) && Date() < ownHidesUntil) else { return }
        leftAt = Date()
    }

    /// The front app moved focus to another of its windows without an app switch. Two cases:
    /// the window you were in closed (⌘W), and the app picked its next window on its own; or you
    /// chose a window yourself (the Window menu, ⌘`). A closed window keeps you on this workspace,
    /// so typing never lands in a hidden window. A window you chose takes you to its workspace.
    /// An app said one of its windows opened, closed, minimized or came back (R-TS6): that app is scanned now, and a
    /// window the window server already dropped leaves the model at once.
    private func windowNote(_ pid: pid_t, _ note: FocusWatcher.WindowNote, _ element: AXUIElement) {
        guard active else { return }
        let at = ProcessInfo.processInfo.systemUptime
        switch note {
        case .created:
            let appName = NSRunningApplication(processIdentifier: pid)?.localizedName ?? "App"
            Spaces.axQueue.async { [weak self] in
                AXUIElementSetMessagingTimeout(element, 0.25)
                let id = element.windowID
                let scanAttrs = [kAXSubroleAttribute, kAXModalAttribute, kAXTitleAttribute, kAXMinimizedAttribute, "AXFullScreen"] as CFArray
                let (subrole, modal, title, minimized, fullScreen) = element.scanAttributes(scanAttrs)
                // Sheets, popovers, tooltips, modal dialogs, and Chromium helper windows are not standard tiled windows:
                // skip them so they never emit phantom 3 s `.new` causes or trigger redundant scans.
                if modal == true || (subrole != nil && subrole != kAXStandardWindowSubrole as String) {
                    if let id, modal != true { DispatchQueue.main.async { self?.notWindows.insert(id) } }
                    return
                }
                var resizable: Bool?
                if subrole == kAXStandardWindowSubrole as String {
                    var settable = DarwinBoolean(false)
                    if AXUIElementIsAttributeSettable(element, kAXSizeAttribute as CFString, &settable) == .success {
                        resizable = settable.boolValue
                    }
                }
                DispatchQueue.main.async {
                    guard let self, self.active else { return }
                    self.onWindowNote(TileCauses.Cause(.new, at: at, pid: pid))
                    if let id, subrole == kAXStandardWindowSubrole as String, self.windows[id] == nil,
                       self.pendingLayout[id] == nil, self.dormant[id] == nil, self.leftEarly[id] == nil,
                       !self.switching, let b = WindowMoves.bounds(of: [id])[id] {
                        var appeared: [WindowID: DisplayKey] = [:]
                        var displayResolved = true
                        if self.model.shown.count > 1 {
                            let displays = Windows.displays()
                            let frames = Dictionary(displays.map { ($0.key, $0.frame) }, uniquingKeysWith: { a, _ in a })
                            if let d = Geometry.display(of: b, in: frames) {
                                appeared[id] = d
                            } else {
                                displayResolved = false
                            }
                        }
                        if displayResolved {
                            self.notWindows.remove(id)
                            self.windows[id] = Window(id: id, element: element, pid: pid, appName: appName)
                            self.details[id] = WindowDetails(title: title, minimized: minimized)
                            if let resizable { self.scannedTiling[id] = (resizable: resizable, fullScreen: fullScreen) }
                            _ = self.model.sync(seen: [id], alive: Set(self.model.home.keys).union([id]), on: appeared)
                            if let p = self.probe, p.pids.contains(pid) { self.model.assign(id, to: p.workspace, focus: false) }
                            self.persist()
                            self.onSettled()
                            self.onChange?()
                        }
                    }
                    self.refresh(full: false, asking: [pid], then: nil)
                }
            }
            return
        case .destroyed:
            if let id = windows.first(where: { CFEqual($0.value.element, element) })?.key, let n = model.workspace(of: id) {
                destroyedIDs.insert(id)
                onWindowNote(TileCauses.Cause(.close, at: at, workspace: n))
                if mayBeTab(id) { onWindowsLeft([id], "destroyed", at) } else { leaveNow([id], how: "destroyed", at: at) }
            }
        case .minimized:
            if let id = windows.first(where: { CFEqual($0.value.element, element) })?.key, model.workspace(of: id) != nil {
                minimizedAt[id] = Date()
                onWindowsLeft([id], "minimized", at)
            }
        case .restored:
            if let id = windows.first(where: { CFEqual($0.value.element, element) })?.key { minimizedAt[id] = nil }
        }
        let before = model
        refresh(full: false, asking: [pid], then: nil)
        if !switching, model != before {
            persist()
            onChange?()
        }
    }

    /// R-TS8: windows that left their workspace give their space back now, not at the next scan. Each is kept in
    /// `leftEarly`, so a note that was wrong costs a window nothing. Mid-switch the switch's own scan takes them out.
    private func leaveNow(_ ids: Set<WindowID>, how: String, at: Double) {
        let here = ids.filter { model.workspace(of: $0) != nil }
        guard !here.isEmpty else { return }
        if !switching {
            for id in here { if let n = model.workspace(of: id) { leftEarly[id] = .init(workspace: n, serial: scanSerial) } }
            model.sync(seen: [], alive: Set(model.home.keys).subtracting(here))
            persist()
        }
        // Tiling times the close and looks at once (Tiling.left).
        onWindowsLeft(here, how, at)
        if !switching { onChange?() }
    }

    /// A closed tab's hidden sibling takes its tile (`TilingEngine` swaps it in); taking the tab out first would fill
    /// the space and then give it back. With one of its app's windows on that workspace not drawn, the scan decides.
    private func mayBeTab(_ id: WindowID) -> Bool {
        guard let pid = windows[id]?.pid, let n = model.workspace(of: id) else { return false }
        // A tab behind another looks closed to a scan, so it waits in `dormant`, not in the model.
        if dormant.contains(where: { $0.value.pid == pid && $0.value.workspace == n }) { return true }
        let mates = Set(model.windows(on: n).filter { $0 != id && windows[$0]?.pid == pid && !isMinimized($0) })
        guard !mates.isEmpty else { return false }
        let places = WindowMoves.places(of: mates)
        return mates.contains { places[$0]?.onScreen != true }
    }

    private func focusMovedWithin(_ pid: pid_t) {
        guard active else { return }
        // Another window or tab in front has another title.
        refreshDetails(of: pid)
        guard !switching, Date() > settleUntil,
              NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { return }
        // Which window has focus, and which the app still lists, are asked off the main thread, once a window it opened
        // a moment ago is scanned.
        whenFresh { [self] in
            let mine = windows.values.filter { $0.pid == pid }
            ask({ Windows.look(at: pid, windows: mine) }) { [self] look in
                guard !switching, NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { return }
                movedWithin(pid, look: look)
            }
        }
    }

    /// The rest of `focusMovedWithin`, with what the app said (`look`). Nothing here asks the app again.
    private func movedWithin(_ pid: pid_t, look: Windows.FocusLook) {
        guard let w = look.focused.flatMap({ windows[$0] }), let n = model.workspace(of: w.id) else { return }
        let minimized: (WindowID) -> Bool = { look.minimized[$0] ?? false }
        if let i = intended[pid], Date() < i.until, i.id != w.id, model.workspace(of: i.id).map(model.isShown) == true,
           !model.isShown(n) || saved.frames[w.id] != nil, let target = windows[i.id] {
            return stay(on: target)
        }
        intended[pid] = nil
        let previous = lastKey[pid]
        lastKey[pid] = w.id
        guard !model.isShown(n) || saved.frames[w.id] != nil else {
            return noteFocusAndReload(w.id)
        }
        // A window minimized or closed (even one an app only hid) is one you left, not chose from.
        let chosen = previous.map { $0 != w.id && windows[$0].map { !minimized($0.id) } == true && look.listed?.contains($0) == true } ?? false
        if chosen {
            noteFocus(w.id)
            switchTo(n, announce: true)
        } else if let here = windowHere(of: pid, minimized: minimized) {
            stay(on: here)
        } else {
            switchTo(model.current, announce: false)
        }
    }

    /// The running apps on the parked list (see `ParkedApps`) that answer Accessibility. A busy
    /// app is hidden as before: parking needs it to answer, hiding doesn't.
    private func parkedPids() -> Set<pid_t> {
        let ids = ParkedApps.bundleIDs
        // Apps with a window on the agent workspace stay drivable from behind, like the list's.
        let agents = AgentWorkspace.parkedApps(owners: windows.mapValues(\.pid), home: model.home, agent: Self.agentWorkspace)
        guard !ids.isEmpty || !agents.isEmpty else { return [] }
        let unsure = lastScan?.unsure ?? []
        return Set(windows.values.map(\.pid)).filter { pid in
            Windows.isResponsive(pid) && !unsure.contains(pid) && !SlowMovers.contains(pid)
                && (agents.contains(pid) || NSRunningApplication(processIdentifier: pid)?.bundleIdentifier.map(ids.contains) == true)
        }
    }

    /// Each app with a window, by name and bundle identifier, for the parked-apps menu.
    func appsWithWindows() -> [(name: String, bundleID: String)] {
        var seen = Set<String>()
        return windows.values.sorted { $0.appName.localizedCompare($1.appName) == .orderedAscending }.compactMap { w in
            guard let id = NSRunningApplication(processIdentifier: w.pid)?.bundleIdentifier, seen.insert(id).inserted else { return nil }
            return (w.appName, id)
        }
    }

    /// Re-applies the workspace you're on, after the parked-apps list changed.
    func reapply() { switchTo(model.current, takeFocus: false, announce: false, reapply: true) }

    /// Every window onto workspace 1, all visible. The way out of any tangle.
    func gatherOnOne() {
        guard active else { return }
        if switching { return enqueue { [weak self] in self?.gatherOnOne() } }
        holdUntilFresh(full: true) { [weak self] in self?.gather() }
    }

    private func gather() {
        let screens = Windows.screens()
        for w in windows.values where saved.frames[w.id] == nil && !w.isMinimized {
            guard let f = w.frame, Geometry.isStranded(f, screens: screens) else { continue }
            w.setFrame(Geometry.restoreFrame(saved: nil, size: f.size, screens: screens))
        }
        for id in model.home.keys { model.assign(id, to: 1) }
        switchTo(1)
    }

    /// Puts every hidden window back on screen. Runs on quit, so BaneySpaces never strands a
    /// window. A window it can't reach right now keeps its saved frame for the next launch.
    func restoreAll() {
        // Quitting or losing permission: every parked window must be reached before Polycarp lets go.
        refreshNow()
        let screens = Windows.screens()
        for (id, frame) in saved.frames {
            guard let w = windows[id], restore(w, to: frame, screens: screens) else { continue }
            saved.frames[id] = nil
        }
        for (id, frame) in stowed { if let w = windows[id] { _ = restore(w, to: frame, screens: screens) } }
        stowed = [:]
        for pid in saved.hiddenApps { NSRunningApplication(processIdentifier: pid)?.unhide() }
        saved.hiddenApps = []
        EnhancedUI.restoreAll()
        persist()
    }

    /// The Mac woke. Apps that missed Accessibility while it slept were benched (up to 10 minutes) as if hung, so their
    /// windows went unplaced after wake: every app is asked again, the window list is read in full, and the workspace
    /// you're on is applied again, as for a display change.
    func didWake() {
        Windows.clearBench()
        RunningApps.invalidate()
        Trace.log("wake: every app asked again; workspace \(model.current) applied again")
        guard active else { return }
        if !switching { refresh(full: true) }
        screensChanged()
    }

    /// The display layout changed: put hidden windows at the new hiding spot. macOS sends a burst
    /// of these on wake and on plugging in a display, so act once, after it settles, and leave
    /// focus where it is (a dialog may hold it).
    func screensChanged() {
        screensWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.screensWork = nil
            guard self.active else { return }
            if self.switching { return self.enqueue { [weak self] in self?.screensChanged() } }
            // A display plugged in shows a workspace of its own; one unplugged stops showing its.
            self.noteDisplays()
            // macOS moved windows around for the change; any on a shown workspace that landed on
            // another display goes back to its workspace's display.
            self.returnToDisplays()
            self.switchTo(self.model.current, takeFocus: false, announce: false, reapply: true)
        }
        screensWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: work)
    }

    /// One window as the viewer shows it.
    struct Entry: Identifiable {
        let id: WindowID
        let pid: pid_t
        let app: String
        let title: String
    }

    /// A window's title as the last background read found it (`details`); "" before the first.
    func title(of id: WindowID) -> String { details[id]?.title ?? "" }

    // What tiling reads (`tilingView`).
    /// The window in front on the workspace in use, by the window server's stacking order.
    func front() -> WindowID? {
        Windows.front(in: windows) { [saved] id in saved.frames[id] == nil }.flatMap { model.workspace(of: $0.id) == model.current ? $0.id : nil }
    }
    func window(_ id: WindowID) -> Window? { windows[id] }
    func isMinimized(_ id: WindowID) -> Bool { details[id]?.minimized ?? false }
    /// Its app said it minimized in the last 2 s: drawn or not, it is out of the layout (R-TS8). After that the scan's
    /// own reading (`isMinimized`, off screen) holds.
    func minimizedJustNow(_ id: WindowID) -> Bool { minimizedAt[id].map { -$0.timeIntervalSinceNow < 2 } ?? false }
    /// Out of sight with its workspace.
    func isParked(_ id: WindowID) -> Bool { saved.frames[id] != nil }

    /// The windows on workspace `n`, for the viewer, the dock and the switcher. Titles are the last background read's
    /// (`refreshDetails`): nothing here asks an app.
    func entries(on n: Int) -> [Entry] {
        model.windows(on: n).compactMap { id in
            windows[id].map { Entry(id: id, pid: $0.pid, app: $0.appName, title: title(of: id)) }
        }
    }

    /// Running apps with no window to see on any workspace (the agent's included): none at all, or
    /// only minimized ones (`BackgroundApps`). Call after `refresh()`.
    /// An app BaneySpaces hid has its windows on a workspace, so it isn't one. A window not scanned
    /// yet that a saved layout names counts as on its workspace, so a launch doesn't flash them all.
    func backgroundApps() -> [BackgroundApps.Entry] {
        var byPid: [pid_t: [Window]] = [:]
        for (id, w) in windows where model.workspace(of: id) != nil { byPid[w.pid, default: []].append(w) }
        var tracked: [BackgroundApps.TrackedWindow] = []
        let hiddenApps = RunningApps.hidden(among: Set(byPid.keys))
        for (pid, var list) in byPid {
            // A hidden app's window closing doesn't prompt a scan, so its record can outlive it and
            // keep a windowless app off the list. Ask the app, as `focusApp` does; one on another
            // macOS desktop is never listed from here, so it still counts.
            // The listing is the app's last scan answer (`whenFreshWithHidden` asks hidden apps again when the launcher opens).
            if hiddenApps.contains(pid), let a = answers[pid], a.answered, !a.partial {
                list = list.filter { a.listed.contains($0.id) || !Windows.onNoOtherDesktop($0.id) }
            }
            // One window that isn't minimized settles it. Minimized state is the scan's (`details`): this runs on every
            // launcher open, on the main thread, and asks no app.
            for w in list {
                let minimized = details[w.id]?.minimized ?? false
                tracked.append(.init(pid: pid, isMinimized: minimized))
                if !minimized { break }
            }
        }
        for e in pendingLayout.values where model.workspace(of: e.window) == nil { tracked.append(.init(pid: e.pid, isMinimized: false)) }
        let trackedPids = Set(tracked.filter { !$0.isMinimized }.map(\.pid))
        // Dialogs and alerts aren't tracked windows, yet they are on screen: one look at the window
        // server for every app's normal-layer windows showing now.
        let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        let showing = Set(info.compactMap { w -> pid_t? in
            // Invisible helper windows sit on the same layer; they show nothing.
            guard (w[kCGWindowLayer as String] as? NSNumber)?.intValue == 0,
                  (w[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 0 > 0,
                  let b = (w[kCGWindowBounds as String] as? NSDictionary).flatMap({ CGRect(dictionaryRepresentation: $0) }),
                  b.width > 40, b.height > 40 else { return nil }
            return (w[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value
        })
        // Windows on another macOS desktop (full screen) from the window server, which answers when
        // a busy app doesn't; a window the app closed but kept is on no desktop and doesn't count.
        // Read only once some app needs it: every window of every desktop is a big list.
        lazy var serverWindows: [pid_t: [WindowID]] = {
            var out: [pid_t: [WindowID]] = [:]
            for w in CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? [] {
                // The same filter as `showing`: invisible helper windows show nothing on any desktop.
                guard (w[kCGWindowLayer as String] as? NSNumber)?.intValue == 0,
                      (w[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 0 > 0,
                      let id = (w[kCGWindowNumber as String] as? NSNumber)?.uint32Value,
                      let owner = (w[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value,
                      let b = (w[kCGWindowBounds as String] as? NSDictionary).flatMap({ CGRect(dictionaryRepresentation: $0) }),
                      b.width > 40, b.height > 40 else { continue }
                out[owner, default: []].append(id)
            }
            return out
        }()
        // Only a candidate (a regular app with no tracked window) is asked about windows on other macOS desktops
        // (full screen): an Accessibility call each, so not for apps already settled.
        let running = RunningApps.forBackground(tracked: trackedPids) { pid in
            showing.contains(pid)
                || (serverWindows[pid]?.contains { model.workspace(of: $0) == nil && !Windows.onNoOtherDesktop($0) } ?? false)
        }
        return BackgroundApps.list(running: running, trackedWindows: tracked, selfPID: getpid())
    }

    /// Brings a background app (`backgroundApps()`) to the workspace you're on: unhides it; its most
    /// recent minimized window is restored onto this workspace; with no window, it opens one here
    /// (`openWindowHere`, else a reopen like a Dock click), and that window joins this workspace.
    func showBackgroundApp(_ pid: pid_t) {
        guard active else { return focusApp(pid) }
        if switching { return enqueue { [weak self] in self?.showBackgroundApp(pid) } }
        refresh()
        // The list was drawn a moment ago: an app that has since opened a window on some workspace
        // is just gone to, so nothing on another workspace is unhidden here or opened twice.
        guard backgroundApps().contains(where: { $0.pid == pid }) else { return focusApp(pid, announce: false) }
        let app = NSRunningApplication(processIdentifier: pid)
        if app?.isHidden == true { app?.unhide() }
        // Shown by hand, so BaneySpaces' record of having hidden it is stale.
        if saved.hiddenApps.remove(pid) != nil { persist() }
        let minimized = windows.values.filter { $0.pid == pid && model.workspace(of: $0.id) != nil && $0.isMinimized }
        // The window used last on its workspace, else the newest (window numbers only grow).
        let lastUsed = Set(model.lastFocused.values)
        if let pick = minimized.filter({ lastUsed.contains($0.id) }).max(by: { $0.id < $1.id }) ?? minimized.max(by: { $0.id < $1.id }) {
            let n = model.current
            model.assign(pick.id, to: n)
            focus(pick.id, on: n, announce: false)
            return
        }
        // The unhide lands when the app gets to it. Asked before then, a busy app can answer that
        // it has no window while one is coming back, and a New Window would make it a twin.
        // A second pick before the first lands would open a second window.
        guard picking.insert(pid).inserted else { return }
        waitUntil(timeout: 1, interval: 0.02, { NSRunningApplication(processIdentifier: pid)?.isHidden != true }) { [weak self] in
            guard let self else { return }
            // Still hidden at the deadline: it can't be asked yet, so it is only reopened.
            let settled = NSRunningApplication(processIdentifier: pid)?.isHidden != true
            // Held a moment past the wait, so a busy app's window has time to appear before a second
            // pick could press New Window again; released on a timer, so a dropped queue can't lock it out.
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in self?.picking.remove(pid) }
            let finish = { [weak self] in
                guard let self, self.active else { return }
                self.showWindowless(pid, settled: settled)
            }
            if self.switching { return self.enqueue(finish) }
            finish()
        }
    }

    /// Apps with a Background pick waiting on their unhide.
    private var picking = Set<pid_t>()

    /// The end of `showBackgroundApp` for an app with no window on any workspace. A window it has that
    /// no workspace holds (hidden before it was scanned, or launched hidden) joins this one. Only an
    /// app that clearly says it has no window gets a new one from its New Window command; when it
    /// can't say (busy, not answering) or its window isn't scanned yet, it is reopened like a Dock
    /// click, which shows the window it has rather than making another.
    private func showWindowless(_ pid: pid_t, settled: Bool) {
        // What the app lists is asked off the main thread.
        Spaces.axQueue.async { [weak self] in
            let listed = Windows.listedIDs(of: pid)
            let standard = Windows.standardIDs(of: pid)
            DispatchQueue.main.async {
                guard let self, self.active else { return }
                let go: () -> Void = { [weak self] in self?.windowless(pid, settled: settled, listed: listed, standard: standard) }
                if self.switching { return self.enqueue(go) }
                go()
            }
        }
    }

    private func windowless(_ pid: pid_t, settled: Bool, listed: Set<WindowID>?, standard: Set<WindowID>) {
        if !standard.isEmpty {
            // The app is scanned (in the background) so its windows are known before one joins this workspace.
            return whenFresh(asking: [pid]) { [self] in
                let n = model.current
                // One on another macOS desktop (full screen) stays there; only this desktop's join.
                let here = standard.filter { Windows.onNoOtherDesktop($0) }
                let adopt = here.filter { windows[$0] != nil && model.workspace(of: $0) == nil }
                for id in adopt { model.assign(id, to: n) }
                if let pick = adopt.max() ?? here.filter({ model.workspace(of: $0) == n }).max() {
                    return focus(pick, on: n, announce: false)
                }
                reopen(pid)
            }
        }
        if settled, listed?.isEmpty == true { return openWindowHere(pid) { [weak self] in self?.reopen(pid) } }
        reopen(pid)
    }

    /// Opens the app again, like a Dock click, which shows the window it has rather than making another.
    private func reopen(_ pid: pid_t) {
        guard let url = NSRunningApplication(processIdentifier: pid)?.bundleURL else { return focusApp(pid, announce: false) }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        NSWorkspace.shared.openApplication(at: url, configuration: config) { _, error in
            guard let error else { return }
            DispatchQueue.main.async { Trace.log("background app: reopening \(url.lastPathComponent) failed: \(error.localizedDescription)") }
        }
    }

    /// One window as the viewer shows it, with its workspace; nil for a window not on one.
    func entry(for id: WindowID) -> (Entry, Int)? {
        refresh()
        guard let w = windows[id], let n = model.workspace(of: id) else { return nil }
        return (Entry(id: id, pid: w.pid, app: w.appName, title: title(of: id)), n)
    }

    /// A window dragged to the top of the screen and let go over another workspace in the
    /// overview: it goes back to where the drag picked it up, then to workspace `n`, so it's
    /// waiting there where it was instead of pressed against the menu bar.
    /// `wanted` is asked again when the move runs, which may be after a switch in progress.
    func moveCarried(_ id: WindowID, to n: Int, from frame: CGRect, wanted: @escaping () -> Bool = { true }) {
        let inRange = Workspaces.range.contains(n)
        // `wanted` runs only once the first two hold.
        let want = active && inRange ? wanted() : nil
        guard want == true else {
            Trace.log("drop not wanted window=\(id) active=\(active) inRange=\(inRange) wanted=\(want.map { "\($0)" } ?? "unasked")")
            return
        }
        if switching { Trace.log("drop waits for a switch window=\(id)"); return enqueue { [weak self] in self?.moveCarried(id, to: n, from: frame, wanted: wanted) } }
        Trace.log("drop moves window=\(id) to=\(n)")
        // Already gone to `n` while the drop settled: the window is out of sight on the workspace
        // just left, so it goes back to its spot now, before the switch below shows it here.
        if model.isShown(n), let w = windows[id] { w.place(onDisplayOf(n, frame), currentSize: w.frame?.size ?? .zero) }
        // The window had the keyboard (it was just dragged) and the overview never took it, so
        // this workspace's next window takes it, or the empty-workspace holder when none is left.
        model.assign(id, to: n, focus: false)
        switchTo(model.current, announce: false, reapply: true)
        // Out of sight now, it goes back where the drag picked it up, never on screen here.
        let putBack: () -> Void = { [weak self] in self?.placeAway(id, at: frame) }
        if switching { enqueue(putBack) } else { putBack() }
    }

    /// A window on another workspace will come back at `frame`: a parked one's record says so,
    /// and one whose app is hidden moves there unseen.
    func placeAway(_ id: WindowID, at frame: CGRect) {
        guard active, let n = model.workspace(of: id), !model.isShown(n) else { return }
        if saved.frames[id] != nil {
            saved.frames[id] = frame
            persist()
        } else if let w = windows[id], saved.hiddenApps.contains(w.pid) {
            // BaneySpaces' own record says it hid the app; the move waits until the window
            // server has the window off screen, so it's never seen.
            waitUntil(timeout: 0.5, interval: 0.02, { Windows.allOffscreen([id]) }) { [weak self] in
                guard let self, self.model.workspace(of: id) == n, Windows.allOffscreen([id]) else {
                    return Trace.log("topDrag putBack skipped window=\(id): still on screen")
                }
                w.place(frame, currentSize: w.frame?.size ?? .zero)
            }
        } else {
            Trace.log("topDrag putBack skipped window=\(id): neither parked nor hidden")
        }
    }

    /// Records the window in front, so closing the viewer (or any switch back here) returns to it.
    func rememberFocus() {
        refresh()
        // The window in front by the window server's stacking order: the overview opens without asking any app.
        if let f = Windows.front(in: windows, preferring: { [saved] id in saved.frames[id] == nil }), model.workspace(of: f.id) == model.current {
            noteFocus(f.id)
        }
        persist()
    }

    /// Goes to workspace `n` and lands on one particular window there.
    func focus(_ id: WindowID, on n: Int, announce: Bool = true) {
        guard active else { return }
        if switching { return enqueue { [weak self] in self?.focus(id, on: n, announce: announce) } }
        // Picking a minimized window in the viewer means wanting it back.
        if let w = windows[id], w.isMinimized { w.unminimize() }
        // Already here: raise it directly. A switch would first record the window in front (the
        // app you're leaving, since docks and switchers never take focus) and land back on it.
        if model.isShown(n), let w = windows[id] {
            // A window still parked off screen here (an earlier restore didn't land) comes back first.
            if let frame = saved.frames[id], restore(w, to: frame, screens: Windows.screens()) { saved.frames[id] = nil }
            stay(on: w)
            persist()
            return
        }
        noteFocus(id)
        switchTo(n, announce: announce)
    }

    /// Goes to an app wherever it is: the window of it used last, on whichever workspace that is,
    /// preferring the workspace you're on. An app with no windows is simply brought forward.
    /// The workspace an app was last in front on, from each workspace's last-focused window,
    /// most recently visited workspace first.
    func lastWorkspace(of pid: pid_t) -> Int? {
        (recent + Array(Workspaces.range)).first { n in model.lastFocused[n].flatMap { windows[$0]?.pid } == pid }
    }

    /// `on` limits it to one workspace.
    func focusApp(_ pid: pid_t, on only: Int? = nil, announce: Bool = true) {
        guard active else { NSRunningApplication(processIdentifier: pid)?.activate(options: []); return }
        if switching { return enqueue { [weak self] in self?.focusApp(pid, on: only, announce: announce) } }
        // A hidden app's window closing doesn't prompt a scan (its windows are off screen anyway), so a hidden app is
        // asked which windows it has before one is picked: going to one it closed would bring nothing forward. Any
        // other app's closed window left the screen, which a scan notices. The scan runs in the background; other
        // requests wait their turn meanwhile.
        holdUntilFresh(asking: askIfHidden(pid)) { [self] in pickApp(pid, on: only, announce: announce) }
    }

    private func askIfHidden(_ pid: pid_t) -> Set<pid_t> {
        NSRunningApplication(processIdentifier: pid)?.isHidden == true ? [pid] : []
    }

    /// Goes to one window wherever it is by then (⌘Tab's pick); closed meanwhile, its app is still the choice. Like
    /// `focusApp`, it waits for a fresh window list without holding the main thread.
    func focusWindow(_ id: WindowID, pid: pid_t) {
        guard active else { NSRunningApplication(processIdentifier: pid)?.activate(options: []); return }
        windowOrder.pick(id, at: ProcessInfo.processInfo.systemUptime)
        if switching { return enqueue { [weak self] in self?.focusWindow(id, pid: pid) } }
        holdUntilFresh(asking: askIfHidden(pid)) { [self] in
            if let n = model.workspace(of: id) {
                windowOrder.raised(id, at: ProcessInfo.processInfo.systemUptime)
                return focus(id, on: n)
            }
            Trace.log("cmdTab commit window gone")
            pickApp(pid, on: nil, announce: true)
        }
    }

    private func pickApp(_ pid: pid_t, on only: Int?, announce: Bool) {
        let mine = windows.values.filter { $0.pid == pid && model.workspace(of: $0.id) != nil }
        let order = only.map { [$0] } ?? ([model.current] + recent.filter { $0 != model.current } + Array(Workspaces.range))
        for n in order {
            let here = mine.filter { model.workspace(of: $0.id) == n }
            guard !here.isEmpty else { continue }
            let last = model.lastFocused[n].flatMap { id in here.first { $0.id == id } }
            let pick = last ?? here.first { !(details[$0.id]?.minimized ?? false) } ?? here[0]
            return focus(pick.id, on: n, announce: announce)
        }
        if let only { return switchTo(only, announce: announce) }
        NSRunningApplication(processIdentifier: pid)?.activate(options: [])
    }

    /// Whether the app has a window on any workspace.
    func hasWindow(_ pid: pid_t) -> Bool { windows.values.contains { $0.pid == pid && model.workspace(of: $0.id) != nil } }

    /// Opens a new window of a running app here, with the app's own New Window command, and
    /// focuses it once it exists. The app stays hidden until then, and its windows on other
    /// workspaces stay where they are. `orElse` runs when the app has no New Window command; an app that makes no
    /// window in time is gone to instead. The app's menus are read, and the command pressed, off the main thread.
    /// `by` opens it some other way than the app's menu, off the main thread.
    func openWindowHere(_ pid: pid_t, by open: (() -> Bool)? = nil, orElse: @escaping () -> Void) {
        guard active else { return orElse() }
        // An app that comes forward for it isn't asking to be followed to its workspace. Set before the press, which
        // lands off the main thread, so an activation it causes can't arrive first.
        opening = (pid, Date().addingTimeInterval(1.5))
        Spaces.axQueue.async { [weak self] in
            let item = open == nil ? Windows.newWindowItem(pid) : nil
            let known = Windows.standardIDs(of: pid)
            let pressed = open?() ?? item.map { AXUIElementPerformAction($0, kAXPressAction as CFString) == .success } ?? false
            DispatchQueue.main.async {
                guard let self, self.active else { return }
                guard pressed else {
                    if self.opening?.pid == pid { self.opening = nil }
                    return orElse()
                }
                self.waitOffMain(timeout: 1.5, interval: 0.02, { !Windows.standardIDs(of: pid).subtracting(known).isEmpty }) { [weak self] in
                    guard let self, self.active else { return }
                    if self.switching { return self.enqueue { [weak self] in self?.finishOpening(pid, besides: known) } }
                    self.finishOpening(pid, besides: known)
                }
            }
        }
    }

    private func finishOpening(_ pid: pid_t, besides known: Set<WindowID>) {
        opening = nil
        showNewWindow(of: pid, besides: known) { [weak self] shown in if !shown { self?.focusApp(pid) } }
    }

    /// Shows a window the app just opened, which joined the workspace you're on: the app's others
    /// are parked before it shows, and it takes focus. `done(false)` when there's no such window.
    private func showNewWindow(of pid: pid_t, besides known: Set<WindowID>, _ done: @escaping (Bool) -> Void) {
        // The app is asked even if the window server shows no change: it may already have counted the window before
        // Accessibility listed it, and a quick refresh would then never look again.
        whenFresh(asking: [pid]) { [self] in
            guard let new = windows.values.first(where: { $0.pid == pid && !known.contains($0.id) && model.workspace(of: $0.id).map(model.isShown) == true }) else {
                return done(false)
            }
            lastKey[pid] = new.id
            noteFocus(new.id)
            switchTo(model.current, announce: false, reapply: true)
            done(true)
        }
    }

    /// Sends one window to workspace `n` without going there.
    func move(_ id: WindowID, to n: Int) { move([id], to: n) }

    /// Sends windows to workspace `n` without going there, in one switch.
    func move(_ ids: [WindowID], to n: Int) {
        guard active, Workspaces.range.contains(n), !ids.isEmpty else { return }
        if switching { return enqueue { [weak self] in self?.move(ids, to: n) } }
        let at = ProcessInfo.processInfo.systemUptime
        let leaving = Set(ids.filter { model.workspace(of: $0) != n })
        // The window last used there stays the one a visit lands on.
        for id in ids { model.assign(id, to: n, focus: false) }
        // The workspace it left fills now, before the switch parks it (R-TS8): it is away from there already.
        onWindowsLeft(leaving, "workspace", at)
        switchTo(model.current, takeFocus: false, announce: false, reapply: true)
    }

    /// The ⌘Tab switcher's list: the current workspace (even when empty), then others with
    /// windows, most recent first, then any remaining ones with windows in number order.
    /// Occupied counts the same entries the tile's caption counts, so no listed tile but the
    /// current one says "empty".
    func switcherOrder() -> [Int] {
        refresh()
        return WorkspaceSwitcherOrder.make(
            current: model.current,
            recent: recent,
            occupied: Set(Workspaces.range.filter { !entries(on: $0).isEmpty }),
            range: Array(Workspaces.range)
        )
    }

    /// ⌘Tab's window cards in order (`WindowSwitchOrder`), each with its workspace, and whether the first is the window
    /// you're in. The stacking order is the window server's, so nothing here asks an app.
    func switcherWindows() -> (cards: [(entry: Entry, workspace: Int)], inFront: Bool) {
        refresh()
        // Right after a switch macOS still reports the app you left (see `apply`).
        let pid = Date() < settleUntil ? expectedFront : NSWorkspace.shared.frontmostApplication?.processIdentifier
        // A window parked in the corner is on screen to the window server, not to you.
        let inSight = Windows.stacking(of: windows).filter { saved.frames[$0.id] == nil && model.workspace(of: $0.id).map(model.isShown) == true }
        let here = inSight.filter { model.workspace(of: $0.id) == model.current }
        // The app in front with no window here (the desktop clicked) leaves nothing in front.
        let front = inSight.first { $0.pid == pid }?.id
        var cards: [WindowID: (entry: Entry, workspace: Int)] = [:]
        for n in Workspaces.range { for e in entries(on: n) { cards[e.id] = (e, n) } }
        let list = windowOrder.list(front: front, stacking: here.map(\.id), windows: cards.map { id, c in
            .init(id: id, workspace: c.workspace, minimized: details[id]?.minimized ?? false)
        }, current: model.current, recent: recent, at: ProcessInfo.processInfo.systemUptime)
        if let front = list.front { windowOrder.note(front) }
        return (list.ids.compactMap { cards[$0] }, list.front != nil)
    }

    /// App names on workspace `n`, for the menu.
    func apps(on n: Int) -> [String] {
        var seen = Set<String>()
        return model.windows(on: n).compactMap { windows[$0]?.appName }.filter { seen.insert($0).inserted }
    }

    private func apply(_ plan: SwitchPlan, moveFocus: Bool = true, keep: pid_t? = nil) {
        guard active else { return }
        let gen = generation
        // What follows changes each app's windows on its own schedule. Held, they reach the screen as one change.
        ScreenHold.begin()
        let screens = Windows.screens()
        // macOS reports the new front app a moment late. Right after a switch, the app that
        // switch brought forward is the one really in front.
        let oldFront = Date() < settleUntil ? expectedFront : NSWorkspace.shared.frontmostApplication?.processIdentifier
        // 1. Everything on this workspace comes back. That includes an app hidden with ⌘H:
        //    going to its workspace means wanting to see it.
        // A hidden app may not answer until it's shown, so a saved window that hasn't been seen yet
        // still brings its app back when you go to its workspace.
        // An app that also has known windows elsewhere stays hidden: it isn't answering, so those
        // windows couldn't be parked. The retry scan brings the waiting window home instead.
        let elsewhere = Set(windows.values.filter { model.workspace(of: $0.id).map(model.isShown) != true }.map(\.pid))
        let waiting = Set(pendingLayout.values.filter { model.isShown($0.workspace) }.map(\.pid)).subtracting(elsewhere)
        // A workspace that went to another display takes its windows there, unseen: parked ones by
        // their record, ones whose app is hidden moved while it still is. Every shown workspace's,
        // so one that came back with a display lands on it.
        if model.shown.count > 1 {
            for (d, n) in model.shown { carry(model.windows(on: n), to: d) }
        }
        let direct = Set(NSRunningApplication.runningApplications(withBundleIdentifier: Catalog.steamHost)
            .filter { !$0.isTerminated && ScanApps.movesDirectly($0.bundleIdentifier) }.map(\.processIdentifier))
        let parkedApps = parkedPids().union(direct)
        // An app whose window a switch held for a workspace not shown goes out of sight with that workspace.
        let heldAway = pendingLayout.filter { heldWindows.contains($0.key) && !model.isShown($0.value.workspace) }.mapValues(\.pid)
        let how = Concealment(plan: plan, owner: TilingProbe.switchOwners(windows.mapValues(\.pid), probe: probe?.pids ?? []),
                              alsoShown: waiting, neverHidden: parkedApps,
                              alsoHidden: Set(heldAway.values), direct: direct, heldAway: heldAway)
        // One tiling keeps in the corner stays there.
        for id in plan.show where stowed[id] != nil { saved.frames[id] = nil }
        let home = plan.show.compactMap { id -> (Window, CGRect)? in
            guard let frame = saved.frames[id], let w = windows[id] else { return nil }
            return (w, frame)
        }
        // Parked windows go home first, unseen; only then do their apps show.
        bringHome(home, screens: screens, gen: gen, direct: direct) { [self] in
        // From scanned (or fullscreen, after leaving full screen and scanning again) to here:
        // planning the switch, carrying windows between displays and bringing parked windows home.
        clock.mark(.home)
        // An app with a window here parks its other windows now, before it shows (a hidden one
        // parks them unseen), so they never linger among this workspace's windows.
        let going = Set(model.windows(on: model.current).compactMap { windows[$0]?.pid }).union(waiting)
        let waking = how.waking(going: going, hiddenApps: saved.hiddenApps)
        parkAlongside(how, screens: screens, waking: waking) { [self] blocked in
        guard gen == generation, active else { return ScreenHold.end() }
        clock.mark(.alongside)
        // An app on the parked list that BaneySpaces hid comes back once its windows from other
        // workspaces are parked, later in this switch (see `park`).
        // Going to a workspace shows its apps, even one hidden with ⌘H. An app on the other
        // display's workspace comes back only if BaneySpaces hid it: one you hid stays hidden.
        for pid in waking.subtracting(blocked) {
            if let app = NSRunningApplication(processIdentifier: pid), app.isHidden { app.unhide() }
            saved.hiddenApps.remove(pid)
        }
        // A hidden app that didn't answer couldn't move its windows home; now shown, it may.
        // Even one that animates its moves: a slide beats a window missing from its workspace.
        for (w, frame) in home where saved.frames[w.id] != nil {
            if blocked.contains(w.pid) { continue }
            if direct.contains(w.pid), isMinimized(w.id) || minimizedJustNow(w.id) { continue }
            if restore(w, to: frame, screens: screens) { saved.frames[w.id] = nil }
        }
        clock.mark(.unhidden)
        // 2. Everything else leaves at once, except the app in front. Hiding a background app
        //    changes nothing about focus, so there's no reason to wait for it.
        let deferred: Set<pid_t> = moveFocus ? Set([oldFront].compactMap { $0 }).intersection(how.hideApps) : []
        // Our own hides are announced a moment later; they aren't an app you closed.
        // A browser you just brought forward stays (R-F5): it is followed once this switch is done.
        let kept: Set<pid_t> = keep.map { [$0] } ?? []
        ownHides = how.hideApps.subtracting(kept).union(Date() < ownHidesUntil ? ownHides : [])
        ownHidesUntil = Date().addingTimeInterval(1)
        let leavingParked: pid_t? = moveFocus ? oldFront.flatMap { parkedApps.contains($0) && !how.showApps.contains($0) ? $0 : nil } : nil
        conceal(how, apps: FocusKeep.hiddenNow(how.hideApps, deferred: deferred, kept: kept), screens: screens)
        clock.mark(.concealed)
        // 3. Focus moves to this workspace. Only then does the old front app hide: hiding the app
        //    in front makes macOS activate another app on its own, which would look like the
        //    person picking it.
        let target = ([plan.focus].compactMap { $0 } + plan.show)
            .compactMap { windows[$0] }.first { !blocked.contains($0.pid) && !isMinimized($0.id) && saved.frames[$0.id] == nil }
        let frontPid = target?.pid ?? getpid()
        if moveFocus { expectedFront = frontPid }
        var raised = false
        if moveFocus {
            if let target {
                emptyHolder.orderOut(nil)
                // The activation this causes is Polycarp's own and noted nowhere else.
                windowOrder.note(target.id)
                raised = target.focus()
                if raised { lastKey[target.pid] = target.id; intended[target.pid] = nil } else {
                    // The app may come forward on its own a moment later, focusing whatever window
                    // it used last. Until the raise lands, that isn't the person choosing it.
                    intended[target.pid] = (target.id, Date().addingTimeInterval(2))
                }
            } else {
                takeFocus()
            }
        }
        if raised, let target, direct.contains(target.pid) { menuTarget = (gen, target.pid, target.id) }
        clock.mark(.shown)
        let done = { [self] in
            guard gen == generation, active else { return ScreenHold.end() }
            clock.mark(.focused)
            // An app busy coming back from hiding can miss the raise. Try again once it has had
            // a moment, unless another switch came first.
            let leaving = deferred.filter(hiddenCheck.mayHide)
            if moveFocus, !raised, let target, hiddenCheck.mayFocus(frontPid) {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [self] in
                    guard gen == generation, active, hiddenCheck.mayFocus(frontPid), target.focus() else { return }
                    if direct.contains(target.pid) { menuTarget = (gen, target.pid, target.id) }
                    lastKey[target.pid] = target.id
                    intended[target.pid] = nil
                }
            }
            conceal(how, apps: leaving, screens: screens)
            verifyHidden(plan.hide, gen: gen)
            // Hiding the app in front makes macOS activate the next one in line, often a parked
            // app whose window sits in the corner. That's this switch, not you picking it.
            if !leaving.isEmpty { leftAt = Date() }
            // A parked app isn't hidden, so nothing forces it out of the front. If it's still
            // there, its key window is out of sight: typing must not go into it.
            var focusLanded = raised
            if let p = leavingParked, hiddenCheck.mayFocus(frontPid), Windows.focusedPid() == p {
                if let target, target.focus() {
                    lastKey[target.pid] = target.id
                    focusLanded = true
                } else {
                    takeFocus()
                    focusLanded = target == nil
                }
            }
            if moveFocus, target == nil, hiddenCheck.mayFocus(frontPid), Windows.focusedPid() != getpid() {
                // Finder is the last resort, unless it was just hidden: activating a hidden app
                // brings back its windows from other workspaces.
                takeFocus(finderFallback: !how.hideApps.contains(Self.finderPid ?? -1))
            }
            if moveFocus, !leaving.isEmpty || leavingParked != nil || target == nil { handedOffAt = Date() }
            clock.mark(.done)
            ScreenHold.end()
            // Only a switch that really brought an app forward vouches for the next one's idea of
            // which app is in front.
            if moveFocus, focusLanded || Windows.focusedPid() == frontPid { settleUntil = Date().addingTimeInterval(0.3) }
            // Target workspace is now shown and focused: open the write gate and let tiling arrange it immediately
            // while leaving windows (disjoint workspaces and PIDs) park in the background, unless another switch is queued.
            let switchQueued = queued.contains {
                if case .switchTo = $0 { return true }
                return false
            }
            if !switchQueued {
                parking = true
                onSettled()
            }
            // Windows from other workspaces leave last, behind the ones now in front.
            park(how, parkedApps: parkedApps, screens: screens, gen: gen) { [self] in
                clock.mark(.parked)
                clock.log(to: Spaces.folder.appendingPathComponent("timing.log"))
                noteLeftAway()
                persist()
                finish()
            }
        }
        // Nothing left that depends on focus: finish now, without waiting a timer tick.
        // Nothing left that depends on focus: finish now. An empty workspace still waits for
        // BaneySpaces to be in front, or the Finder fallback would fire on stale information.
        let waitForFocus = !deferred.isEmpty || (moveFocus && target == nil) || leavingParked != nil
        func focused() -> Bool {
            Windows.focusedPid() == frontPid || verifiedMenuHandoff()
        }
        if !waitForFocus || focused() { return done() }
        waitUntil(timeout: 0.5, interval: 0.01, focused, then: done)
        }
        }
    }

    func enqueue(_ action: @escaping () -> Void) { queued.append(.action(action)) }

    /// Ends a switch and runs what queued up during it, in order, then one check of an
    /// activation BaneySpaces didn't cause.
    private func finish() {
        switching = false
        parking = false
        holding = false
        onChange?()
        // A scan asked for during the switch runs now that nothing is moving.
        startScan()
        while !switching, !queued.isEmpty {
            switch queued.removeFirst() {
            case let .switchTo(n, focus, announce, reapply): switchTo(n, takeFocus: focus, announce: announce, reapply: reapply)
            case let .action(run): run()
            }
        }
        followIfPending()
        if !switching { DispatchQueue.main.async { [weak self] in self?.onSettled() } }
    }

    private var menuTarget: (gen: Int, pid: pid_t, id: WindowID)?
    private func verifiedMenuHandoff() -> Bool {
        guard let target = menuTarget, target.gen == generation, target.pid == expectedFront,
              windows[target.id]?.pid == target.pid else { return false }
        return ScanApps.menuHandoff(frontBundle: NSWorkspace.shared.frontmostApplication?.bundleIdentifier,
                                    target: target.id, top: Windows.stacking(of: windows).first?.id)
    }

    /// One check of an activation BaneySpaces didn't cause, once no switch runs.
    private func followIfPending() {
        guard !switching, followPending else { return }
        followPending = false
        if NSWorkspace.shared.frontmostApplication?.processIdentifier != expectedFront, !verifiedMenuHandoff() { followFocus() }
    }

    /// Bounded checks after focus settles. The normal offscreen case only reads
    /// WindowServer. A fallback move must survive a restart and a new activation
    /// during the disk write must always win.
    private func verifyHidden(_ away: [WindowID], gen: Int) {
        let candidates = hiddenCheck.candidates(away) { windows[$0]?.pid }
        HideVerification.schedule(candidates, enqueue: { delay, check in
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: check)
        }) { [self] candidates, complete in
            guard active, gen == generation else { return }
            func leaks() -> [WindowID: CGRect] {
                let seen = WindowMoves.describe(Set(candidates.keys)) { row, frame -> HideVerification.Observation in
                    let pid = (row[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value
                    return (pid, frame, row[kCGWindowIsOnscreen as String] as? Bool == true)
                }
                guard seen.values.contains(where: { $0.onScreen }) else { return [:] }
                return hiddenCheck.leaks(candidates, model: model, hidden: saved.hiddenApps,
                    front: NSWorkspace.shared.frontmostApplication?.processIdentifier, screens: Windows.screens(),
                    owner: { windows[$0]?.pid }) { id in
                        guard seen[id]?.onScreen == true, let pid = candidates[id], !isMinimized(id), !minimizedJustNow(id),
                              Windows.isResponsive(pid), NSRunningApplication(processIdentifier: pid)?.isActive == false else { return nil }
                        return seen[id]
                    }
            }
            let visible = leaks()
            guard !visible.isEmpty else { return complete([]) }
            checkpointParking(visible, gen: gen) { [self] durable in
                let fresh = durable && active && gen == generation ? leaks() : [:]
                let ids = HideVerification.commit(visible, fresh: fresh, durable: durable, generation: gen,
                                                  activeGeneration: active ? generation : nil, saved: &saved)
                let move = ids.compactMap { windows[$0] }
                defer { complete(Set(move.map(\.id))) }
                guard !move.isEmpty else { return }
                Trace.log("hide: parked \(move.count) away window(s) still in sight")
                WindowMoves.move(move, to: Geometry.hidingSpot(screens: Windows.screens()))
                persist()
            }
        }
    }

    private func conceal(_ how: Concealment, apps: Set<pid_t>, screens: [CGRect]) {
        // An activation can overtake the deferred hide while focus settles.
        let apps = apps.filter(hiddenCheck.mayHide)
        for pid in apps {
            guard let app = NSRunningApplication(processIdentifier: pid) else { continue }
            guard hiddenCheck.mayConceal(pid, hidden: app.isHidden, owned: saved.hiddenApps) else { continue }
            hiddenCheck.request(pid)
            // hide() can report failure and still hide the app, so record every request.
            app.hide()
            saved.hiddenApps.insert(pid)
        }
        // A hidden app's parked windows can go home once it's off screen; nobody sees them move.
        let home = saved.frames.compactMap { id, frame in windows[id].flatMap { apps.contains($0.pid) ? ($0, frame) : nil } }
        guard !home.isEmpty else { return }
        let gen = generation
        waitUntil(timeout: 0.3, interval: 0.01, { Windows.allOffscreen(Set(home.map(\.0.id))) }) { [self] in
            guard gen == generation, active else { return }
            let stillHidden = home.filter { saved.frames[$0.0.id] == $0.1 && saved.hiddenApps.contains($0.0.pid) }
            guard !stillHidden.isEmpty, Windows.allOffscreen(Set(stillHidden.map(\.0.id))) else { return }
            let bounds = WindowMoves.bounds(of: Set(stillHidden.map(\.0.id)))
            let targets = WindowMoves.targets(stillHidden, screens: screens, bounds: bounds)
            guard !targets.isEmpty else { return }
            Spaces.axQueue.async { [weak self] in
                guard let self, self.isCurrent(gen: gen) else { return }
                let stillHiddenTargets = targets.filter { NSRunningApplication(processIdentifier: $0.window.pid)?.isHidden == true }
                guard !stillHiddenTargets.isEmpty, Windows.allOffscreen(Set(stillHiddenTargets.map(\.window.id))) else { return }
                WindowMoves.place(stillHiddenTargets)
                guard self.isCurrent(gen: gen) else { return }
                let after = WindowMoves.bounds(of: Set(stillHiddenTargets.map(\.window.id)))
                let restoredIDs = Set(stillHiddenTargets.compactMap { t in
                    after[t.window.id].map { !Geometry.isStranded($0, screens: screens) } == true ? t.window.id : nil
                })
                DispatchQueue.main.async {
                    guard gen == self.generation, self.active else { return }
                    for id in restoredIDs where self.saved.hiddenApps.contains(self.windows[id]?.pid ?? -1) {
                        self.saved.frames[id] = nil
                    }
                }
            }
        }
    }

    /// Parks the windows of other workspaces that stay unhidden: their app has a window here, or
    /// it's kept usable by automation. Some apps (Chromium browsers like Helium) animate every
    /// move, so a window slides away only behind windows that hide its whole path. An app with
    /// nothing here hides for the moment its windows move instead; one with a window here moves
    /// in place.
    private func park(_ how: Concealment, parkedApps: Set<pid_t>, screens: [CGRect], gen: Int, then: @escaping () -> Void) {
        let spot = Geometry.hidingSpot(screens: screens)
        // Apps with a window here parked theirs already (`parkAlongside`).
        // On a native full-screen Space the window server lists only that Space, so "not listed" says nothing about a window.
        lazy var inSight: Set<WindowID>? = DockSpaces.current().unsafe ? nil : Windows.onScreenIDs()
        let there = how.park.compactMap { windows[$0] }.filter { !how.showApps.contains($0.pid) && !how.direct.contains($0.pid) }.filter { w in
            // Hidden by its own app (a tool's reused window): nothing to park, and a record would say Polycarp put it away.
            saved.frames[w.id] != nil || saved.hiddenApps.contains(w.pid) || (inSight?.contains(w.id) ?? true)
                || (NSRunningApplication(processIdentifier: w.pid)?.isHidden ?? false)
        }
        let states = WindowMoves.states(of: there)
        let todo = there.filter { w in
            guard let state = states[w.id], !state.minimized else { return false }
            if saved.frames[w.id] != nil { return state.frame.map { !Geometry.isStranded($0, screens: screens) } == true }
            // Visible until now: remember where it stood. No readable frame, no parking.
            saved.frames[w.id] = state.frame
            return state.frame != nil
        }
        // A parked-list app BaneySpaces hid earlier (it was busy, or a park failed) parks while
        // still hidden, and shows once that worked, even with nothing left to park.
        let hiddenByUs = parkedApps.filter { pid in
            !how.direct.contains(pid) && !how.showApps.contains(pid) && saved.hiddenApps.contains(pid) && NSRunningApplication(processIdentifier: pid)?.isHidden == true
                && !UnhideUndoesMoves.contains(pid)
        }
        guard !todo.isEmpty || !hiddenByUs.isEmpty else {
            then()
            return recheckParked([], spot: spot, screens: screens, gen: gen)
        }
        let moving = Set(todo.map(\.id))
        let server = WindowMoves.bounds(of: moving)
        func path(_ w: Window) -> CGRect {
            (server[w.id] ?? saved.frames[w.id] ?? .null).union(CGRect(origin: spot, size: CGSize(width: 1, height: 1)))
        }
        // Windows of apps hiding right now still read as on screen for a moment; they don't cover.
        let exposed = todo.filter { w in
            guard !UnhideUndoesMoves.contains(w.pid) else { return false }
            return hiddenByUs.contains(w.pid) || !Windows.isCovered(w.id, ignoring: moving, apps: how.hideApps, path: path(w))
        }
        let exposedIDs = Set(exposed.map(\.id))
        WindowMoves.move(todo.filter { !exposedIDs.contains($0.id) }, to: spot)
        whileHidden(exposed, move: { WindowMoves.move(exposed, to: spot) }) { [self] justHid in
            guard gen == generation, active else { return }
            let hid = justHid.union(hiddenByUs)
            settle(moving, goal: .parked(at: spot), screens: screens) { [self] in
                guard gen == generation, active else { return }
                // An app kept unhidden for automation can ignore the move, or stop answering.
                // Read it back: one whose window didn't park is hidden after all, rather than
                // left in sight on the wrong workspace.
                let bounds = WindowMoves.bounds(of: moving)
                var unparked = Set<pid_t>()
                for w in todo {
                    guard let b = bounds[w.id], !Geometry.isStranded(b, screens: screens) else { continue }
                    unparked.insert(w.pid)
                    // A window that never left stays home with no record. One that moved part
                    // way keeps its record, so it comes back where it stood.
                    if let f = saved.frames[w.id], abs(f.minX - b.minX) < 2, abs(f.minY - b.minY) < 2 { saved.frames[w.id] = nil }
                }
                for pid in unparked {
                    NSRunningApplication(processIdentifier: pid)?.hide()
                    saved.hiddenApps.insert(pid)
                }
                let reshown = hid.subtracting(unparked)
                for pid in reshown {
                    NSRunningApplication(processIdentifier: pid)?.unhide()
                    saved.hiddenApps.remove(pid)
                }
                then()
                recheckParked(todo.filter { reshown.contains($0.pid) }, spot: spot, screens: screens, gen: gen)
                // The wait ends when a window reaches the spot, and its app can still put it back just after. Looked at
                // again past the switch, so the switch doesn't wait for it.
                let inPlace = todo.filter { !reshown.contains($0.pid) && !unparked.contains($0.pid) }
                guard !inPlace.isEmpty else { return }
                DispatchQueue.main.asyncAfter(deadline: .now() + Settling.still) { [self] in
                    guard gen == generation, active else { return }
                    hide(cameBack(inPlace, screens: screens), why: "put back after parking")
                }
            }
        }
    }

    /// Windows parked for a workspace not shown that are in sight again.
    private func cameBack(_ list: [Window], screens: [CGRect]) -> [Window] {
        let bounds = WindowMoves.bounds(of: Set(list.map(\.id)))
        return list.filter { w in
            guard let b = bounds[w.id] else { return false }
            return ParkRecheck.cameBack(b, screens: screens, wantedAway: model.workspace(of: w.id).map { !model.isShown($0) } == true)
        }
    }

    /// Windows that won't stay parked: their apps are hidden instead.
    private func hide(_ stubborn: [Window], why: String) {
        guard !stubborn.isEmpty else { return }
        Trace.log("parked: \(why); hiding")
        let pids = Set(stubborn.map(\.pid))
        ownHides.formUnion(pids)
        ownHidesUntil = Date().addingTimeInterval(1)
        for pid in pids {
            NSRunningApplication(processIdentifier: pid)?.hide()
            saved.hiddenApps.insert(pid)
        }
        persist()
    }

    /// The read-back above is from before the unhide, and unhiding can undo the move: T3 Code's window jumped back 20 ms later and
    /// sat in sight on the wrong workspace. So look again once it's had time. One that came back is moved in plain sight, and
    /// remembered so it never goes through this again. One that still won't stay is hidden after all.
    private func recheckParked(_ moved: [Window], spot: CGPoint, screens: [CGRect], gen: Int) {
        guard gen == generation else { return }
        let direct = directAfterUnhide
        directAfterUnhide = nil
        guard !moved.isEmpty || direct != nil else { return }
        afterUnhide(gen) { [self] in
            if let direct { recheckDirect(direct) }
            guard !moved.isEmpty else { return }
            let returned = cameBack(moved, screens: screens)
            guard !returned.isEmpty else { return }
            for pid in Set(returned.map(\.pid)) { UnhideUndoesMoves.remember(pid) }
            Trace.log("parked: \(Set(returned.map(\.appName)).sorted().joined(separator: ", ")) came back when unhidden; moving in plain sight")
            returned.forEach { $0.setOrigin(spot) }
            DispatchQueue.main.asyncAfter(deadline: .now() + ParkRecheck.afterPlainMove) { [self] in
                guard gen == generation, active else { return }
                hide(cameBack(returned, screens: screens), why: "still in sight after a plain move")
            }
        }
    }

    private func afterUnhide(_ gen: Int, _ check: @escaping () -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + ParkRecheck.afterUnhide) { [self] in
            guard gen == generation, active else { return }
            check()
        }
    }

    private func inspectDirect(_ job: DirectParking, screens: [CGRect],
                               places: [WindowID: WindowMoves.Place]? = nil) -> DirectParking.Decision {
        let seen = places ?? WindowMoves.places(of: Set(job.owners.keys))
        return job.inspect(generation: generation, model: model, screens: screens, held: { id in
            guard heldWindows.contains(id), let entry = pendingLayout[id], !model.isShown(entry.workspace) else { return nil }
            return entry.pid
        }) { id in
            guard let w = windows[id], let app = NSRunningApplication(processIdentifier: w.pid) else { return nil }
            return (w.pid, seen[id]?.bounds, seen[id]?.onScreen == true, app.isHidden,
                    isMinimized(id) || minimizedJustNow(id), Windows.isResponsive(w.pid))
        }
    }

    /// The disk write never holds the main thread. Re-read a newly recorded window
    /// before moving it, then check where it actually landed before waking its owner.
    private func parkDirect(_ job: DirectParking, screens: [CGRect], places: [WindowID: WindowMoves.Place]? = nil,
                            move: @escaping ([Window]) -> Void, then: @escaping (DirectParking.Decision) -> Void) {
        let before = inspectDirect(job, screens: screens, places: places)
        let writing = before.homes.keys.contains { saved.frames[$0] == nil }
        checkpointParking(before.homes, gen: job.generation) { [self] durable in
            guard active, job.generation == generation else { return then(before) }
            let current = writing ? inspectDirect(job, screens: screens) : before
            var ready: [Window] = []
            if durable {
                for (id, frame) in current.homes where before.homes[id] == frame {
                    guard let w = windows[id], job.owners[id] == w.pid else { continue }
                    if saved.frames[id] == nil { saved.frames[id] = frame }
                    ready.append(w)
                }
            }
            move(ready)
            then(ready.isEmpty ? current : inspectDirect(job, screens: screens))
        }
    }

    private func recheckDirect(_ job: DirectParking) {
        guard job.generation == generation, active else { return }
        let screens = Windows.screens()
        var moved = Set<pid_t>()
        parkDirect(job, screens: screens, move: { ready in
            if !ready.isEmpty {
                WindowMoves.move(ready, to: Geometry.hidingSpot(screens: screens))
                moved = Set(ready.map(\.pid))
            }
        }) { [self] result in
            guard job.generation == generation, active else { return }
            var checked = result
            var changed = !moved.isEmpty
            let waking = job.waking.subtracting(result.blocked)
            for pid in waking {
                // The initial home pass could not reach this hidden owner. Check
                // every destination again before exposing any of its windows.
                let shown = model.visibleWindows.compactMap { windows[$0] }.filter { $0.pid == pid }
                guard !shown.isEmpty else { continue }
                for w in shown where !isMinimized(w.id) && !minimizedJustNow(w.id) {
                    guard let frame = saved.frames[w.id] else { continue }
                    guard Windows.isResponsive(pid), restore(w, to: frame, screens: screens) else {
                        checked.deferWake(pid, busy: !Windows.isResponsive(pid))
                        break
                    }
                    saved.frames[w.id] = nil
                    changed = true
                }
                guard !checked.blocked.contains(pid) else { continue }
                if let app = NSRunningApplication(processIdentifier: pid), app.isHidden { app.unhide() }
                saved.hiddenApps.remove(pid)
                changed = true
            }
            if changed { persist() }
            waitingDirect = job.next(checked, first: false, moved: moved)
            if waitingDirect != nil { scheduleRetry() }
        }
    }

    /// Park the other windows of apps shown here before unhiding them. Share one
    /// WindowServer read and one set of parallel moves with the direct helpers.
    private func parkAlongside(_ how: Concealment, screens: [CGRect], waking: Set<pid_t>, then: @escaping (Set<pid_t>) -> Void) {
        waitingDirect = nil
        directAfterUnhide = nil
        let hidden = waking.intersection(how.direct).filter { NSRunningApplication(processIdentifier: $0)?.isHidden == true }
        let job = DirectParking(how, generation: generation, waking: hidden) { windows[$0]?.pid }
        let candidates = how.park.compactMap { id -> Window? in
            guard let w = windows[id], !how.direct.contains(w.pid), how.showApps.contains(w.pid), !isMinimized(id) else { return nil }
            return w
        }
        guard !candidates.isEmpty || !job.owners.isEmpty else { return then([]) }
        let places = WindowMoves.places(of: Set(candidates.map(\.id)).union(job.owners.keys))
        var toPark: [Window] = []
        for w in candidates {
            guard let place = places[w.id] else { continue }
            let f = place.bounds
            if saved.frames[w.id] == nil {
                saved.frames[w.id] = f
            } else if Geometry.isStranded(f, screens: screens) {
                continue
            }
            toPark.append(w)
        }
        let move = { (direct: [Window]) in
            let all = toPark + direct
            if !all.isEmpty { WindowMoves.move(all, to: Geometry.hidingSpot(screens: screens)) }
        }
        guard !job.owners.isEmpty else { move([]); return then([]) }
        parkDirect(job, screens: screens, places: places, move: move) { [self] result in
            guard active, generation == job.generation else { return then(result.blocked) }
            var checked = result
            if !job.waking.isEmpty {
                for id in model.visibleWindows where saved.frames[id] != nil {
                    guard let w = windows[id], job.waking.contains(w.pid), !isMinimized(id), !minimizedJustNow(id) else { continue }
                    checked.deferWake(w.pid, busy: !Windows.isResponsive(w.pid))
                }
            }
            directAfterUnhide = job.next(checked, first: true)
            then(checked.blocked)
        }
    }

    /// Brings parked windows back to where they stood, unseen. A window whose whole path is
    /// behind other windows moves in place, and so does one whose app has windows in sight
    /// (hiding it would make those blink). Any other moves while its app is hidden for a
    /// moment. Either way the move finishes before anything in front of it goes away.
    private func bringHome(_ moves: [(Window, CGRect)], screens: [CGRect], gen: Int, direct: Set<pid_t>, then: @escaping () -> Void) {
        guard !moves.isEmpty else { return then() }
        // A window whose app doesn't answer can't move now; it isn't waited for.
        let server = WindowMoves.bounds(of: Set(moves.map(\.0.id)))
        let targets = WindowMoves.targets(moves.filter { w, _ in
            !direct.contains(w.pid) || (!isMinimized(w.id) && !minimizedJustNow(w.id))
        }, screens: screens, bounds: server)
        guard !targets.isEmpty else { return then() }
        let moving = Set(targets.map(\.window.id))
        lazy var inSight = Windows.pidsInSight(screens: screens)
        let exposed = targets.filter { m in
            let w = m.window
            if direct.contains(w.pid) { return false }
            if NSRunningApplication(processIdentifier: w.pid)?.isHidden == true { return true }
            return !inSight.contains(w.pid) && !Windows.isCovered(w.id, ignoring: moving, apps: [], path: (server[w.id] ?? .null).union(m.to))
        }
        let exposedIDs = Set(exposed.map(\.window.id))
        WindowMoves.place(targets.filter { !exposedIDs.contains($0.window.id) })
        whileHidden(exposed.map(\.window), move: { WindowMoves.place(exposed) }) { [self] hid in
            guard gen == generation, active else { return }
            let live = targets.filter { Windows.isResponsive($0.window.pid) }
            let goal = Dictionary(uniqueKeysWithValues: live.map { ($0.window.id, $0.to.origin) })
            settle(Set(live.map(\.window.id)), goal: .home(goal), screens: screens) { [self] in
                guard gen == generation, active else { return }
                // A busy app can drop the move: the window only counts as shown once it's on
                // screen. Otherwise it stays parked in the record and the next switch tries again.
                let bounds = WindowMoves.bounds(of: moving)
                for m in targets {
                    let id = m.window.id
                    let minimized = direct.contains(m.window.pid) && (isMinimized(id) || minimizedJustNow(id))
                    DirectParking.restored(id, frame: bounds[id], minimized: minimized, screens: screens, saved: &saved)
                }
                for pid in hid {
                    NSRunningApplication(processIdentifier: pid)?.unhide()
                    saved.hiddenApps.remove(pid)
                }
                then()
            }
        }
    }

    /// Hides the apps of `windows` that are showing, runs `move` once the window server has
    /// them off screen, and hands back the apps it hid for the caller to show again. They're
    /// recorded as hidden meanwhile, so a quit or crash mid-switch still brings them back.
    private func whileHidden(_ windows: [Window], move: @escaping () -> Void, then: @escaping (Set<pid_t>) -> Void) {
        guard !windows.isEmpty else { return then([]) }
        let apps = Set(windows.map(\.pid)).compactMap { NSRunningApplication(processIdentifier: $0) }.filter { !$0.isHidden }
        let hid = Set(apps.map(\.processIdentifier))
        ownHides.formUnion(hid)
        ownHidesUntil = Date().addingTimeInterval(1)
        saved.hiddenApps.formUnion(hid)
        if !hid.isEmpty { persist() }
        apps.forEach { $0.hide() }
        let ids = Set(windows.map(\.id))
        waitUntil(timeout: 0.3, interval: 0.01, { Windows.allOffscreen(ids) }) {
            move()
            then(hid)
        }
    }

    /// Waits until each window has stopped where it was sent (`Settling`). Some apps animate a move over several frames; an
    /// app whose window was still changing position late is remembered in `SlowMovers` and hidden instead of parked from
    /// then on.
    private func settle(_ ids: Set<WindowID>, goal: Settling.Goal, screens: [CGRect], then: @escaping () -> Void) {
        WindowMoves.settle(ids, goal: goal, screens: screens) { [self] slow in
            let slowIDs = Set(slow.compactMap { windows[$0]?.pid }.compactMap { NSRunningApplication(processIdentifier: $0)?.bundleIdentifier })
            let fastIDs = Set(ids.subtracting(slow).compactMap { windows[$0]?.pid }.compactMap { NSRunningApplication(processIdentifier: $0)?.bundleIdentifier }).subtracting(slowIDs)
            for id in fastIDs { SlowMovers.recordFast(id) }
            for id in slowIDs where !SlowMovers.bundleIDs.contains(id) {
                if SlowMovers.recordSlow(id) {
                    Trace.log("slow mover: \(id) animated \(SlowMovers.threshold) moves in a row; hiding it instead of parking")
                }
            }
            then()
        }
    }

    /// Brings a parked window back and reads it back. A busy app can drop the move, so the
    /// window only counts as shown once it is actually on screen; otherwise it stays parked in
    /// the record and the next switch tries again.
    private func restore(_ w: Window, to frame: CGRect, screens: [CGRect]) -> Bool {
        guard let f = w.frame else { return false }
        w.place(Geometry.restoreFrame(saved: frame, size: f.size, screens: screens), currentSize: f.size)
        guard let now = w.frame else { return false }
        return !Geometry.isStranded(now, screens: screens)
    }

    /// Called when BaneySpaces stops being the active app: the holder's job is over.
    func dropEmptyHolder() { emptyHolder.orderOut(nil) }

    private lazy var emptyHolder: NSPanel = {
        let p = KeyablePanel(contentRect: NSRect(x: 0, y: 0, width: 1, height: 1),
                             styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.alphaValue = 0.01
        p.ignoresMouseEvents = true
        p.hasShadow = false
        p.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        return p
    }()

    private static var finderPid: pid_t? {
        NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first?.processIdentifier
    }

    /// Nothing on this workspace can take focus, so BaneySpaces takes it and typing goes nowhere.
    /// If macOS won't hand it over, Finder gets it, as on an empty Mac desktop.
    private func takeFocus(finderFallback: Bool = false) {
        Windows.makeFrontmost(getpid())
        NSApp.activate(ignoringOtherApps: true)
        // An app with no window loses focus to whatever macOS picks next, which would pull the
        // person off the empty workspace. A clear, click-through window keeps focus here.
        emptyHolder.orderFrontRegardless()
        emptyHolder.makeKey()
        guard finderFallback, Windows.focusedPid() != getpid(), let finder = Self.finderPid else { return }
        Windows.makeFrontmost(finder)
    }

    // MARK: Displays

    /// Tells the model which displays are connected now. After a change, windows macOS moves
    /// for it aren't taken for ones you dragged, for `displaysSettle`.
    private func noteDisplays() {
        let keys = Windows.displays().map(\.key)
        let before = (model.order, model.shown)
        model.reserved = Self.agentWorkspace.map { [$0] } ?? []
        model.displays(keys)
        guard model.order != before.0 || model.shown != before.1 else { return }
        displaysSettleUntil = Date().addingTimeInterval(Self.displaysSettle)
        Trace.log("displays \(model.shown.sorted { $0.value < $1.value }.map { "\($0.key.prefix(8))=\($0.value)" })")
    }

    /// The display under the pointer is the one you're on: a click there (on a window, the
    /// desktop, the top bar or the overview) makes it the one ⌘1 to ⌘9 change. Going by the window
    /// in front alone, the Workspace Dock on the iPad switched the laptop (Donovan, 2026-10-28).
    func usePointerDisplay() {
        useDisplay(of: NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) })
    }

    /// The display a BaneySpaces panel sits on (the top bar) is the one its actions change.
    func useDisplay(of screen: NSScreen?) { use(display: screen.flatMap(Windows.key(of:))) }

    /// Makes display `key` the one ⌘1–⌘9 change. During a switch it waits its turn in the queue,
    /// ahead of whatever the same press asks for next, so a top bar number pressed mid-switch
    /// still switches the bar's display.
    func use(display key: DisplayKey?) {
        guard active, model.shown.count > 1, let key, model.shown[key] != nil else { return }
        if switching { return enqueue { [weak self] in self?.use(display: key) } }
        guard key != model.focusedDisplay else { return }
        model.focus(display: key)
        Trace.log("display in use: \(key.prefix(8)) showing \(model.current)")
        onChange?()
        persist()
    }

    /// The workspace a screen shows (the current one with a single display).
    func workspace(onScreen s: NSScreen?) -> Int {
        s.flatMap(Windows.key(of:)).flatMap { model.shown[$0] } ?? model.current
    }

    /// How long after displays change that windows moving between them are macOS's doing.
    private static let displaysSettle: TimeInterval = 3
    private var displaysSettleUntil = Date.distantPast

    /// Windows on a shown workspace that sit on another display (macOS put them there when a
    /// display came or went) go to their workspace's display.
    private func returnToDisplays() {
        guard model.shown.count > 1 else { return }
        let displays = Windows.displays()
        let frames = Dictionary(displays.map { ($0.key, $0.frame) }, uniquingKeysWith: { a, _ in a })
        for w in windows.values where saved.frames[w.id] == nil && !w.isMinimized {
            guard let n = model.workspace(of: w.id), let d = model.display(showing: n), let f = w.frame,
                  let at = Geometry.display(of: f, in: frames), at != d,
                  let from = displays.first(where: { $0.key == at }), let to = displays.first(where: { $0.key == d }) else { continue }
            w.place(Geometry.carry(f, from: from.visible, to: to.visible), currentSize: f.size)
            Trace.log("window \(w.id) of \(w.appName) back to the display showing \(n)")
        }
    }

    /// The window with focus is on display `d`'s workspace: that display is the one ⌘N changes.
    /// Returns whether the focused display changed (and `onChange` fired).
    @discardableResult
    private func noteFocusedDisplay(of id: WindowID) -> Bool {
        guard model.shown.count > 1, let n = model.workspace(of: id), n != Self.agentWorkspace,
              let d = model.display(showing: n), d != model.focusedDisplay else { return false }
        model.focus(display: d)
        onChange?()
        return true
    }

    /// Windows you dragged onto another display join the workspace that display shows. Parked
    /// windows (off every display) and minimized ones are left alone.
    ///
    /// Only movement seen counts as a drag: a window last seen on its workspace's display that's
    /// now on another. One that turns up on the wrong display without being seen leave its own (a
    /// carry that didn't land while its app was hidden) goes back to its display instead of
    /// changing workspace. With `act` false (right after displays changed) it only takes note.
    /// `bounds` and `minimized` come from the window server and the scan, so nothing here asks an app until a window
    /// really has to move back.
    private func noteMovedAcrossDisplays(_ list: [Window], frames: [DisplayKey: CGRect], act: Bool,
                                         bounds: (WindowID) -> CGRect?, minimized: (WindowID) -> Bool) {
        seenOn = seenOn.filter { windows[$0.key] != nil }
        var moved = false
        let displays = Windows.displays()
        for w in list where saved.frames[w.id] == nil && !minimized(w.id) {
            guard let n = model.workspace(of: w.id), model.isShown(n), let f = bounds(w.id),
                  let d = Geometry.display(of: f, in: frames), let mine = model.display(showing: n) else { continue }
            let before = seenOn[w.id]
            seenOn[w.id] = d
            guard act, d != mine else { continue }
            if before == mine {
                if model.moved(w.id, to: d) {
                    Trace.log("window \(w.id) of \(w.appName) moved to the display showing \(model.shown[d] ?? 0)")
                    moved = true
                }
            } else if let from = displays.first(where: { $0.key == d }), let to = displays.first(where: { $0.key == mine }) {
                w.place(Geometry.carry(f, from: from.visible, to: to.visible), currentSize: f.size)
                seenOn[w.id] = mine
                Trace.log("window \(w.id) of \(w.appName) back to the display showing \(n) (it wasn't dragged there)")
            }
        }
        if moved { persist() }
    }

    /// A window goes to the workspace display `d` shows. `placing` also moves it there, which a tiled workspace does itself.
    func send(_ id: WindowID, to d: DisplayKey, placing: Bool) -> Bool {
        guard active, !switching, let w = windows[id], let n = model.shown[d], model.moved(id, to: d) else { return false }
        if placing, let f = WindowMoves.bounds(of: [id])[id] {
            w.place(onDisplayOf(n, f), currentSize: f.size)
            seenOn[id] = d
        }
        Trace.log("window \(id) of \(w.appName) sent to the display showing \(n)")
        persist()
        onChange?()
        return true
    }

    /// The display each window in sight was on at the last look.
    private var seenOn: [WindowID: DisplayKey] = [:]

    /// `frame` on the display showing workspace `n`: carried there if it's on another one.
    private func onDisplayOf(_ n: Int, _ frame: CGRect) -> CGRect {
        let displays = Windows.displays()
        let frames = Dictionary(displays.map { ($0.key, $0.frame) }, uniquingKeysWith: { a, _ in a })
        guard let d = model.display(showing: n), let to = displays.first(where: { $0.key == d }),
              let fromKey = Geometry.display(of: frame, in: frames), fromKey != d,
              let from = displays.first(where: { $0.key == fromKey }) else { return frame }
        return Geometry.carry(frame, from: from.visible, to: to.visible)
    }

    /// Moves `ids` that sit on another display onto display `d`, never in sight: a parked
    /// window's record changes, and a window whose app BaneySpaces hid moves while hidden.
    /// Anything else is on screen already and stays put.
    private func carry(_ ids: [WindowID], to d: DisplayKey) {
        let displays = Windows.displays()
        let frames = Dictionary(displays.map { ($0.key, $0.frame) }, uniquingKeysWith: { a, _ in a })
        guard let to = displays.first(where: { $0.key == d }) else { return }
        func across(_ f: CGRect) -> CGRect? {
            guard let k = Geometry.display(of: f, in: frames), k != d, let from = displays.first(where: { $0.key == k }) else { return nil }
            return Geometry.carry(f, from: from.visible, to: to.visible)
        }
        for id in ids {
            if let f = saved.frames[id] {
                if let moved = across(f) { saved.frames[id] = moved }
            } else if let w = windows[id], let f = w.frame, NSRunningApplication(processIdentifier: w.pid)?.isHidden == true,
                      let moved = across(f) {
                w.place(moved, currentSize: f.size)
            }
        }
    }

    /// An in-flight recovery record goes to disk with every queued snapshot, but a
    /// switch cannot mistake it for a window already moved. Only the owner of the
    /// current generation can commit a move after the write finishes.
    private var staging: [WindowID: CGRect] = [:]
    private var recoverySnapshot: SavedFrames {
        var snapshot = saved
        snapshot.frames.merge(staging) { old, _ in old }
        return snapshot
    }

    private func checkpointParking(_ homes: [WindowID: CGRect], gen: Int, then: @escaping (Bool) -> Void) {
        guard active, gen == generation else { return then(false) }
        let adding = homes.filter { saved.frames[$0.key] == nil }
        guard !adding.isEmpty else { return then(true) }
        staging.merge(adding) { old, _ in old }
        let snapshot = recoverySnapshot
        Spaces.writer.async { [weak self] in
            snapshot.save(to: Spaces.framesURL)
            let durable = SavedFrames.load(from: Spaces.framesURL) == snapshot
            DispatchQueue.main.async {
                guard let self else { return then(false) }
                guard self.active, self.generation == gen else {
                    // The superseded snapshot already reached disk. Replace it with
                    // the latest state, including any newer in-flight recovery record.
                    let current = self.recoverySnapshot
                    Spaces.writer.async { current.save(to: Spaces.framesURL) }
                    return then(false)
                }
                for id in adding.keys { self.staging[id] = nil }
                then(durable)
                if adding.contains(where: { self.saved.frames[$0.key] != $0.value }) { self.persist() }
            }
        }
    }

    /// Saves the parked-window record and state.json. The snapshot is taken here; the disk
    /// writes happen off the main thread so they never delay a switch.
    func persist() {
        let frames = recoverySnapshot
        // state.json is for scripts and checks: the current workspace and where each window lives.
        let state: [String: Any] = [
            "current": model.current,
            // The workspace on each display, by display UUID (one entry with one display).
            "displays": model.shown,
            // The agent workspace (0 when off).
            "agentWorkspace": Self.agentWorkspace ?? 0,
            "parked": saved.frames.keys.sorted(),
            "hiddenApps": saved.hiddenApps.sorted(),
            // Apps the last scan couldn't read, and windows from the saved layout still waiting
            // for theirs: why a window might be missing.
            "unsure": (lastScan?.unsure ?? []).sorted().map { ["pid": $0, "answering": Windows.isResponsive($0)] as [String: Any] },
            "waiting": pendingLayout.keys.sorted(),
            "lastFocused": Dictionary(uniqueKeysWithValues: model.lastFocused.map { (String($0.key), $0.value) }),
            "workspaces": Dictionary(uniqueKeysWithValues: Workspaces.range.map { n in
                (String(n), model.windows(on: n).map { ["id": $0, "app": windows[$0]?.appName ?? ""] as [String: Any] })
            }),
        ]
        let known = model.home.compactMap { id, ws in windows[id].map { SavedLayout.Entry(window: id, pid: $0.pid, workspace: model.isScratch(id) ? Workspaces.scratchpad : ws,
                                                                                                    pinned: model.pinned.contains(id) ? true : nil) } }
        let layout = SavedLayout(current: model.current,
                                 entries: known + pendingLayout.values.filter { model.workspace(of: $0.window) == nil },
                                 lastFocused: model.lastFocused, displays: model.shown)
        Spaces.writer.async {
            frames.save(to: Spaces.framesURL)
            layout.save(to: Spaces.layoutURL)
            if let data = try? JSONSerialization.data(withJSONObject: state, options: [.prettyPrinted, .sortedKeys]) {
                try? data.write(to: Spaces.stateURL, options: .atomic)
            }
        }
    }

    /// Blocks until queued disk writes are done, for quitting.
    func flushWrites() { Spaces.writer.sync {} }

    /// `waitUntil` for a question that asks an app: each look runs off the main thread, one at a time, and `then` runs
    /// on the main thread once it says yes or time is up.
    private func waitOffMain(timeout: TimeInterval, interval: TimeInterval, _ done: @escaping () -> Bool, then: @escaping () -> Void) {
        let deadline = Date().addingTimeInterval(timeout)
        func look() {
            DispatchQueue.main.asyncAfter(deadline: .now() + interval) {
                Spaces.axQueue.async {
                    let yes = done()
                    DispatchQueue.main.async { if yes || Date() > deadline { then() } else { look() } }
                }
            }
        }
        look()
    }

    private func waitUntil(timeout: TimeInterval, interval: TimeInterval, _ done: @escaping () -> Bool, then: @escaping () -> Void) {
        if done() { return then() }
        let deadline = Date().addingTimeInterval(timeout)
        Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { timer in
            guard done() || Date() > deadline else { return }
            timer.invalidate()
            then()
        }
    }
}

final class KeyablePanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

/// How long one switch takes, phase by phase. Appended to timing.log so speed changes are
/// measured on real use, not guessed.
struct SwitchClock {
    enum Phase: String { case snap, scanned, fullscreen, home, alongside, unhidden, concealed, shown, focused, done, parked }
    var target = 0
    /// The workspace being left: a switch to the one you're on (`bench.sh`) moves nothing.
    var from = 0
    var scan = "full"
    private let start = CFAbsoluteTimeGetCurrent()
    private var marks: [(Phase, Double)] = []

    init(target: Int = 0) { self.target = target }

    mutating func mark(_ p: Phase) { marks.append((p, (CFAbsoluteTimeGetCurrent() - start) * 1000)) }

    func log(to url: URL) {
        let parts = marks.map { "\($0.0.rawValue)=\(Int($0.1.rounded()))" }.joined(separator: " ")
        TimingLog.append("\(Int(Date().timeIntervalSince1970)) ws=\(target) from=\(from) scan=\(scan) \(parts)", to: url)
    }
}

/// The last 500 lines of timing.log.
enum TimingLog {
    private static let lock = NSLock()

    static func append(_ line: String, to url: URL) {
        lock.lock(); defer { lock.unlock() }
        var lines = ((try? String(contentsOf: url, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
        lines.append(line)
        try? (lines.suffix(500).joined(separator: "\n") + "\n").write(to: url, atomically: true, encoding: .utf8)
    }
}

/// How long something took to appear, from the moment it was asked for until AppKit has drawn it and returned to the run
/// loop. In timing.log as `open launcher=12`, so speed is measured on real use, not guessed.
struct OpenClock {
    private let what: String
    private let start = CFAbsoluteTimeGetCurrent()

    init(_ what: String) { self.what = what }

    /// Call when it's on screen. The file write happens off the main thread, so this adds nothing to the next open.
    func shown() {
        DispatchQueue.main.async { [what, start] in
            let ms = Int(((CFAbsoluteTimeGetCurrent() - start) * 1000).rounded())
            let url = Spaces.folder.appendingPathComponent("timing.log")
            DispatchQueue.global(qos: .utility).async {
                TimingLog.append("\(Int(Date().timeIntervalSince1970)) open \(what)=\(ms)", to: url)
            }
        }
    }
}

