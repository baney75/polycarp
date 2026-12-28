import AppKit
import BaneySpacesCore

/// Yapshot's editor can take keys without its menu bar app becoming active. Watch
/// the owner separately so neither it nor its capture overlays become workspace windows.
final class TemporaryPanels {
    private let session = TemporaryPanel.Session<AXUIElement>(same: { CFEqual($0, $1) })
    private let queue = DispatchQueue(label: "polycarp.capture", qos: .userInitiated)
    private var queuedPresentation: WriteGate?
    private var launch: NSObjectProtocol?
    private var app: NSRunningApplication?
    private var unhide: NSObjectProtocol?
    private let tiles: () -> [WindowID: Window]
    private lazy var watcher: FocusWatcher = FocusWatcher(onChange: { [weak self] pid in
        self?.changed(pid)
    }, onWindow: { [weak self] pid, note, element in
        guard let self, pid == self.pid else { return }
        switch note {
        case .created, .restored:
            session.opened(element, restored: note == .restored)
            if let lookup = session.creation(presentationQueued: queuedPresentation?.open(0) == true) { inspect(lookup) }
        case .destroyed, .minimized:
            let now = ProcessInfo.processInfo.systemUptime
            let queued = queuedPresentation?.open(0) == true
            if let lookup = session.refreshAfterRemoval(element, closed: note == .destroyed, at: now, presentationQueued: queued) {
                inspect(lookup)
            } else if !session.holding { watcher.watchWindows([]) }
        }
    })

    init(tiles: @escaping () -> [WindowID: Window]) { self.tiles = tiles }
    private var pid: pid_t? { app?.processIdentifier }
    private func owns(_ candidate: pid_t?) -> Bool { candidate != nil && candidate == pid }

    func switchFrom(front: WindowID?, pid: pid_t?, underneath: WindowID?) -> WindowID? {
        session.switchFrom(front: front, ownerActive: owns(pid), underneath: underneath, at: ProcessInfo.processInfo.systemUptime)
    }

    func start() {
        unhide = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didUnhideApplicationNotification,
            object: nil, queue: .main) { [weak self] note in
            guard let self, let owner = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  owns(owner.processIdentifier) else { return }
            watch(owner)
        }
        launch = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didLaunchApplicationNotification,
            object: nil, queue: .main) { [weak self] note in
            if let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
               app.bundleIdentifier == TemporaryPanel.bundle { self?.watch(app) }
        }
        if let running = NSRunningApplication.runningApplications(withBundleIdentifier: TemporaryPanel.bundle).first {
            watch(running)
        }
    }

    func stop() {
        clear()
        watcher.removeAll()
        app = nil
        if let launch { NSWorkspace.shared.notificationCenter.removeObserver(launch) }
        launch = nil
        if let unhide { NSWorkspace.shared.notificationCenter.removeObserver(unhide) }
        unhide = nil
    }

    private func watch(_ owner: NSRunningApplication) {
        session.clear(restart: true)
        watcher.watchWindows([])
        app = owner
        watcher.sync([owner.processIdentifier])
        inspect()
    }

    func clear() {
        session.clear()
        watcher.watchWindows([])
    }

    func left(_ owner: pid_t) {
        guard owns(owner) else { return }
        clear()
        if app?.isTerminated == true { watcher.removeAll(); app = nil }
    }

    func activated(_ owner: NSRunningApplication) -> Bool {
        guard owner.bundleIdentifier == TemporaryPanel.bundle else {
            changed(owner.processIdentifier)
            return false
        }
        if !owns(owner.processIdentifier) { watch(owner) }
        else { watcher.retry(); changed(owner.processIdentifier) }
        return true
    }

    func changed(_ owner: pid_t) {
        if let lookup = session.focusChanged(owner: owns(owner),
                                             frontmost: NSWorkspace.shared.frontmostApplication?.processIdentifier == owner) {
            inspect(lookup)
        }
    }

    private func inspect(_ pending: TemporaryPanel.Session<AXUIElement>.Inspection? = nil) {
        guard let app, !app.isTerminated, !app.isHidden else { return clear() }
        guard let lookup = pending ?? session.begin() else { return }
        let pid = app.processIdentifier
        let areas = Windows.displays().map {
            TilingRead.area(frame: $0.frame, visible: $0.visible, bar: Tiling.reach(into: $0.key))
        }
        let managed = tiles()
        queue.async { [weak self] in
            guard lookup.valid else { return }
            let snapshot = Self.snapshot(pid, lookup)
            DispatchQueue.main.async { [weak self] in
                guard let self, lookup.valid else { return }
                let editors = snapshot?.editors ?? []
                let presentations = session.observed(visible: snapshot?.visible.map(\.element), editors: editors.map(\.element),
                                                     for: lookup, listed: snapshot?.listed ?? [], unresolved: snapshot?.unresolved ?? [],
                                                     minimized: snapshot?.minimized ?? [], excludedSources: snapshot?.excludedSources ?? [],
                                                     untitled: snapshot?.untitled ?? [], focused: snapshot?.focused)
                guard let snapshot else {
                    if let retry = session.retryAfterFailure() { inspect(retry) }
                    return
                }
                let watched = snapshot.visible.filter { self.session.watches($0.element) }
                watcher.watchWindows(watched.map { (pid, $0.id, $0.element) })
                guard let presentations else { return }
                let queued = WriteGate()
                queuedPresentation = queued
                queue.async {
                    queued.cut()
                    for (index, placement) in presentations {
                        Self.present(editors[index], areas: areas, placement: placement, managed: managed,
                                     valid: { lookup.valid && placement.valid })
                    }
                }
            }
        }
    }

    private static func present(_ editor: Window, areas: [CGRect], placement: TemporaryPanel.Placement,
                                managed: [WindowID: Window], valid: () -> Bool) {
        guard valid() else { return }
        placement.centerOnce {
            guard let frame = editor.frame, let point = TemporaryPanel.center(frame, areas: areas),
                  valid(), stack().contains(editor.id), valid() else { return false }
            return point == frame.origin || editor.element.set(kAXPositionAttribute, point, .cgPoint) == .success
        }
        guard valid() else { return }
        func covers() -> [WindowID] {
            let ids = stack()
            guard let index = ids.firstIndex(of: editor.id), index > 0 else { return [] }
            let bounds = WindowMoves.bounds(of: Set(ids[...index]))
            return TemporaryPanel.covering(editor.id, stack: ids, bounds: bounds)
        }
        let before = covers()
        guard valid(), TemporaryPanel.mayRaise(editor.id, stack: before, tile: { id in
            guard valid(), let w = managed[id], w.temporaryForTiling == false else { return nil }
            return (w.pid, w.element)
        }, focus: { pid in
            let ax = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(ax, 0.08)
            return valid() ? ax.value(kAXFocusedWindowAttribute) : nil
        }, ordinary: ordinary), valid(), covers() == before, valid() else { return }
        AXUIElementPerformAction(editor.element, kAXRaiseAction as CFString)
    }

    private static func ordinary(_ element: AXUIElement) -> Bool {
        guard element.string(kAXRoleAttribute) == kAXWindowRole,
              element.string(kAXSubroleAttribute) == kAXStandardWindowSubrole,
              (element.value(kAXModalAttribute) as NSNumber?)?.boolValue == false,
              let children: [AXUIElement] = element.value(kAXChildrenAttribute) else { return false }
        return TemporaryPanel.ordinaryChildren(children) { $0.string(kAXRoleAttribute) }
    }

    private static func stack() -> [WindowID] {
        Array(WindowStack(CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID)))
    }

    /// nil means the observation did not finish. An empty, successful list is different.
    private struct Snapshot {
        let listed: [AXUIElement]
        var visible: [Window] = []
        var editors: [Window] = []
        var unresolved: [AXUIElement] = []
        var untitled: [AXUIElement] = []
        var minimized: [AXUIElement] = []
        var excludedSources: [AXUIElement] = []
        var focused: AXUIElement?
    }

    private static func state(_ element: AXUIElement) -> TemporaryPanel.PresentationState {
        let minimized: NSNumber? = element.value(kAXMinimizedAttribute)
        if minimized?.boolValue == true { return .minimized }
        let modal: NSNumber? = element.value(kAXModalAttribute)
        return .init(minimized: minimized?.boolValue, modal: modal?.boolValue,
                     fullScreen: element.bool("AXFullScreen"))
    }

    private static func snapshot(_ pid: pid_t, _ lookup: TemporaryPanel.Session<AXUIElement>.Inspection) -> Snapshot? {
        if !lookup.titles.isEmpty {
            guard lookup.titles.contains(where: { lookup.valid && TemporaryPanel.identifyingText($0.string(kAXTitleAttribute)) != nil }),
                  lookup.valid else { return nil }
        }
        let ax = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(ax, 0.1)
        guard let list: [AXUIElement] = ax.value(kAXWindowsAttribute),
              let sample = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID),
              let owner = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier else { return nil }
        var result = Snapshot(listed: list)
        let order = Array(WindowStack(sample))
        var byID = [WindowID: (AXUIElement, TemporaryPanel.PresentationState?)]()
        for element in list {
            guard lookup.valid else { return nil }
            AXUIElementSetMessagingTimeout(element, 0.1)
            let id = element.windowID
            // Only the previous switch source needs checking offscreen. A tracked
            // editor without an ID can still acquire focus and become modal.
            var cached: TemporaryPanel.PresentationState?
            let prior = lookup.switchSource.map { CFEqual($0, element) } ?? false
            if prior || (lookup.tracked.contains(where: { CFEqual($0, element) }) && (id.map(order.contains) ?? true)) {
                cached = state(element)
                if cached == .minimized {
                    result.minimized.append(element)
                    continue
                }
                if cached == .excluded { result.excludedSources.append(element) }
            }
            guard let id else { result.unresolved.append(element); continue }
            byID[id] = (element, cached)
        }
        for id in order {
            guard let (element, cached) = byID[id] else { continue }
            guard lookup.valid else { return nil }
            let window = Window(id: id, element: element, pid: pid, appName: "Yapshot")
            result.visible.append(window)
            func text(_ attribute: String) -> String? {
                TemporaryPanel.identifyingText(element.string(attribute))
            }
            guard let role = text(kAXRoleAttribute), let subrole = text(kAXSubroleAttribute) else {
                result.unresolved.append(element); continue
            }
            guard role == kAXWindowRole, subrole == kAXSystemDialogSubrole else { continue }
            guard let title = text(kAXTitleAttribute) else {
                result.untitled.append(element)
                result.unresolved.append(element)
                continue
            }
            guard TemporaryPanel.isEditor(owner: owner, title: title) else { continue }
            switch cached ?? state(element) {
            case .eligible: result.editors.append(window)
            case .minimized: result.minimized.append(element)
            case .unresolved: result.unresolved.append(element)
            case .excluded: if cached == nil { result.excludedSources.append(element) }
            }
        }
        // With several surfaces the focused editor can be below a toast or another editor.
        if lookup.needsFocus(visible: result.visible.count, editors: result.editors.count,
                             unresolved: result.unresolved.count, listed: list.count) {
            result.focused = ax.value(kAXFocusedWindowAttribute)
        }
        return result
    }
}
