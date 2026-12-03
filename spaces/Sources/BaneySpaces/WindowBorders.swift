import AppKit
import BaneySpacesCore
import QuartzCore

/// Theme-driven window borders (spec/themes.md: Window borders). Draws a crisp border wholly outside the focused
/// window in the theme's accent color, and optionally around every other eligible window in its border color. Holds
/// no watcher, timer, or panel while `Appearance.shared.settings.windowBorders` is off.
final class WindowBorders {
    private var panels: [NSPanel] = []
    private var lastFrames: [UInt32: CGRect] = [:]
    private var pace = BorderPace()
    private var timer: Timer?
    private var fast = false
    private var observing = false
    private var tokens: [NSObjectProtocol] = []
    private var wsTokens: [NSObjectProtocol] = []
    private var enabled = false

    func start() {
        guard !observing else { return }
        observing = true
        tokens.append(NotificationCenter.default.addObserver(forName: Appearance.didChange, object: nil, queue: .main) { [weak self] _ in
            self?.sync()
        })
        sync()
    }

    func stop() {
        teardown()
        for t in tokens { NotificationCenter.default.removeObserver(t) }
        tokens.removeAll()
        observing = false
    }

    /// Refreshes borders right away after a workspace switch, focus change, or tiling move.
    func nudge() {
        guard enabled else { return }
        tick()
    }

    private func sync() {
        let want = Appearance.shared.settings.windowBorders
        if want == enabled {
            if enabled { tick(forceStyle: true) }
            return
        }
        enabled = want
        if enabled {
            activate()
        } else {
            teardown()
        }
    }

    private func activate() {
        let ws = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didActivateApplicationNotification, NSWorkspace.activeSpaceDidChangeNotification] {
            wsTokens.append(ws.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in self?.tick() })
        }
        tokens.append(NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                                             object: nil, queue: .main) { [weak self] _ in self?.tick() })
        schedule(fast: false)
        tick(forceStyle: true)
    }

    private func teardown() {
        timer?.invalidate()
        timer = nil
        fast = false
        for t in wsTokens { NSWorkspace.shared.notificationCenter.removeObserver(t) }
        wsTokens.removeAll()
        for p in panels { p.orderOut(nil) }
        panels.removeAll()
        lastFrames.removeAll()
        pace = BorderPace()
    }

    private func schedule(fast nowFast: Bool) {
        if timer != nil, fast == nowFast { return }
        timer?.invalidate()
        fast = nowFast
        let interval = nowFast ? (1.0 / 60.0) : BorderPace.idleInterval
        timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in self?.tick() }
    }

    private func tick(forceStyle: Bool = false) {
        guard enabled, let primaryHeight = NSScreen.screens.first?.frame.height else {
            for p in panels { p.orderOut(nil) }
            return
        }
        let screens = Windows.screens()
        let candidates = Self.candidates()
        let frontPID = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let plan = WindowBorderPlan.targets(candidates, frontPID: frontPID, selfPID: getpid(), screens: screens,
                                            others: Appearance.shared.settings.otherWindowBorders)
        let byID = Dictionary(candidates.map { ($0.id, $0.frame) }, uniquingKeysWith: { a, _ in a })
        var ordered: [(id: UInt32, frame: CGRect, focused: Bool)] = []
        if let f = plan.focused, let r = byID[f] { ordered.append((f, r, true)) }
        for id in plan.others {
            if let r = byID[id] { ordered.append((id, r, false)) }
        }

        let currentFrames = Dictionary(uniqueKeysWithValues: ordered.map { ($0.id, $0.frame) })
        let moved = currentFrames != lastFrames
        lastFrames = currentFrames
        let buttonDown = CGEventSource.buttonState(.combinedSessionState, button: .left)
        let wantFast = pace.look(moved: moved, buttonDown: buttonDown, now: ProcessInfo.processInfo.systemUptime)
        schedule(fast: wantFast)

        let look = Chrome.look
        let style = WindowBorderStyle(look)
        let glowRadius = (look.spec.shadow?.radius ?? 0) > 0 ? min(CGFloat(style.width) * 2.5, 8) : 0

        for (i, item) in ordered.enumerated() {
            if i == panels.count { panels.append(makePanel()) }
            let panel = panels[i]
            let axRect = style.panelFrame(item.frame)
            let appRect = Geometry.toAX(axRect, primaryHeight: primaryHeight)
            if panel.frame != appRect { panel.setFrame(appRect, display: false) }
            if let view = panel.contentView as? BorderStrokeView {
                view.update(style: style, focused: item.focused, glowRadius: glowRadius, force: forceStyle)
            }
            if !panel.isVisible { panel.orderFrontRegardless() }
        }
        for p in panels.dropFirst(ordered.count) where p.isVisible { p.orderOut(nil) }
    }

    private static func candidates() -> [BorderCandidate] {
        let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        return info.compactMap { w -> BorderCandidate? in
            guard let id = (w[kCGWindowNumber as String] as? NSNumber)?.uint32Value,
                  let pid = (w[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value,
                  let layer = (w[kCGWindowLayer as String] as? NSNumber)?.intValue,
                  let alpha = (w[kCGWindowAlpha as String] as? NSNumber)?.doubleValue,
                  let b = (w[kCGWindowBounds as String] as? NSDictionary).flatMap({ CGRect(dictionaryRepresentation: $0) }) else { return nil }
            return BorderCandidate(id: id, pid: pid, frame: b, layer: layer, alpha: alpha)
        }
    }

    private func makePanel() -> NSPanel {
        let p = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.ignoresMouseEvents = true
        p.hidesOnDeactivate = false
        p.animationBehavior = .none
        p.level = .floating
        p.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        p.contentView = BorderStrokeView()
        return p
    }
}

private final class BorderStrokeView: NSView {
    private let shape = CAShapeLayer()
    private var lastStyle: WindowBorderStyle?
    private var lastFocused: Bool?
    private var lastGlow: CGFloat = 0
    private var lastSize: CGSize = .zero

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = false
        shape.fillColor = nil
        shape.contentsScale = NSScreen.main?.backingScaleFactor ?? 2
        layer?.addSublayer(shape)
    }

    required init?(coder: NSCoder) { nil }

    func update(style: WindowBorderStyle, focused: Bool, glowRadius: CGFloat, force: Bool) {
        let size = bounds.size
        guard force || style != lastStyle || focused != lastFocused || glowRadius != lastGlow || size != lastSize else { return }
        lastStyle = style
        lastFocused = focused
        lastGlow = glowRadius
        lastSize = size
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let stroke = style.stroke(in: size)
        let rgb = focused ? style.focused : style.unfocused
        let cgColor = NSColor(srgbRed: rgb.r, green: rgb.g, blue: rgb.b, alpha: focused ? 0.95 : 0.55).cgColor
        shape.frame = bounds
        shape.path = CGPath(roundedRect: stroke.rect, cornerWidth: stroke.radius, cornerHeight: stroke.radius, transform: nil)
        shape.strokeColor = cgColor
        shape.lineWidth = style.width
        shape.shadowColor = focused && glowRadius > 0 ? cgColor : nil
        shape.shadowOpacity = focused && glowRadius > 0 ? 0.45 : 0
        shape.shadowRadius = focused ? glowRadius : 0
        shape.shadowOffset = .zero
        CATransaction.commit()
    }
}
