import AppKit
import BaneySpacesCore
import SwiftUI

/// The small panel beside System Settings that holds a draggable Polycarp row tile to drop into a Privacy list
/// (`PermissionHelper` has the rules). It never takes the keyboard or brings Polycarp forward, so System Settings stays
/// the app you're in. System Settings' frame comes from the window server's list (owner and bounds only); nothing here
/// scripts it, clicks in it or types into it.
final class DragHelper: NSObject, NSWindowDelegate {
    static let shared = DragHelper()

    private var panel: HelperPanel?
    private let view = HelperViewModel()
    private var phase: PermissionHelper.Phase = .closed
    private var permission: PermissionID?
    private var timer: Timer?
    private var lastFrame: CGRect?
    private var userMoved = false
    private var placingProgrammatically = false
    private var hiddenForPrompt = false

    /// Up, or waiting for System Settings to come up.
    var isActive: Bool { phase != .closed }

    /// A list permission's button was pressed and its pane is opening. Shows nothing until System Settings is on screen.
    func begin(for id: PermissionID) {
        guard let url = PermissionHelper.dragURL(bundleURL: Bundle.main.bundleURL) else { return }
        let os = ProcessInfo.processInfo.operatingSystemVersion
        permission = id
        userMoved = false
        hiddenForPrompt = false
        view.appURL = url
        view.done = false
        view.dragSupported = PermissionHelper.accessibilityDragSupported(major: os.majorVersion, minor: os.minorVersion)
        view.listName = PermissionHelper.accessibilityListName(major: os.majorVersion, minor: os.minorVersion)
        view.onDismiss = { [weak self] in self?.close() }
        phase = .waiting(since: Self.now)
        guard timer == nil else { return }
        let t = Timer(timeInterval: 0.2, repeats: true) { [weak self] _ in self?.tick() }
        t.tolerance = 0.05
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private static var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    func windowDidMove(_ notification: Notification) {
        if !placingProgrammatically {
            userMoved = true
        }
    }

    private func tick() {
        guard let permission else { return close() }
        let analysis = Self.inspectSettings()
        let frame = analysis.settingsFrame
        let granted = PermissionsModel.shared.readNow(permission) == .granted
        let was = phase
        phase = PermissionHelper.step(phase, now: Self.now, settings: frame, granted: granted)
        switch phase {
        case .waiting: break
        case .closed: close()
        case .showing:
            if analysis.hasBlockingSheetOrPrompt {
                hideForPrompt()
            } else if let frame {
                hiddenForPrompt = false
                place(beside: frame)
            }
        case .done:
            if case .done = was {} else {
                view.done = true
                PermissionsModel.shared.wake(force: true)
            }
            if analysis.hasBlockingSheetOrPrompt {
                hideForPrompt()
            } else if let frame {
                hiddenForPrompt = false
                place(beside: frame)
            }
        }
    }

    private func hideForPrompt() {
        guard !hiddenForPrompt else { return }
        hiddenForPrompt = true
        panel?.orderOut(nil)
    }

    private func place(beside settings: CGRect) {
        let os = ProcessInfo.processInfo.operatingSystemVersion
        let protectedMode = !PermissionHelper.accessibilityDragSupported(major: os.majorVersion, minor: os.minorVersion)
        let screens = NSScreen.screens.map(\.visibleFrame)
        let target = PermissionHelper.frame(beside: settings, screens: screens, protectedMode: protectedMode)
        let p = panel ?? makePanel()
        if !userMoved && (lastFrame != target || !p.isVisible) {
            placingProgrammatically = true
            p.setFrame(target, display: true)
            placingProgrammatically = false
            lastFrame = target
        }
        guard !p.isVisible else { return }
        let fade = Chrome.duration(0.18, .panelIn)
        p.alphaValue = fade > 0 ? 0 : 1
        // Shown without making Polycarp the active app or the panel key: System Settings keeps the keyboard.
        p.orderFrontRegardless()
        if fade > 0 {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = fade
                p.animator().alphaValue = 1
            }
        }
    }

    private func close() {
        timer?.invalidate(); timer = nil
        phase = .closed
        permission = nil
        lastFrame = nil
        userMoved = false
        hiddenForPrompt = false
        guard let p = panel, p.isVisible else { return }
        let fade = Chrome.duration(0.14, .panelOut)
        if fade > 0 {
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = fade
                p.animator().alphaValue = 0
            }, completionHandler: { [weak self] in
                guard self?.phase == .closed else { return }
                p.orderOut(nil)
            })
        } else {
            p.orderOut(nil)
        }
    }

    private func makePanel() -> HelperPanel {
        let p = HelperPanel()
        p.delegate = self
        let host = NSHostingView(rootView: HelperView(model: view))
        host.sizingOptions = []
        p.contentView = host
        panel = p
        return p
    }

    /// System Settings' main window in AppKit coordinates plus blocking sheet detection, from the window server's list.
    static func inspectSettings() -> PermissionHelper.WindowAnalysis {
        let pids = Set(NSRunningApplication.runningApplications(withBundleIdentifier: PermissionHelper.settingsBundleID).map(\.processIdentifier))
        guard !pids.isEmpty,
              let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]
        else { return PermissionHelper.WindowAnalysis(settingsFrame: nil, hasBlockingSheetOrPrompt: false) }
        let windows: [PermissionHelper.ServerWindow] = list.compactMap { w in
            guard let pid = w[kCGWindowOwnerPID as String] as? Int32,
                  let dict = w[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: dict as CFDictionary) else { return nil }
            return PermissionHelper.ServerWindow(
                pid: pid,
                layer: w[kCGWindowLayer as String] as? Int ?? 0,
                alpha: w[kCGWindowAlpha as String] as? Double ?? 1,
                bounds: bounds,
                ownerName: w[kCGWindowOwnerName as String] as? String ?? ""
            )
        }
        let raw = PermissionHelper.analyzeWindows(windows, settingsPIDs: pids, selfPID: ProcessInfo.processInfo.processIdentifier)
        guard let server = raw.settingsFrame, let main = NSScreen.screens.first else {
            return PermissionHelper.WindowAnalysis(settingsFrame: nil, hasBlockingSheetOrPrompt: raw.hasBlockingSheetOrPrompt)
        }
        return PermissionHelper.WindowAnalysis(
            settingsFrame: PermissionHelper.appKitRect(server, mainDisplayHeight: main.frame.height),
            hasBlockingSheetOrPrompt: raw.hasBlockingSheetOrPrompt
        )
    }

    /// System Settings' main window in AppKit coordinates, from the window server's list. Nil when it isn't on screen.
    static func settingsFrame() -> CGRect? {
        inspectSettings().settingsFrame
    }
}

/// Never key, never main, never brings Polycarp forward, and stays up while System Settings is the active app.
final class HelperPanel: NSPanel {
    init() {
        super.init(contentRect: NSRect(origin: .zero, size: PermissionHelper.size),
                   styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: true)
        isFloatingPanel = true
        level = .floating
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = true
        worksWhenModal = true
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isMovable = true
        isMovableByWindowBackground = true
        isReleasedWhenClosed = false
        animationBehavior = .none
        collectionBehavior = [.fullScreenAuxiliary, .transient, .ignoresCycle]
        setAccessibilityLabel("Polycarp permission helper")
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

final class HelperViewModel: ObservableObject {
    @Published var appURL: URL?
    @Published var done = false
    @Published var dragSupported = true
    @Published var listName = "Accessibility"
    var onDismiss: () -> Void = {}
}

/// The panel's content: a draggable Settings-row tile for Polycarp, one plain line, and a close control.
struct HelperView: View {
    @ObservedObject var model: HelperViewModel
    @ObservedObject private var appearance = Appearance.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 8) {
                if model.done {
                    Image(systemName: "checkmark.circle.fill")
                        .font(Chrome.font(18))
                        .foregroundStyle(Chrome.done)
                    Text(PermissionHelper.doneLine)
                        .font(Chrome.font(13, .semibold))
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Text(model.dragSupported ? PermissionHelper.instruction : "Click + in \(model.listName) and pick Polycarp")
                        .font(Chrome.font(12, .semibold))
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 4)
                Button {
                    model.onDismiss()
                } label: {
                    Image(systemName: "xmark")
                        .font(Chrome.font(10, .bold))
                        .foregroundStyle(Chrome.muted)
                        .frame(width: 20, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close permission helper")
            }

            if !model.done {
                if model.dragSupported, let url = model.appURL {
                    HStack(spacing: 8) {
                        AppTile(url: url, compact: false)
                            .frame(height: 44)
                            .accessibilityLabel("Polycarp app")
                            .accessibilityHint("Drag it into the list in System Settings")
                    }
                } else {
                    Text("Choose Polycarp in Applications, then switch it on.")
                        .font(Chrome.font(11))
                        .foregroundStyle(Chrome.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .foregroundStyle(Chrome.wash())
        .background(Chrome.shape(.settingsCallout).fill(Chrome.panel()))
        .overlay(Chrome.shape(.settingsCallout).strokeBorder(Chrome.edge(0.22), lineWidth: Chrome.width(.settingsCallout)))
        .environment(\.colorScheme, Chrome.scheme)
        .animation(reduceMotion ? nil : Chrome.ease(0.18), value: model.done)
    }
}

/// The app's tile as a drag source: looks like a System Settings list row and carries this running copy of Polycarp.
struct AppTile: NSViewRepresentable {
    let url: URL
    var compact: Bool = false
    func makeNSView(context: Context) -> AppTileView { AppTileView(url: url, compact: compact) }
    func updateNSView(_ view: AppTileView, context: Context) {
        view.url = url
        view.compact = compact
    }
}

final class AppTileView: NSView, NSDraggingSource {
    var url: URL { didSet { needsDisplay = true } }
    var compact: Bool { didSet { needsDisplay = true } }
    private var mouseDownEvent: NSEvent?
    private var dragging = false

    init(url: URL, compact: Bool = false) {
        self.url = url
        self.compact = compact
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel("Polycarp app")
    }

    required init?(coder: NSCoder) { nil }

    private var icon: NSImage { NSWorkspace.shared.icon(forFile: url.path) }

    private var appName: String {
        var name = FileManager.default.displayName(atPath: url.path)
        if name.lowercased().hasSuffix(".app") {
            name = String(name.dropLast(4))
        }
        return name.isEmpty ? "Polycarp" : name
    }

    private var isDark: Bool {
        effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        let dark = isDark
        let rect = bounds.insetBy(dx: 0.5, dy: 0.5)
        let radius: CGFloat = compact ? 7 : 9
        let pill = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
        NSColor(white: dark ? 0.20 : 0.92, alpha: 1).setFill()
        pill.fill()
        NSColor(white: dark ? 1.0 : 0.0, alpha: dark ? 0.14 : 0.12).setStroke()
        pill.lineWidth = 1
        pill.stroke()

        let iconSize: CGFloat = compact ? 22 : 30
        let iconY = floor((bounds.height - iconSize) / 2)
        icon.draw(in: NSRect(x: compact ? 8 : 10, y: iconY, width: iconSize, height: iconSize))

        let titleAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: compact ? 12 : 13, weight: .semibold),
            .foregroundColor: NSColor(white: dark ? 0.95 : 0.12, alpha: 1),
        ]
        let nameStr = appName as NSString
        let nameSize = nameStr.size(withAttributes: titleAttrs)
        let textX: CGFloat = compact ? 36 : 48
        let textY = floor((bounds.height - nameSize.height) / 2)
        nameStr.draw(at: NSPoint(x: textX, y: textY), withAttributes: titleAttrs)

        let hintAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 11, weight: .medium),
            .foregroundColor: NSColor(white: dark ? 0.68 : 0.42, alpha: 1),
        ]
        let hint = "Drag" as NSString
        let hintSize = hint.size(withAttributes: hintAttrs)
        let hintX = bounds.width - hintSize.width - (compact ? 10 : 12)
        if hintX > textX + nameSize.width + 8 {
            hint.draw(at: NSPoint(x: hintX, y: floor((bounds.height - hintSize.height) / 2)), withAttributes: hintAttrs)
        }
    }

    // A click in the panel goes to the tile without bringing Polycarp forward first.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }

    override func mouseDown(with event: NSEvent) {
        dragging = false
        mouseDownEvent = event
    }

    override func mouseDragged(with event: NSEvent) {
        guard !dragging, let down = mouseDownEvent else { return }
        let dx = event.locationInWindow.x - down.locationInWindow.x
        let dy = event.locationInWindow.y - down.locationInWindow.y
        guard hypot(dx, dy) >= 3 else { return }
        dragging = true
        let item = NSDraggingItem(pasteboardWriter: url as NSURL)
        let snapshot = renderedSnapshot() ?? icon
        item.setDraggingFrame(bounds, contents: snapshot)
        let session = beginDraggingSession(with: [item], event: down, source: self)
        session.animatesToStartingPositionsOnCancelOrFail = true
        session.draggingFormation = .none
        mouseDownEvent = nil
    }

    private func renderedSnapshot() -> NSImage? {
        guard let rep = bitmapImageRepForCachingDisplay(in: bounds) else { return nil }
        cacheDisplay(in: bounds, to: rep)
        let img = NSImage(size: bounds.size)
        img.addRepresentation(rep)
        return img
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .outsideApplication ? [.copy, .link, .generic] : []
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        dragging = false
    }
}
