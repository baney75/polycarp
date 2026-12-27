import AppKit
import BaneySpacesCore

/// Yapshot's editor can take keys without its menu bar app becoming active. Watch
/// the owner separately so neither it nor its capture overlays become workspace windows.
final class TemporaryPanels {
    private let gate = WriteGate()
    private let queue = DispatchQueue(label: "polycarp.capture", qos: .userInitiated)
    private var launch: NSObjectProtocol?
    private var app: NSRunningApplication?
    private var held: Window?
    private var centered: WindowID?
    private var cleared = false
    private var dismissed: AXUIElement?
    private let tiles: () -> [WindowID: Window]
    private lazy var watcher = FocusWatcher(onChange: { [weak self] pid in
        self?.changed(pid)
    }, onWindow: { [weak self] pid, note, element in
        guard let self, pid == self.pid else { return }
        switch note {
        case .created, .restored: inspect(new: true)
        case .destroyed, .minimized:
            if let held, CFEqual(element, held.element) { clear() }
            else { changed(pid) }
        }
    })

    init(tiles: @escaping () -> [WindowID: Window]) { self.tiles = tiles }
    private var pid: pid_t? { app?.processIdentifier }
    func owns(_ candidate: pid_t?) -> Bool { candidate != nil && candidate == pid }

    func start() {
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
    }

    private func watch(_ owner: NSRunningApplication) {
        clear()
        dismissed = nil
        app = owner
        watcher.sync([owner.processIdentifier])
        inspect(new: true)
    }

    func switched() {
        if let held { dismissed = held.element }
        clear()
    }

    private func clear() {
        gate.cut()
        held = nil
        centered = nil
        cleared = true
        watcher.watchWindows([])
    }

    func left(_ owner: pid_t) {
        guard owns(owner) else { return }
        clear()
        if app?.isTerminated == true { watcher.removeAll(); app = nil }
    }

    func activated(_ owner: NSRunningApplication) -> Bool {
        guard owner.bundleIdentifier == TemporaryPanel.bundle else {
            if held != nil { inspect() }
            return false
        }
        if !owns(owner.processIdentifier) { watch(owner) }
        else { watcher.retry(); inspect(new: true) }
        return true
    }

    func changed(_ owner: pid_t) {
        if owns(owner) || held != nil { inspect() }
    }

    private func inspect(new: Bool = false) {
        guard let app, !app.isTerminated, !app.isHidden else { return clear() }
        if new { cleared = false }
        guard !cleared else { return }
        gate.cut()
        let pass = gate.pass, pid = app.processIdentifier
        let areas = Windows.displays().map {
            TilingRead.area(frame: $0.frame, visible: $0.visible, bar: Tiling.reach(into: $0.key))
        }
        let managed = tiles()
        queue.async { [weak self, gate] in
            guard gate.open(pass) else { return }
            let editor = Self.editor(pid)
            DispatchQueue.main.async { [weak self] in
                guard let self, gate.open(pass) else { return }
                guard let editor, dismissed.map({ !CFEqual($0, editor.element) }) ?? true else {
                    held = nil
                    watcher.watchWindows([])
                    return
                }
                let center = centered != editor.id
                held = editor
                watcher.watchWindows([(pid, editor.id, editor.element)])
                queue.async { [weak self] in
                    Self.present(editor, areas: areas, center: center, managed: managed, valid: { gate.open(pass) }) {
                        DispatchQueue.main.async { [weak self] in
                            if gate.open(pass), self?.held?.id == editor.id { self?.centered = editor.id }
                        }
                    }
                }
            }
        }
    }

    private static func present(_ editor: Window, areas: [CGRect], center: Bool, managed: [WindowID: Window],
                                valid: () -> Bool, centered: () -> Void) {
        guard valid() else { return }
        if center, let frame = editor.frame, let point = TemporaryPanel.center(frame, areas: areas),
           valid(), stack().contains(editor.id), valid() {
            if point == frame.origin || editor.element.set(kAXPositionAttribute, point, .cgPoint) == .success { centered() }
        }
        let before = stack()
        guard valid(), TemporaryPanel.mayRaise(editor.id, stack: before, ordinary: { id in
            guard valid(), let w = managed[id], w.temporaryForTiling == false else { return false }
            return ordinary(w)
        }), valid(), stack() == before, valid() else { return }
        AXUIElementPerformAction(editor.element, kAXRaiseAction as CFString)
    }

    private static func ordinary(_ w: Window) -> Bool {
        let ax = AXUIElementCreateApplication(w.pid)
        AXUIElementSetMessagingTimeout(ax, 0.08)
        guard let focus: AXUIElement = ax.value(kAXFocusedWindowAttribute), focus.windowID == w.id,
              focus.string(kAXSubroleAttribute) == kAXStandardWindowSubrole,
              (focus.value(kAXModalAttribute) as NSNumber?)?.boolValue == false,
              let children: [AXUIElement] = focus.value(kAXChildrenAttribute), children.count <= 32 else { return false }
        for child in children {
            guard let role = child.string(kAXRoleAttribute), role != kAXSheetRole, role != kAXWindowRole else { return false }
        }
        return true
    }

    private static func stack() -> [WindowID] {
        Array(WindowStack(CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID)))
    }

    private static func editor(_ pid: pid_t) -> Window? {
        let ax = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(ax, 0.1)
        guard let list: [AXUIElement] = ax.value(kAXWindowsAttribute), !list.isEmpty else { return nil }
        let order = stack()
        let byID = Dictionary(list.compactMap { w in w.windowID.map { ($0, w) } }, uniquingKeysWith: { a, _ in a })
        for id in order {
            guard let element = byID[id] else { continue }
            AXUIElementSetMessagingTimeout(element, 0.1)
            guard element.string(kAXRoleAttribute) == kAXWindowRole,
                  let title = element.string(kAXTitleAttribute),
                  TemporaryPanel.isEditor(owner: NSRunningApplication(processIdentifier: pid)?.bundleIdentifier, title: title),
                  (element.value(kAXMinimizedAttribute) as NSNumber?)?.boolValue == false,
                  !element.bool("AXFullScreen") else { return nil }
            return Window(id: id, element: element, pid: pid, appName: "Yapshot")
        }
        return nil
    }
}
