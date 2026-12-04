import AppKit
import BaneySpacesCore
import QuartzCore

/// Theme-driven window borders (spec/themes.md: Window borders). Draws a crisp border wholly outside the focused
/// window in the theme's accent color, and optionally around every other eligible window in its border color. Holds
/// no watcher, timer, or panel while `Appearance.shared.settings.windowBorders` is off.
final class WindowBorders {
    private var focusedPanel: NSPanel?
    private var otherPanels: [NSPanel] = []
    private var lastFrames: [UInt32: CGRect] = [:]
    private var pace = BorderPace()
    private var timer: Timer?
    private var fast = false
    private var observing = false
    private var appearanceToken: NSObjectProtocol?
    private var activeTokens: [NSObjectProtocol] = []
    private var wsTokens: [NSObjectProtocol] = []
    private var enabled = false

    func start() {
        guard !observing else { return }
        observing = true
        appearanceToken = NotificationCenter.default.addObserver(forName: Appearance.didChange, object: nil, queue: .main) { [weak self] _ in
            self?.sync()
        }
        sync()
    }

    func stop() {
        teardown()
        enabled = false
        if let token = appearanceToken {
            NotificationCenter.default.removeObserver(token)
            appearanceToken = nil
        }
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
        activeTokens.append(NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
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
        for t in activeTokens { NotificationCenter.default.removeObserver(t) }
        activeTokens.removeAll()
        focusedPanel?.orderOut(nil)
        focusedPanel = nil
        for p in otherPanels { p.orderOut(nil) }
        otherPanels.removeAll()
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
            focusedPanel?.orderOut(nil)
            for p in otherPanels { p.orderOut(nil) }
            return
        }
        let screens = Windows.screens()
        let candidates = Self.candidates()
        let frontPID = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let plan = WindowBorderPlan.targets(candidates, frontPID: frontPID, selfPID: getpid(), screens: screens,
                                            others: Appearance.shared.settings.otherWindowBorders)
        let byID = Dictionary(candidates.map { ($0.id, $0.frame) }, uniquingKeysWith: { a, _ in a })
        let focusedItem: (id: UInt32, frame: CGRect)? = plan.focused.flatMap { id in byID[id].map { (id, $0) } }
        let otherItems: [(id: UInt32, frame: CGRect)] = plan.others.compactMap { id in byID[id].map { (id, $0) } }

        var currentFrames: [UInt32: CGRect] = [:]
        if let f = focusedItem { currentFrames[f.id] = f.frame }
        for o in otherItems { currentFrames[o.id] = o.frame }
        let moved = currentFrames != lastFrames
        lastFrames = currentFrames
        let buttonDown = CGEventSource.buttonState(.combinedSessionState, button: .left)
        let wantFast = pace.look(moved: moved, buttonDown: buttonDown, now: ProcessInfo.processInfo.systemUptime)
        schedule(fast: wantFast)

        let look = Chrome.look
        let style = WindowBorderStyle(look)
        let glowRadius = (look.spec.shadow?.radius ?? 0) > 0 ? min(style.width * 2.5, 8) : 0

        // Unfocused borders stay below normal windows so occluded windows never draw across foreground content.
        for (i, item) in otherItems.enumerated() {
            if i == otherPanels.count { otherPanels.append(makePanel(focused: false)) }
            let panel = otherPanels[i]
            let axRect = style.panelFrame(item.frame, glowRadius: 0)
            let appRect = Geometry.toAX(axRect, primaryHeight: primaryHeight)
            if panel.frame != appRect { panel.setFrame(appRect, display: false) }
            if let view = panel.contentView as? BorderStrokeView {
                view.update(style: style, focused: false, glowRadius: 0, force: forceStyle)
            }
            if !panel.isVisible { panel.orderFrontRegardless() }
        }
        for p in otherPanels.dropFirst(otherItems.count) where p.isVisible { p.orderOut(nil) }

        // Focused border is ordered last on its own floating panel so unfocused borders never stack above it.
        if let item = focusedItem {
            let panel = focusedPanel ?? makePanel(focused: true)
            focusedPanel = panel
            let axRect = style.panelFrame(item.frame, glowRadius: glowRadius)
            let appRect = Geometry.toAX(axRect, primaryHeight: primaryHeight)
            if panel.frame != appRect { panel.setFrame(appRect, display: false) }
            if let view = panel.contentView as? BorderStrokeView {
                view.update(style: style, focused: true, glowRadius: glowRadius, force: forceStyle)
            }
            if !panel.isVisible { panel.orderFrontRegardless() }
        } else if let panel = focusedPanel, panel.isVisible {
            panel.orderOut(nil)
        }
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

    private func makePanel(focused: Bool) -> NSPanel {
        let p = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.ignoresMouseEvents = true
        p.hidesOnDeactivate = false
        p.animationBehavior = .none
        p.level = focused
            ? .floating
            : NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.normalWindow)) + BarLayout.levelBelowWindows - 1)
        p.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        p.contentView = BorderStrokeView()
        return p
    }
}

private final class BorderStrokeView: NSView {
    private let shape = CAShapeLayer()
    private let outerMask = CAShapeLayer()
    private var lastStyle: WindowBorderStyle?
    private var lastFocused: Bool?
    private var lastGlow: Double = 0
    private var lastSize: CGSize = .zero
    private var lastScale: CGFloat = 0

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = false
        shape.fillColor = nil
        outerMask.fillRule = .evenOdd
        layer?.addSublayer(shape)
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        applyScale()
    }

    private func applyScale() {
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        guard scale != lastScale else { return }
        lastScale = scale
        shape.contentsScale = scale
        outerMask.contentsScale = scale
    }

    func update(style: WindowBorderStyle, focused: Bool, glowRadius: Double, force: Bool) {
        let size = bounds.size
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        guard force || style != lastStyle || focused != lastFocused || glowRadius != lastGlow || size != lastSize || scale != lastScale else { return }
        lastStyle = style
        lastFocused = focused
        lastGlow = glowRadius
        lastSize = size
        lastScale = scale
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        shape.contentsScale = scale
        outerMask.contentsScale = scale
        let effectiveGlow = focused ? glowRadius : 0
        let geom = style.stroke(in: size, glowRadius: effectiveGlow)
        let rgb = focused ? style.focused : style.unfocused
        let cgColor = NSColor(srgbRed: rgb.r, green: rgb.g, blue: rgb.b, alpha: focused ? 0.95 : 0.55).cgColor
        shape.frame = bounds
        if geom.rect.width > 0, geom.rect.height > 0 {
            shape.path = CGPath(roundedRect: geom.rect, cornerWidth: geom.radius, cornerHeight: geom.radius, transform: nil)
        } else {
            shape.path = nil
        }
        shape.strokeColor = cgColor
        shape.lineWidth = style.width
        shape.shadowColor = effectiveGlow > 0 ? cgColor : nil
        shape.shadowOpacity = effectiveGlow > 0 ? 0.45 : 0
        shape.shadowRadius = effectiveGlow
        shape.shadowOffset = .zero
        if effectiveGlow > 0, geom.cutout.width > 0, geom.cutout.height > 0 {
            let maskPath = CGMutablePath()
            maskPath.addRect(bounds)
            maskPath.addRoundedRect(in: geom.cutout, cornerWidth: geom.cutoutRadius, cornerHeight: geom.cutoutRadius)
            outerMask.frame = bounds
            outerMask.fillColor = NSColor(srgbRed: rgb.r, green: rgb.g, blue: rgb.b, alpha: 1).cgColor
            outerMask.path = maskPath
            layer?.mask = outerMask
        } else {
            layer?.mask = nil
        }
        CATransaction.commit()
    }
}
