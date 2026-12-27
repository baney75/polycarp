import AppKit
import BaneySpacesCore

/// Yapshot's editor can take keys without its menu bar app becoming active. Watch
/// the owner separately so neither it nor its capture overlays become workspace windows.
final class TemporaryPanels {
    private let session = TemporaryPanel.Session<AXUIElement>(same: { CFEqual($0, $1) })
    private let queue = DispatchQueue(label: "polycarp.capture", qos: .userInitiated)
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
            session.opened(element)
            inspect()
        case .destroyed, .minimized:
            if session.removed(element, closed: note == .destroyed, at: ProcessInfo.processInfo.systemUptime) {
                watcher.watchWindows([])
            }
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
        session.focusChanged()
        guard owner.bundleIdentifier == TemporaryPanel.bundle else {
            if session.holding { inspect() }
            return false
        }
        if !owns(owner.processIdentifier) { watch(owner) }
        else { watcher.retry(); inspect() }
        return true
    }

    func changed(_ owner: pid_t) {
        session.focusChanged()
        if owns(owner) || session.holding { inspect() }
    }

    private func inspect() {
        guard let app, !app.isTerminated, !app.isHidden else { return clear() }
        guard let lookup = session.begin() else { return }
        let pid = app.processIdentifier
        let areas = Windows.displays().map {
            TilingRead.area(frame: $0.frame, visible: $0.visible, bar: Tiling.reach(into: $0.key))
        }
        let managed = tiles()
        queue.async { [weak self] in
            guard lookup.valid else { return }
            let (editor, foremost) = Self.editor(pid)
            DispatchQueue.main.async { [weak self] in
                guard let self, lookup.valid else { return }
                guard let placement = session.accept(editor?.element, foremost: foremost, for: lookup), let editor else {
                    watcher.watchWindows([])
                    return
                }
                watcher.watchWindows([(pid, editor.id, editor.element)])
                queue.async {
                    Self.present(editor, areas: areas, placement: placement, managed: managed, valid: { lookup.valid })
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
        let before = stack()
        guard valid(), TemporaryPanel.mayRaise(editor.id, stack: before, tile: { id in
            guard valid(), let w = managed[id], w.temporaryForTiling == false else { return nil }
            return (w.pid, w.element)
        }, focus: { pid in
            let ax = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(ax, 0.08)
            return valid() ? ax.value(kAXFocusedWindowAttribute) : nil
        }, ordinary: ordinary), valid(), stack() == before, valid() else { return }
        AXUIElementPerformAction(editor.element, kAXRaiseAction as CFString)
    }

    private static func ordinary(_ element: AXUIElement) -> Bool {
        guard element.string(kAXRoleAttribute) == kAXWindowRole,
              element.string(kAXSubroleAttribute) == kAXStandardWindowSubrole,
              (element.value(kAXModalAttribute) as NSNumber?)?.boolValue == false,
              let children: [AXUIElement] = element.value(kAXChildrenAttribute), children.count <= 32 else { return false }
        for child in children {
            guard let role = child.string(kAXRoleAttribute), role != kAXSheetRole, role != kAXWindowRole else { return false }
        }
        return true
    }

    private static func stack() -> [WindowID] {
        Array(WindowStack(CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID)))
    }

    private static func editor(_ pid: pid_t) -> (Window?, Bool) {
        let ax = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(ax, 0.1)
        guard let list: [AXUIElement] = ax.value(kAXWindowsAttribute), !list.isEmpty else { return (nil, false) }
        let byID = Dictionary(list.compactMap { w in w.windowID.map { ($0, w) } }, uniquingKeysWith: { a, _ in a })
        let visible = stack().filter { byID[$0] != nil }
        let owner = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier
        let found = TemporaryPanel.editor(in: visible, owner: owner) { id in
            guard let element = byID[id] else { return nil }
            AXUIElementSetMessagingTimeout(element, 0.1)
            guard element.string(kAXRoleAttribute) == kAXWindowRole,
                  element.string(kAXSubroleAttribute) == kAXSystemDialogSubrole,
                  (element.value(kAXModalAttribute) as NSNumber?)?.boolValue == false,
                  (element.value(kAXMinimizedAttribute) as NSNumber?)?.boolValue == false,
                  !element.bool("AXFullScreen") else { return nil }
            return element.string(kAXTitleAttribute)
        }
        guard let id = found, let element = byID[id] else { return (nil, false) }
        return (Window(id: id, element: element, pid: pid, appName: "Yapshot"), id == visible.first)
    }
}
