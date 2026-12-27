import AppKit
import ApplicationServices
import BaneySpacesCore

// Private but stable since macOS 10.x: the WindowServer number behind an Accessibility window.
// Every window manager on the Mac relies on it; there is no public way to match the two.
@_silgen_name("_AXUIElementGetWindow")
private func _AXUIElementGetWindow(_ element: AXUIElement, _ id: UnsafeMutablePointer<CGWindowID>) -> AXError
// Private but stable, as above: which macOS desktops a window is on, and the desktop each
// display is showing. yabai and AltTab rely on the same calls.
@_silgen_name("CGSMainConnectionID")
private func CGSMainConnectionID() -> Int32
@_silgen_name("CGSCopySpacesForWindows")
private func CGSCopySpacesForWindows(_ cid: Int32, _ mask: Int32, _ windows: CFArray) -> Unmanaged<CFArray>?
@_silgen_name("CGSCopyManagedDisplaySpaces")
private func CGSCopyManagedDisplaySpaces(_ cid: Int32) -> CFArray

/// One real window, reached through Accessibility.
struct Window {
    let id: WindowID
    let element: AXUIElement
    let pid: pid_t
    let appName: String
    /// A modal or reclassified panel keeps its workspace, but is never a tile.
    /// Nil means this scan could not read the standard window's modal flag.
    var temporaryForTiling: Bool? = nil

    var frame: CGRect? {
        guard Windows.isResponsive(pid), let p: CGPoint = element.value(kAXPositionAttribute, .cgPoint),
              let s: CGSize = element.value(kAXSizeAttribute, .cgSize) else { return nil }
        return CGRect(origin: p, size: s)
    }

    var isMinimized: Bool { Windows.isResponsive(pid) && element.bool(kAXMinimizedAttribute) }
    var title: String { Windows.isResponsive(pid) ? element.string(kAXTitleAttribute) ?? "" : "" }
    var isFullScreen: Bool { Windows.isResponsive(pid) && element.bool("AXFullScreen") }

    /// Writes off the main thread ask this whether they may still go (`WriteGate`): a switch shuts it, and any write on
    /// the main thread ends what was under way.
    static let gate = WriteGate()
    private static func cutGate() { if Thread.isMainThread { gate.cut() } }

    func setOrigin(_ p: CGPoint, file: String = #fileID, line: Int = #line) {
        guard Windows.isResponsive(pid) else { return }
        Window.cutGate()
        DragFrameTrace.write(id, .origin, origin: p, size: nil, file: file, line: line)
        withoutAnimation { element.set(kAXPositionAttribute, p, .cgPoint) }
    }
    func setSize(_ s: CGSize, file: String = #fileID, line: Int = #line) {
        guard Windows.isResponsive(pid) else { return }
        Window.cutGate()
        DragFrameTrace.write(id, .size, origin: nil, size: s, file: file, line: line)
        withoutAnimation { element.set(kAXSizeAttribute, s, .cgSize) }
    }
    /// Moves a window back to `r`. A parked window kept its size, so usually one move is all it
    /// takes; resizing makes apps lay out again, which is slow and can flicker.
    func place(_ r: CGRect, currentSize: CGSize, file: String = #fileID, line: Int = #line) {
        if currentSize == r.size { setOrigin(r.origin, file: file, line: line) } else { setFrame(r, file: file, line: line) }
    }

    func setFrame(_ r: CGRect, file: String = #fileID, line: Int = #line) {
        guard Windows.isResponsive(pid) else { return }
        Window.cutGate()
        DragFrameTrace.write(id, .frame, origin: r.origin, size: r.size, file: file, line: line)
        // Size, move, size again: a window that would cross a screen edge gets clamped otherwise.
        withoutAnimation {
            element.set(kAXSizeAttribute, r.size, .cgSize)
            element.set(kAXPositionAttribute, r.origin, .cgPoint)
            element.set(kAXSizeAttribute, r.size, .cgSize)
        }
    }

    /// `place` off the main thread, stopped between two messages once `go` says no. True when all of it was sent. The
    /// messages come in the order that never shows the window clamped by `display`'s edge on its way (`FrameSteps`).
    func place(_ r: CGRect, from: CGRect, display: CGRect?, while go: () -> Bool, file: String = #fileID, line: Int = #line) -> Bool {
        guard Windows.isResponsive(pid), go() else { return false }
        DragFrameTrace.write(id, .frame, origin: r.origin, size: r.size, file: file, line: line)
        AXUIElementSetMessagingTimeout(element, 0.25)
        var whole = true
        func step(_ send: () -> AXError) {
            guard whole, go() else { whole = false; return }
            let err = send()
            if err == .cannotComplete || err == .invalidUIElement || err == .apiDisabled { whole = false }
        }
        withoutAnimation {
            for s in FrameSteps.order(from: from, to: r, display: display) {
                switch s {
                case .size: step { element.set(kAXSizeAttribute, r.size, .cgSize) }
                case .position: step { element.set(kAXPositionAttribute, r.origin, .cgPoint) }
                }
            }
        }
        if whole { Windows.AXCall().markResponsive(pid) }
        return whole
    }

    /// While an app has AXEnhancedUserInterface on, AppKit animates every move made through
    /// Accessibility: a parked window slid across the screen to the corner for a fifth of a
    /// second (Ghostty, measured: 20 positions; with it off, one). Chromium browsers turn it on,
    /// and assistive tools can turn it on for every app. Held off per app across consecutive
    /// moves and restored off-main after a short idle delay so post-resize stalls never block
    /// tiling or the main thread.
    private func withoutAnimation(_ move: () -> Void) {
        EnhancedUI.hold(pid, move)
    }

    func unminimize() {
        AXUIElementSetAttributeValue(element, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
    }

    func exitFullScreen() {
        AXUIElementSetAttributeValue(element, "AXFullScreen" as CFString, kCFBooleanFalse)
    }

    func pressFullScreenButton() {
        guard let button: AXUIElement = element.value(kAXFullScreenButtonAttribute) else { return }
        AXUIElementPerformAction(button, kAXPressAction as CFString)
    }

    /// Raises the window and brings its app forward; whether the raise took. An app busy coming
    /// back from hiding can stall each call, so the calls wait briefly and stop at the first
    /// timeout. Other errors (a window that can't be made main) don't stop the raise.
    @discardableResult
    func focus() -> Bool {
        defer { NSRunningApplication(processIdentifier: pid)?.activate() }
        AXUIElementSetMessagingTimeout(element, 0.1)
        defer { AXUIElementSetMessagingTimeout(element, 0.25) }
        let main = AXUIElementSetAttributeValue(element, kAXMainAttribute as CFString, kCFBooleanTrue)
        guard main != .cannotComplete else { return false }
        let raise = AXUIElementPerformAction(element, kAXRaiseAction as CFString)
        guard raise != .cannotComplete else { return false }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.1)
        _ = AXUIElementSetAttributeValue(app, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
        return raise == .success
    }
}

/// Regular apps and their window hosts, kept current by launch and quit notifications instead of
/// asking macOS about every app on every switch (about 12 ms each time).
enum RunningApps {
    private static var cached: Set<pid_t>?
    private static var observing = false

    /// Forget the cached list; the next read asks macOS again. Apps can turn into regular apps
    /// after launch (menu bar apps that open a window), which no notification announces.
    static func invalidate() { cached = nil }

    static var regular: Set<pid_t> {
        if !observing {
            observing = true
            let center = NSWorkspace.shared.notificationCenter
            for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
                center.addObserver(forName: name, object: nil, queue: .main) { _ in cached = nil }
            }
        }
        if let cached { return cached }
        let me = getpid()
        let set = Set(NSWorkspace.shared.runningApplications
            .filter { app in
                let policy = app.activationPolicy
                return app.processIdentifier != me && !app.isTerminated &&
                    ScanApps.includes(regular: policy == .regular, accessory: policy == .accessory, bundleID: app.bundleIdentifier)
            }
            .map(\.processIdentifier))
        cached = set
        return set
    }

    /// The workspaces each running app has windows on, by bundle path. `pids` gives a workspace's windows' apps. Paths come
    /// from the last read of every app; only an app launched since then is asked. Main thread.
    static func workspacesByPath(_ pids: (Int) -> [pid_t]) -> [String: [Int]] {
        var out: [String: [Int]] = [:]
        for n in Workspaces.range {
            for pid in pids(n) {
                guard let path = prepared?.facts[pid]?.path ?? NSRunningApplication(processIdentifier: pid)?.bundleURL?.path else { continue }
                if out[path]?.contains(n) != true { out[path, default: []].append(n) }
            }
        }
        return out
    }

    /// Each running app's pid by bundle path (the first copy's), as the last read of every app found them, whatever its age:
    /// the launcher draws from it and reads again off the main thread (`prepare`), since walking every running app costs
    /// it 7 to 25 ms. Empty before the first read. Main thread.
    static var byPath: [String: pid_t] { prepared?.byPath ?? [:] }

    /// Which of `pids` are hidden (⌘H). Main thread.
    static func hidden(among pids: Set<pid_t>) -> Set<pid_t> {
        let facts = facts()
        return pids.filter { (facts[$0]?.hidden ?? (NSRunningApplication(processIdentifier: $0)?.isHidden == true)) }
    }

    /// Every running app as the Background tile reads it (`BackgroundApps.list`). `untracked` is asked only for a
    /// regular app with no window in `tracked`: whether it shows a window Polycarp doesn't track. Main thread.
    static func forBackground(tracked: Set<pid_t>, untracked: (pid_t) -> Bool) -> [BackgroundApps.Running] {
        facts().values.map { f in
            BackgroundApps.Running(pid: f.pid, name: f.name, bundleID: f.bundleID, isRegular: f.regular,
                                   isTerminated: f.terminated, isHidden: f.hidden, launchedAt: f.launchedAt,
                                   hasUntrackedWindow: f.regular && !tracked.contains(f.pid) && untracked(f.pid))
        }
    }

    /// What a background-apps read (the launcher's "Running, no window") takes of one running app.
    struct Facts {
        let pid: pid_t
        let regular: Bool
        let terminated: Bool
        let hidden: Bool
        let name: String
        let bundleID: String?
        let launchedAt: Date?
        let path: String?
    }

    private struct Read {
        var facts: [pid_t: Facts] = [:]
        var byPath: [String: pid_t] = [:]
    }

    /// Reading those for every running app (about 130) costs 25 to 30 ms: each `NSRunningApplication` fetches its
    /// state on first read, and name and launch date on every read. A read is used for `freshFor` seconds, and never
    /// after an app launched, quit, hid or unhid.
    static let freshFor: TimeInterval = 0.5
    private static var prepared: (facts: [pid_t: Facts], byPath: [String: pid_t], at: TimeInterval, seed: Int)?
    /// Bumped by every launch, quit, hide and unhide: a read from before one is stale.
    private static var seed = 0
    private static var watchingFacts = false
    private static var preparing = false
    /// What runs once the read off the main thread lands.
    private static var waiting: [() -> Void] = []
    private static let factsQueue = DispatchQueue(label: "com.baney.polycarp.running-apps", qos: .userInteractive)

    /// Reads the facts off the main thread, then runs `then` on the main thread with the read at hand, so
    /// `facts()` answers without reading. The launcher asks for its "Running, no window" rows this way: the open
    /// draws first and the rows join a moment later, instead of every open waiting 25 to 30 ms on main. A fresh
    /// read already at hand still answers on the next main loop turn, never inside the caller. Main thread.
    static func prepare(then: @escaping () -> Void) {
        watchFacts()
        if factsPrepared { DispatchQueue.main.async(execute: then); return }
        waiting.append(then)
        guard !preparing else { return }
        preparing = true
        prepareNow(tries: 3)
    }

    /// An app that launched, quit, hid or unhid meanwhile makes the read stale: read again here, so `facts()` doesn't on
    /// main. A third stale read is taken as it is; its age is what it would be had nothing been said.
    private static func prepareNow(tries: Int) {
        let started = seed
        factsQueue.async {
            let read = readFacts()
            DispatchQueue.main.async {
                if seed != started, tries > 1 { return prepareNow(tries: tries - 1) }
                preparing = false
                prepared = (read.facts, read.byPath, ProcessInfo.processInfo.systemUptime, seed)
                let run = waiting
                waiting = []
                for w in run { w() }
            }
        }
    }

    /// Whether `facts()` would answer without reading.
    static var factsPrepared: Bool {
        guard let p = prepared else { return false }
        return p.seed == seed && ProcessInfo.processInfo.systemUptime - p.at < freshFor
    }

    /// The fresh read if there is one, else a read now. Main thread.
    static func facts() -> [pid_t: Facts] {
        watchFacts()
        let now = ProcessInfo.processInfo.systemUptime
        if let p = prepared, p.seed == seed, now - p.at < freshFor { return p.facts }
        let read = readFacts()
        prepared = (read.facts, read.byPath, now, seed)
        return read.facts
    }

    /// NSRunningApplication's properties are safe to read from any thread (AppKit returns them atomically).
    private static func readFacts() -> Read {
        var out = Read()
        for a in NSWorkspace.shared.runningApplications {
            let pid = a.processIdentifier, path = a.bundleURL?.path
            out.facts[pid] = Facts(pid: pid, regular: a.activationPolicy == .regular, terminated: a.isTerminated,
                                   hidden: a.isHidden, name: a.localizedName ?? a.bundleIdentifier ?? "App",
                                   bundleID: a.bundleIdentifier, launchedAt: a.launchDate, path: path)
            if let path, out.byPath[path] == nil { out.byPath[path] = pid }
        }
        return out
    }

    private static func watchFacts() {
        guard !watchingFacts else { return }
        watchingFacts = true
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification,
                     NSWorkspace.didHideApplicationNotification, NSWorkspace.didUnhideApplicationNotification] {
            center.addObserver(forName: name, object: nil, queue: .main) { _ in seed += 1 }
        }
    }
}

enum Windows {
    /// Apps that stopped answering Accessibility, and when to ask them again (`AXBench`): one hung app costs a full
    /// timeout per call, so skipping it keeps every switch quick.
    private static var bench = AXBench()
    private static var detailReads = AXDetailReads()
    private static let unresponsiveLock = NSLock()

    static func isResponsive(_ pid: pid_t) -> Bool {
        unresponsiveLock.lock(); defer { unresponsiveLock.unlock() }
        let now = Date()
        return !bench.isBenched(pid, now: now)
    }

    static func canList(_ pid: pid_t) -> Bool {
        unresponsiveLock.lock(); defer { unresponsiveLock.unlock() }
        return bench.canList(pid, now: Date())
    }

    /// A background scan carries its claim through the AX call, with no lock
    /// held while waiting on another process. Other AX calls have no claim.
    struct AXCall {
        private var request: UInt64?
        init() {}
        init?(listing pid: pid_t) {
            unresponsiveLock.lock(); defer { unresponsiveLock.unlock() }
            guard let ticket = bench.beginList(pid, now: Date()) else { return nil }
            request = ticket
        }

        func markUnresponsive(_ pid: pid_t, call: String, error: AXError) {
            let app = NSRunningApplication(processIdentifier: pid)
            let age = app?.launchDate.map { -$0.timeIntervalSinceNow }
            unresponsiveLock.lock()
            let now = Date()
            let already = bench.isBenched(pid, now: now)
            let delay = bench.missed(pid, age: age, now: now,
                                     windowListTimeout: call == kAXWindowsAttribute && error == .cannotComplete, request: request)
            unresponsiveLock.unlock()
            if let delay, !already || request != nil {
                Trace.log(AXBench.missLine(app: app?.localizedName ?? "app", pid: pid, call: call, error: error.rawValue, delay: delay))
            }
        }

        @discardableResult
        func markResponsive(_ pid: pid_t) -> Bool {
            unresponsiveLock.lock(); defer { unresponsiveLock.unlock() }
            return bench.answered(pid, request: request)
        }
    }

    static func activated(_ pid: pid_t) -> Bool {
        unresponsiveLock.lock(); defer { unresponsiveLock.unlock() }
        return bench.activated(pid)
    }

    /// Forgets the apps that quit, so the bench doesn't grow with every pid a session saw.
    static func keepBench(_ alive: Set<pid_t>) {
        unresponsiveLock.lock(); defer { unresponsiveLock.unlock() }
        bench.keep(alive)
        detailReads.keep(alive)
        EnhancedUI.keep(alive)
    }

    /// Every app asked again on the next scan (the Mac woke).
    static func clearBench() {
        unresponsiveLock.lock(); defer { unresponsiveLock.unlock() }
        bench.clear()
        detailReads.clear()
    }

    /// Seconds until the first benched app may be asked again, for the retry timer.
    static func retryDelay(waiting: Set<pid_t>) -> TimeInterval {
        unresponsiveLock.lock(); defer { unresponsiveLock.unlock() }
        return bench.retryDelay(now: Date(), waiting: waiting)
    }

    /// One app's answer to a scan. `answered` is false when it didn't list its windows (timed out, refused, or skipped
    /// because it is benched); `partial` when it gave an element whose number couldn't be read: only an app that
    /// answered in full can say a window it didn't list is closed.
    struct Answer {
        var windows: [Window] = []
        var listed: Set<WindowID> = []
        var partial = false
        var notWindows: Set<WindowID> = []
        var asking: [WaitingWindow.Seen] = []
        var details: [WindowID: WindowDetails] = [:]
        /// Resizability and full-screen flag read during the scan so tiling doesn't need a second round-trip per new window.
        var tiling: [WindowID: (resizable: Bool, fullScreen: Bool)] = [:]
        var answered = false
    }

    /// Every standard window of the apps in `apps` (regular apps, never Polycarp itself), each app asked in parallel.
    /// Dialogs, panels, popovers and windows on other macOS desktops are left alone. Safe off the main thread, and only
    /// ever called there except at launch and quit (`Spaces.refreshNow`): an app that doesn't answer costs its 0.25 s
    /// timeout, and the main thread must never wait on another app (2026-11-21).
    /// `listed` is every window number the app gave, of any kind. `notWindows` are listed elements whose subrole was
    /// read and isn't a standard window's (sheets, panels). One whose subrole couldn't be read is neither: it stays
    /// unplaced, so `UnplacedWindows` looks at it again. `asking` are the listed elements that wait on you
    /// (`WaitingWindow.asks`: a dialog, an alert, anything modal). `details` holds each standard window's title and
    /// minimized state, so the dock and the launcher never ask for them on the main thread.
    static func all(asking apps: Set<pid_t>) -> [pid_t: Answer] {
        let named = apps.compactMap { pid -> (pid_t, String)? in
            guard canList(pid), let app = NSRunningApplication(processIdentifier: pid) else { return nil }
            return (pid, app.localizedName ?? "App")
        }
        var out = Dictionary(uniqueKeysWithValues: apps.map { ($0, Answer()) })
        let lock = NSLock()
        DispatchQueue.concurrentPerform(iterations: named.count) { i in
            let (pid, name) = named[i]
            let ax = AXUIElementCreateApplication(pid)
            // A hung app must not hold up the scan for long.
            AXUIElementSetMessagingTimeout(ax, 0.25)
            var raw: CFTypeRef?
            guard let attempt = AXCall(listing: pid) else { return }
            let error = AXUIElementCopyAttributeValue(ax, kAXWindowsAttribute as CFString, &raw)
            let listed = error == .success ? raw as? [AXUIElement] : nil
            // Any failure, not just a timeout, counts: otherwise an app that answers with an error
            // would be retried at full speed forever instead of backing off.
            guard let elements = listed else {
                attempt.markUnresponsive(pid, call: kAXWindowsAttribute, error: error)
                return
            }
            guard attempt.markResponsive(pid) else { return }
            var a = Answer()
            a.answered = true
            let ids = elements.map(\.windowID)
            var asks: [WaitingWindow.Seen] = []
            var truncated = false
            let scanAttrs = [kAXSubroleAttribute, kAXModalAttribute, kAXTitleAttribute, kAXMinimizedAttribute, "AXFullScreen"] as CFArray
            for (el, id) in zip(elements, ids) {
                guard isResponsive(pid) else { truncated = true; break }
                AXUIElementSetMessagingTimeout(el, 0.25)
                guard let id else { continue }
                let (subrole, modal, title, minimized, fullScreen) = el.scanAttributes(scanAttrs)
                guard let subrole else { continue }
                if subrole == kAXStandardWindowSubrole as String {
                    a.windows.append(Window(id: id, element: el, pid: pid, appName: name, temporaryForTiling: modal))
                    a.details[id] = WindowDetails(title: title, minimized: minimized)
                    if modal == true {
                        asks.append(.init(id: id, pid: pid, subrole: subrole, modal: true))
                        continue
                    }
                    var settable = DarwinBoolean(false)
                    if AXUIElementIsAttributeSettable(el, kAXSizeAttribute as CFString, &settable) == .success {
                        a.tiling[id] = (resizable: settable.boolValue, fullScreen: fullScreen)
                    }
                    continue
                }
                a.notWindows.insert(id)
                if WaitingWindow.asks(subrole: subrole, modal: modal) { asks.append(.init(id: id, pid: pid, subrole: subrole, modal: modal)) }
            }
            a.asking = asks
            a.listed = Set(ids.compactMap { $0 })
            let incomplete = truncated || !isResponsive(pid)
            if incomplete { a.answered = false }
            a.partial = incomplete || ids.contains(nil)
            lock.lock()
            out[pid] = a
            lock.unlock()
        }
        return out
    }

    /// Titles and minimized state of `windows`, read again (titles change with every tab). Off the main thread only;
    /// an app that is benched or doesn't answer keeps what it had.
    static func details(of windows: [Window]) -> [WindowID: WindowDetails] {
        let byApp = Dictionary(grouping: windows, by: \.pid).map(\.value)
        var out: [WindowID: WindowDetails] = [:]
        let lock = NSLock()
        DispatchQueue.concurrentPerform(iterations: byApp.count) { i in
            let pid = byApp[i][0].pid
            unresponsiveLock.lock()
            let start = detailReads.begin(pid, now: Date())
            unresponsiveLock.unlock()
            guard start else { return }
            // These reads are optional. Neither a slow title nor a late answer can change
            // whether the app is allowed to place windows. Keep the previous pair on timeout.
            var mine: [WindowID: WindowDetails] = [:]
            var timedOut = false
            for w in byApp[i] {
                guard isResponsive(pid) else { break }
                AXUIElementSetMessagingTimeout(w.element, 0.25)
                var title: CFTypeRef?, minimized: CFTypeRef?
                let first = AXUIElementCopyAttributeValue(w.element, kAXTitleAttribute as CFString, &title)
                if first == .cannotComplete { timedOut = true; break }
                guard first == .success else { continue }
                let second = AXUIElementCopyAttributeValue(w.element, kAXMinimizedAttribute as CFString, &minimized)
                if second == .cannotComplete { timedOut = true; break }
                guard second == .success || second == .attributeUnsupported || second == .noValue else { continue }
                mine[w.id] = WindowDetails(title: title as? String ?? "", minimized: minimized as? Bool ?? false)
            }
            unresponsiveLock.lock()
            detailReads.end(pid, timedOut: timedOut, now: Date())
            unresponsiveLock.unlock()
            lock.lock(); out.merge(mine) { a, _ in a }; lock.unlock()
        }
        return out
    }

    /// What `Spaces` needs to know about one app when it comes forward or moves focus between its windows, asked in one
    /// go off the main thread: its focused window (number, frame, full screen), whether each of `windows` is
    /// minimized, and the window numbers it lists (all kinds, and standard ones). `listed` is nil when it didn't answer.
    struct FocusLook {
        var focused: WindowID?
        var frame: CGRect?
        var fullScreen = false
        var minimized: [WindowID: Bool] = [:]
        var listed: Set<WindowID>?
        var standard: Set<WindowID> = []
    }

    static func look(at pid: pid_t, windows: [Window]) -> FocusLook {
        var look = FocusLook()
        guard isResponsive(pid) else { return look }
        let ax = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(ax, 0.25)
        if let el: AXUIElement = ax.value(kAXFocusedWindowAttribute) {
            AXUIElementSetMessagingTimeout(el, 0.25)
            look.focused = el.windowID
            if let p: CGPoint = el.value(kAXPositionAttribute, .cgPoint), let size: CGSize = el.value(kAXSizeAttribute, .cgSize) {
                look.frame = CGRect(origin: p, size: size)
            }
            look.fullScreen = el.bool("AXFullScreen")
        }
        for w in windows where w.pid == pid && isResponsive(pid) {
            AXUIElementSetMessagingTimeout(w.element, 0.25)
            look.minimized[w.id] = w.element.bool(kAXMinimizedAttribute)
        }
        if let elements: [AXUIElement] = ax.value(kAXWindowsAttribute) {
            look.listed = Set(elements.compactMap(\.windowID))
            look.standard = Set(elements.compactMap { el in
                el.string(kAXSubroleAttribute) == kAXStandardWindowSubrole as String ? el.windowID : nil
            })
        }
        return look
    }

    /// The app in front's frontmost window among `windows`, from the window server's stacking order, which answers
    /// without asking the app: an app's focused window is its frontmost one. `preferring` wins over the rest when
    /// both are listed (windows not parked at the hiding spot). For the main thread.
    static func front(in windows: [WindowID: Window], preferring keep: (WindowID) -> Bool = { _ in true }) -> Window? {
        guard let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier else { return nil }
        let id = onScreenStack().front(pid: pid, owner: { windows[$0]?.pid }, preferring: keep)
        return id.flatMap { windows[$0] }
    }

    /// The ones of `windows` on screen, front to back, from the window server, which answers without asking any app.
    static func stacking(of windows: [WindowID: Window]) -> [Window] {
        onScreenStack().compactMap { windows[$0] }
    }

    private static func onScreenStack() -> WindowStack {
        WindowStack(CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID))
    }

    static func alive() -> Set<WindowID> { snapshot(apps: RunningApps.regular).alive }

    /// Every window number, plus the ordinary app windows (layer 0) among them. When the layer-0
    /// set hasn't changed since the last look, no window was opened or closed, and the full
    /// Accessibility scan can be skipped.
    /// `offscreen` holds the app windows the window server isn't drawing (a hidden app's,
    /// minimized ones, ones on another macOS desktop, and ones the app closed but kept), by owner;
    /// `onScreen` the rest.
    /// `outsiders` are the apps outside `apps` (Polycarp aside) drawing an app-level window on screen: one may have turned
    /// regular since `apps` was read (`ScanApps.listStale`).
    static func snapshot(apps: Set<pid_t>) -> Snapshot {
        let info = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as NSArray? ?? []
        var alive = Set<WindowID>(), appWindows = Set<WindowID>(), owners = Set<pid_t>(), offscreen: [WindowID: pid_t] = [:], onScreen: [WindowID: pid_t] = [:]
        var outsiders = Set<pid_t>()
        var bounds: [WindowID: CGRect] = [:]
        let me = getpid()
        for row in info {
            guard let w = row as? NSDictionary,
                  let id = (w.object(forKey: kCGWindowNumber) as? NSNumber)?.uint32Value else { continue }
            alive.insert(id)
            guard (w.object(forKey: kCGWindowLayer) as? NSNumber)?.intValue == 0,
                  let pid = (w.object(forKey: kCGWindowOwnerPID) as? NSNumber)?.int32Value else { continue }
            let shown = (w.object(forKey: kCGWindowIsOnscreen) as? NSNumber)?.boolValue == true
            guard apps.contains(pid) else {
                if shown, pid != me { outsiders.insert(pid) }
                continue
            }
            appWindows.insert(id)
            owners.insert(pid)
            if let b = (w.object(forKey: kCGWindowBounds) as? NSDictionary).flatMap({ CGRect(dictionaryRepresentation: $0) }) {
                bounds[id] = b
            }
            if !shown { offscreen[id] = pid } else { onScreen[id] = pid }
        }
        return (alive, appWindows, owners, offscreen, onScreen, outsiders, bounds)
    }

    typealias Snapshot = (alive: Set<WindowID>, appWindows: Set<WindowID>, owners: Set<pid_t>, offscreen: [WindowID: pid_t],
                          onScreen: [WindowID: pid_t], outsiders: Set<pid_t>, bounds: [WindowID: CGRect])

    /// Whether a window is on no macOS desktop at all, or on one a display is showing. A window
    /// the app closed but kept (Ghostty keeps every one; so does Music), or a tab behind
    /// another tab, is one of these and off screen. A window on another desktop, or in full
    /// screen on its own, is neither: Accessibility just can't see it from here.
    static func onNoOtherDesktop(_ id: WindowID) -> Bool {
        let cid = CGSMainConnectionID()
        guard let raw = CGSCopySpacesForWindows(cid, 0x7, [id] as CFArray)?.takeRetainedValue() as? [NSNumber] else { return false }
        let spaces = Set(raw.map(\.intValue))
        if spaces.isEmpty { return true }
        guard let displays = CGSCopyManagedDisplaySpaces(cid) as? [[String: Any]] else { return false }
        let shown = Set(displays.compactMap { ($0["Current Space"] as? [String: Any])?["ManagedSpaceID"] as? Int })
        return !shown.isEmpty && spaces.isSubset(of: shown)
    }

    /// The app that receives keystrokes. Accessibility's system-wide answer often fails or goes
    /// stale, so it is only the fallback.
    static func focusedPid() -> pid_t? {
        if let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier { return pid }
        var raw: CFTypeRef?
        guard AXUIElementCopyAttributeValue(AXUIElementCreateSystemWide(), kAXFocusedApplicationAttribute as CFString, &raw) == .success,
              let raw, CFGetTypeID(raw) == AXUIElementGetTypeID() else { return nil }
        let app = raw as! AXUIElement
        var pid: pid_t = 0
        return AXUIElementGetPid(app, &pid) == .success && pid > 0 ? pid : nil
    }

    /// Brings an app to the front through Accessibility, which works even when macOS would
    /// refuse a plain activation request from a background app.
    static func makeFrontmost(_ pid: pid_t) {
        AXUIElementSetAttributeValue(AXUIElementCreateApplication(pid), kAXFrontmostAttribute as CFString, kCFBooleanTrue)
        NSRunningApplication(processIdentifier: pid)?.activate()
    }

    /// Whether the app still lists this window among its open ones. Some apps hide a window on
    /// ⌘W instead of closing it, so the window server alone can't tell.
    /// The app's standard windows that Accessibility lists, by number: what a new window looks
    /// like to BaneySpaces. The window server also lists every app's invisible helper windows
    /// (Ghostty has 14), which come and go on their own.
    static func standardIDs(of pid: pid_t) -> Set<WindowID> {
        guard isResponsive(pid) else { return [] }
        let ax = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(ax, 0.1)
        var raw: CFTypeRef?
        guard AXUIElementCopyAttributeValue(ax, kAXWindowsAttribute as CFString, &raw) == .success,
              let listed = raw as? [AXUIElement] else { return [] }
        var out = Set<WindowID>()
        for el in listed {
            AXUIElementSetMessagingTimeout(el, 0.1)
            var sub: CFTypeRef?
            let err = AXUIElementCopyAttributeValue(el, kAXSubroleAttribute as CFString, &sub)
            if err == .cannotComplete || err == .apiDisabled { break }
            if err == .success, (sub as? String) == kAXStandardWindowSubrole as String, let id = el.windowID {
                out.insert(id)
            }
        }
        return out
    }

    /// Every window number the app lists, of any kind; nil when it doesn't answer in full.
    static func listedIDs(of pid: pid_t) -> Set<WindowID>? {
        guard isResponsive(pid) else { return nil }
        let ax = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(ax, 0.25)
        guard let listed: [AXUIElement] = ax.value(kAXWindowsAttribute) else { return nil }
        let ids = listed.map(\.windowID)
        return ids.contains(nil) ? nil : Set(ids.compactMap { $0 })
    }

    static func lists(_ id: WindowID, pid: pid_t) -> Bool {
        let ax = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(ax, 0.25)
        let listed: [AXUIElement] = ax.value(kAXWindowsAttribute) ?? []
        return listed.contains { $0.windowID == id }
    }

    /// Each window's owner and frame from the window server, which answers even when the app
    /// doesn't. Frames are in Accessibility coordinates (top-left origin).
    static func serverWindows() -> [WindowID: (pid: pid_t, bounds: CGRect?)] {
        let info = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] ?? []
        var result: [WindowID: (pid: pid_t, bounds: CGRect?)] = [:]
        for w in info {
            guard let id = (w[kCGWindowNumber as String] as? NSNumber)?.uint32Value,
                  let pid = (w[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value else { continue }
            let bounds = (w[kCGWindowBounds as String] as? NSDictionary).flatMap { CGRect(dictionaryRepresentation: $0) }
            result[id] = (pid, bounds)
        }
        return result
    }

    /// Read the numbers without bridging every field of every window into Swift.
    static func onScreenIDs() -> Set<WindowID> { visibleIDs() ?? [] }

    private static func visibleIDs() -> Set<WindowID>? {
        guard let info = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as NSArray? else { return nil }
        return Set(info.compactMap { row in
            ((row as? NSDictionary)?.object(forKey: kCGWindowNumber) as? NSNumber)?.uint32Value
        })
    }

    /// Whether the window in front is in full screen, on its own macOS Space.
    static func frontIsFullScreen() -> Bool {
        guard let pid = focusedPid() else { return false }
        let ax = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(ax, 0.25)
        guard let el: AXUIElement = ax.value(kAXFocusedWindowAttribute) else { return false }
        return el.bool("AXFullScreen")
    }

    /// The frames a full-screen window can have, in Accessibility coordinates: the whole screen,
    /// and on a display with a camera notch, the screen below it (where macOS puts full screen
    /// by default).
    static func fullScreenFrames() -> [CGRect] {
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        return NSScreen.screens.flatMap { screen -> [CGRect] in
            let f = Geometry.toAX(screen.frame, primaryHeight: primaryHeight)
            let top = screen.safeAreaInsets.top
            return top > 0 ? [f, CGRect(x: f.minX, y: f.minY + top, width: f.width, height: f.height - top)] : [f]
        }
    }

    /// Whether the windows in front of `id` hide every usable part of the screens within `path`
    /// (the box from where a window is to where it goes), so it can move there unseen. Windows
    /// in `moving`, and those of apps in `leaving` (being hidden), don't count: they're on their
    /// way out too.
    static func isCovered(_ id: WindowID, ignoring moving: Set<WindowID>, apps leaving: Set<pid_t>, path: CGRect) -> Bool {
        let above = CGWindowListCopyWindowInfo([.optionOnScreenAboveWindow], id) as? [[String: Any]] ?? []
        let rects = above.compactMap { w -> CGRect? in
            guard (w[kCGWindowLayer as String] as? NSNumber)?.intValue == 0,
                  ((w[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1) >= 1,
                  let n = (w[kCGWindowNumber as String] as? NSNumber)?.uint32Value, !moving.contains(n),
                  !leaving.contains((w[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value ?? -1) else { return nil }
            return (w[kCGWindowBounds as String] as? NSDictionary).flatMap { CGRect(dictionaryRepresentation: $0) }
        }
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        // A maximized window can stop a point or two short of the menu bar; motion there is invisible.
        return NSScreen.screens.allSatisfy { screen in
            let area = Geometry.toAX(screen.visibleFrame, primaryHeight: primaryHeight).insetBy(dx: 2, dy: 2).intersection(path)
            return area.isNull || Geometry.covers(rects, area: area)
        }
    }

    /// Apps with a window on screen now that a person can see (not one parked in the corner).
    static func pidsInSight(screens: [CGRect]) -> Set<pid_t> {
        let shown = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        return Set(shown.compactMap { w -> pid_t? in
            guard (w[kCGWindowLayer as String] as? NSNumber)?.intValue == 0,
                  let b = (w[kCGWindowBounds as String] as? NSDictionary).flatMap({ CGRect(dictionaryRepresentation: $0) }),
                  b.width > 50, b.height > 50, !Geometry.isStranded(b, screens: screens) else { return nil }
            return (w[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value
        })
    }

    /// Whether the window server shows none of these windows on screen (their app hid).
    static func allOffscreen(_ ids: Set<WindowID>) -> Bool {
        guard !ids.isEmpty else { return true }
        // A missing or partial description cannot prove the window was hidden.
        // In that case check membership against the complete on-screen ID list.
        return ScanCheck.allOffscreen(ids, sampled: WindowMoves.places(of: ids).mapValues(\.onScreen),
                                     fallback: visibleIDs())
    }

    /// Every display, the main one first: its UUID, and its whole and usable (no menu bar, no
    /// Dock) areas in Accessibility coordinates.
    static func displays() -> [(key: DisplayKey, frame: CGRect, visible: CGRect)] {
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        return NSScreen.screens.compactMap { s in
            guard let key = key(of: s) else { return nil }
            return (key, Geometry.toAX(s.frame, primaryHeight: primaryHeight), Geometry.toAX(s.visibleFrame, primaryHeight: primaryHeight))
        }
    }

    /// A screen's display UUID.
    static func key(of s: NSScreen) -> DisplayKey? {
        guard let n = s.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
              let uuid = CGDisplayCreateUUIDFromDisplayID(n.uint32Value)?.takeRetainedValue() else { return nil }
        return CFUUIDCreateString(nil, uuid) as String?
    }

    /// The screen for a display UUID from `displays()`.
    static func screen(for key: DisplayKey) -> NSScreen? {
        NSScreen.screens.first { Self.key(of: $0) == key }
    }

    /// Screen frames in Accessibility coordinates.
    static func screens() -> [CGRect] {
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        return NSScreen.screens.map { Geometry.toAX($0.frame, primaryHeight: primaryHeight) }
    }

    /// The usable area (no menu bar, no Dock) of the screen a frame is mostly on.
    static func visibleArea(near frame: CGRect) -> CGRect {
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        let areas = NSScreen.screens.map { (Geometry.toAX($0.frame, primaryHeight: primaryHeight),
                                            Geometry.toAX($0.visibleFrame, primaryHeight: primaryHeight)) }
        let best = areas.max { a, b in
            let ia = a.0.intersection(frame), ib = b.0.intersection(frame)
            return ia.width * ia.height < ib.width * ib.height
        }
        return best?.1 ?? areas.first?.1 ?? frame
    }

    /// The app's own New Window command: a menu item named New … Window (New Window, New Finder
    /// Window, New Personal Window), preferring the one on plain ⌘N. Matched by name, not by ⌘N
    /// alone, which in Notes or Mail makes a note or a message instead, and which Ghostty gives
    /// up when its New Window key is changed. Works on a hidden app, which stays hidden.
    static func newWindowItem(_ pid: pid_t) -> AXUIElement? {
        guard isResponsive(pid) else { return nil }
        // Every element asked gets the short timeout: an app that hangs partway through its
        // menus must not hold the launcher.
        func children(_ e: AXUIElement) -> [AXUIElement] {
            AXUIElementSetMessagingTimeout(e, 0.25)
            return e.value(kAXChildrenAttribute) ?? []
        }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.25)
        guard let bar: AXUIElement = app.value(kAXMenuBarAttribute) else { return nil }
        var named: AXUIElement?
        // A document app's plain "New" on ⌘N (TextEdit) opens an empty window, and counts only
        // when the app has no command with "window" in its name.
        var document: AXUIElement?
        // The Apple menu is first and never has it.
        for menu in children(bar).dropFirst() {
            for list in children(menu) {
                for item in children(list) {
                    if let title = item.string(kAXTitleAttribute), title == "New" || title == "New Document", document == nil,
                       item.bool(kAXEnabledAttribute), item.string("AXMenuItemCmdChar") == "N",
                       (item.value("AXMenuItemCmdModifiers") as NSNumber?)?.intValue == 0 {
                        document = item
                    }
                    guard let title = item.string(kAXTitleAttribute), title.hasPrefix("New"),
                          title.localizedCaseInsensitiveContains("window"), item.bool(kAXEnabledAttribute) else { continue }
                    if item.string("AXMenuItemCmdChar") == "N", (item.value("AXMenuItemCmdModifiers") as NSNumber?)?.intValue == 0 {
                        return item
                    }
                    if named == nil { named = item }
                }
            }
            guard isResponsive(pid) else { return nil }
        }
        return named ?? document
    }
}

extension AXUIElement {
    var windowID: WindowID? {
        var id: CGWindowID = 0
        return _AXUIElementGetWindow(self, &id) == .success && id != 0 ? id : nil
    }

    func value<T>(_ attribute: String) -> T? {
        var raw: CFTypeRef?
        guard checked(AXUIElementCopyAttributeValue(self, attribute as CFString, &raw), call: attribute) else { return nil }
        return raw as? T
    }

    /// Whether a call succeeded. A timeout means the app is busy or hung: stop asking it for a
    /// few seconds, so one stuck app costs one timeout instead of one per call.
    @discardableResult
    func checked(_ result: AXError, call: String = "a call") -> Bool {
        if result == .cannotComplete {
            var pid: pid_t = 0
            if AXUIElementGetPid(self, &pid) == .success, pid > 0 { Windows.AXCall().markUnresponsive(pid, call: call, error: result) }
        }
        return result == .success
    }

    func value<T>(_ attribute: String, _ type: AXValueType) -> T? {
        var raw: CFTypeRef?
        guard checked(AXUIElementCopyAttributeValue(self, attribute as CFString, &raw), call: attribute),
              let raw, CFGetTypeID(raw) == AXValueGetTypeID() else { return nil }
        let pointer = UnsafeMutablePointer<T>.allocate(capacity: 1)
        defer { pointer.deallocate() }
        return AXValueGetValue(raw as! AXValue, type, pointer) ? pointer.pointee : nil
    }

    func string(_ attribute: String) -> String? { value(attribute) }
    func bool(_ attribute: String) -> Bool { (value(attribute) as NSNumber?)?.boolValue ?? false }

    /// Reads subrole, modal, title, minimized and full-screen in one Accessibility round-trip, falling back to single
    /// reads only if the app rejects batching (matches Spaceman's `WindowAttributes::read`).
    func scanAttributes(_ names: CFArray) -> (subrole: String?, modal: Bool?, title: String, minimized: Bool, fullScreen: Bool) {
        var raw: CFArray?
        let err = AXUIElementCopyMultipleAttributeValues(self, names, AXCopyMultipleAttributeOptions(rawValue: 0), &raw)
        if err == .cannotComplete {
            _ = checked(err, call: "scanAttributes")
            return (nil, nil, "", false, false)
        }
        if err == .success, let list = raw as? [AnyObject], list.count == 5 {
            func str(_ i: Int) -> String? { list[i] as? String }
            func num(_ i: Int) -> Bool? { (list[i] as? NSNumber)?.boolValue }
            return (str(0), num(1), str(2) ?? "", num(3) ?? false, num(4) ?? false)
        }
        guard let subrole = string(kAXSubroleAttribute) else { return (nil, nil, "", false, false) }
        return (subrole, (value(kAXModalAttribute) as NSNumber?)?.boolValue, string(kAXTitleAttribute) ?? "",
                bool(kAXMinimizedAttribute), bool("AXFullScreen"))
    }

    @discardableResult
    func set(_ attribute: String, _ value: CGPoint, _ type: AXValueType) -> AXError {
        var v = value
        guard let ax = AXValueCreate(type, &v) else { return .failure }
        let err = AXUIElementSetAttributeValue(self, attribute as CFString, ax)
        checked(err, call: "set \(attribute)")
        return err
    }

    @discardableResult
    func set(_ attribute: String, _ value: CGSize, _ type: AXValueType) -> AXError {
        var v = value
        guard let ax = AXValueCreate(type, &v) else { return .failure }
        let err = AXUIElementSetAttributeValue(self, attribute as CFString, ax)
        checked(err, call: "set \(attribute)")
        return err
    }
}

/// Holds `AXEnhancedUserInterface` off per app during window moves and restores it asynchronously off the main thread
/// after `idleRestore` with no further moves. Remembers apps that don't support the attribute.
enum EnhancedUI {
    private static let key = "AXEnhancedUserInterface" as CFString
    private static let idleRestore: TimeInterval = 0.5
    private static let offCacheTTL: TimeInterval = 30
    private static let queue = DispatchQueue(label: "com.baney.polycarp.enhanced-ui", qos: .utility)
    private static let lock = NSLock()
    private static var active: [pid_t: Int] = [:]
    private static var held: Set<pid_t> = []
    private static var timers: [pid_t: DispatchWorkItem] = [:]
    private static var unsupported: Set<pid_t> = []
    private static var knownOff: [pid_t: TimeInterval] = [:]
    private static var restoring: [pid_t: Int] = [:]
    private static var restoreEpoch: [pid_t: UInt64] = [:]

    static func hold(_ pid: pid_t, _ move: () -> Void) {
        let now = ProcessInfo.processInfo.systemUptime
        lock.lock()
        active[pid, default: 0] += 1
        timers.removeValue(forKey: pid)?.cancel()
        let alreadyHeld = held.contains(pid)
        let isRestoring = restoring[pid, default: 0] > 0
        let epoch = restoreEpoch[pid, default: 0]
        let skip = unsupported.contains(pid) || (!isRestoring && knownOff[pid].map { now - $0 < offCacheTTL } == true)
        lock.unlock()

        if !alreadyHeld, !skip {
            let app = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(app, 0.1)
            var raw: CFTypeRef?
            let err = AXUIElementCopyAttributeValue(app, key, &raw)
            if err == .attributeUnsupported || err == .noValue {
                lock.lock(); unsupported.insert(pid); lock.unlock()
            } else if err == .success {
                if (raw as? Bool) == true {
                    AXUIElementSetAttributeValue(app, key, kCFBooleanFalse)
                    lock.lock(); held.insert(pid); knownOff.removeValue(forKey: pid); lock.unlock()
                } else {
                    lock.lock()
                    if !held.contains(pid), restoring[pid, default: 0] == 0, restoreEpoch[pid, default: 0] == epoch {
                        knownOff[pid] = now
                    }
                    lock.unlock()
                }
            }
        }

        defer {
            var work: DispatchWorkItem?
            lock.lock()
            let left = (active[pid] ?? 1) - 1
            if left <= 0 { active.removeValue(forKey: pid) } else { active[pid] = left }
            if left <= 0, held.contains(pid) {
                var item: DispatchWorkItem!
                item = DispatchWorkItem { restore(pid, expected: item) }
                timers[pid]?.cancel()
                timers[pid] = item
                work = item
            }
            lock.unlock()
            if let work { queue.asyncAfter(deadline: .now() + idleRestore, execute: work) }
        }
        move()
    }

    private static func restore(_ pid: pid_t, expected: DispatchWorkItem) {
        lock.lock()
        guard active[pid, default: 0] == 0, timers[pid] === expected, held.remove(pid) != nil else {
            lock.unlock(); return
        }
        timers.removeValue(forKey: pid)
        restoring[pid, default: 0] += 1
        restoreEpoch[pid, default: 0] &+= 1
        knownOff.removeValue(forKey: pid)
        lock.unlock()
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.25)
        AXUIElementSetAttributeValue(app, key, kCFBooleanTrue)
        lock.lock()
        let left = (restoring[pid] ?? 1) - 1
        if left <= 0 { restoring.removeValue(forKey: pid) } else { restoring[pid] = left }
        knownOff.removeValue(forKey: pid)
        lock.unlock()
    }

    static func restoreAll() {
        lock.lock()
        let pids = held
        held = []
        let pending = timers
        timers = [:]
        for pid in pids {
            restoring[pid, default: 0] += 1
            restoreEpoch[pid, default: 0] &+= 1
            knownOff.removeValue(forKey: pid)
        }
        lock.unlock()
        for work in pending.values { work.cancel() }
        for pid in pids {
            let app = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(app, 0.25)
            AXUIElementSetAttributeValue(app, key, kCFBooleanTrue)
        }
        lock.lock()
        for pid in pids {
            let left = (restoring[pid] ?? 1) - 1
            if left <= 0 { restoring.removeValue(forKey: pid) } else { restoring[pid] = left }
            knownOff.removeValue(forKey: pid)
        }
        lock.unlock()
    }

    static func keep(_ alive: Set<pid_t>) {
        lock.lock()
        unsupported.formIntersection(alive)
        knownOff = knownOff.filter { alive.contains($0.key) }
        restoreEpoch = restoreEpoch.filter { alive.contains($0.key) || restoring[$0.key, default: 0] > 0 }
        for pid in held where !alive.contains(pid) {
            held.remove(pid)
            timers.removeValue(forKey: pid)?.cancel()
        }
        lock.unlock()
    }
}

/// trace.log lines for frames around a drag (`DragFrameLog`): Polycarp's own writes, with the line that made them, and
/// what the released window did for two seconds, whoever moved it.
enum DragFrameTrace {
    private static let lock = NSLock()
    private static var lastRelease: Double?
    private static var watches: [WindowID: Timer] = [:]

    /// Any thread: a switch moves windows off the main one (`Lanes`), so the mouse button isn't read through AppKit.
    static func write(_ id: WindowID, _ kind: DragFrameLog.Write, origin: CGPoint?, size: CGSize?, file: String, line: Int) {
        lock.lock(); let last = lastRelease; lock.unlock()
        let down = CGEventSource.buttonState(.combinedSessionState, button: .left)
        guard DragFrameLog.logsWrite(now: ProcessInfo.processInfo.systemUptime, buttonDown: down, lastRelease: last) else { return }
        Trace.log(DragFrameLog.writeLine(window: UInt32(id), kind: kind, origin: origin, size: size, file: file, line: line))
    }

    /// A drag of window `id` was let go: watch its frame for `DragFrameLog.after` seconds. Main thread.
    static func released(_ id: WindowID) {
        let start = ProcessInfo.processInfo.systemUptime
        lock.lock(); lastRelease = start; lock.unlock()
        watches.removeValue(forKey: id)?.invalidate()
        var previous = TopDragWatcher.bounds(of: id)
        if let line = DragFrameLog.changeLine(window: UInt32(id), t: 0, frame: previous, previous: nil) { Trace.log(line) }
        let timer = Timer(timeInterval: DragFrameLog.interval, repeats: true) { timer in
            let now = ProcessInfo.processInfo.systemUptime
            guard DragFrameLog.watching(start: start, now: now) else {
                timer.invalidate()
                if watches[id] === timer { watches[id] = nil }
                return
            }
            let frame = TopDragWatcher.bounds(of: id)
            if let line = DragFrameLog.changeLine(window: UInt32(id), t: now - start, frame: frame, previous: previous) { Trace.log(line) }
            previous = frame
        }
        RunLoop.main.add(timer, forMode: .common)
        watches[id] = timer
    }

    /// Stops every watch, when Polycarp stops watching drags.
    static func stopAll() {
        watches.values.forEach { $0.invalidate() }
        watches = [:]
    }
}
