import AppKit
import BaneySpacesCore
import SwiftUI

/// Where a dragged tiled window would go: a line in the theme's focused border color around that place, a subtle wash
/// inside, and a quiet pill naming the action (Swap, Split, Edge, Join Tab Group, Float, or live resize readout).
/// Takes no clicks and no focus.
final class TilingOutline {
    enum Mode: Equatable {
        case drop(TileDropIntent)
        case resize(width: Int, height: Int, share: Int?)
    }

    private var panel: NSPanel?
    private(set) var frame: CGRect?
    private var mode: Mode?

    /// Shows it around `target`, in Accessibility coordinates.
    func show(_ target: CGRect) {
        show(TileDropTarget(frame: target, intent: .swap))
    }

    /// Shows an intent-aware drop preview around `target.frame`.
    func show(_ target: TileDropTarget) {
        present(target.frame, mode: .drop(target.intent))
    }

    /// Shows a live resize frame and dimension pill while dragging a tile edge.
    func showResize(_ current: CGRect, area: CGRect?) {
        let share = area.flatMap { $0.width > 0 ? Int(((current.width / $0.width) * 100).rounded()) : nil }
        present(current, mode: .resize(width: Int(current.width.rounded()), height: Int(current.height.rounded()), share: share))
    }

    private func present(_ target: CGRect, mode nextMode: Mode) {
        guard (target != frame || nextMode != mode), let screen = NSScreen.screens.first else { return }
        let first = frame == nil
        let modeChanged = mode != nextMode
        frame = target
        mode = nextMode
        let p = panel ?? makePanel()
        panel = p
        let to = Geometry.toAX(target, primaryHeight: screen.frame.height)
        if first || modeChanged {
            (p.contentView as? NSHostingView<TilingOutlineView>)?.rootView = TilingOutlineView(mode: nextMode)
        }
        if first {
            p.setFrame(to, display: true)
            p.alphaValue = 0
            p.orderFrontRegardless()
        }
        let liveTrack: Bool = {
            switch nextMode {
            case .resize, .drop(.float): return true
            case .drop: return false
            }
        }()
        if liveTrack {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = .zero
                p.animator().alphaValue = 1
            }
            if !first { p.setFrame(to, display: true) }
            return
        }
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = Chrome.duration(0.12, first ? .panelIn : .row)
            p.animator().alphaValue = 1
            if !first { p.animator().setFrame(to, display: true) }
        }
    }

    func hide() {
        guard frame != nil, let p = panel else { return }
        frame = nil
        mode = nil
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = Chrome.duration(0.12, .panelOut)
            p.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            if self?.frame == nil { p.orderOut(nil) }
        })
    }

    private func makePanel() -> NSPanel {
        let p = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.ignoresMouseEvents = true
        p.level = .floating
        p.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        let view = NSHostingView(rootView: TilingOutlineView(mode: .drop(.swap)))
        view.sizingOptions = []
        p.contentView = view
        return p
    }
}

/// Read each time it comes up, so a theme or a sheet changed since the last drag shows.
struct TilingOutlineView: View {
    var mode: TilingOutline.Mode = .drop(.swap)
    @ObservedObject private var appearance = Appearance.shared
    @ObservedObject private var styles = Styles.shared

    private var style: ComputedStyle {
        let line = WindowBorderStyle(Chrome.look)
        let color = StyleColor(line.focused)
        var s = styles.book.outline
        let fillAlpha: Double = {
            switch mode {
            case .drop(.float): return 0.06
            case .resize: return 0.04
            case .drop: return 0.14
            }
        }()
        s.background = s.background ?? .color(StyleColor(line.focused, alpha: fillAlpha))
        s.border = s.border ?? .solid(width: line.width, color: color)
        s.borderRadius = s.borderRadius ?? line.radius
        return s
    }

    private var badge: (symbol: String, title: String) {
        switch mode {
        case .drop(.swap): ("arrow.left.arrow.right", "Swap")
        case .drop(.split(.left)): ("rectangle.lefthalf.inset.filled", "Split Left")
        case .drop(.split(.right)): ("rectangle.righthalf.inset.filled", "Split Right")
        case .drop(.split(.up)): ("rectangle.tophalf.inset.filled", "Split Top")
        case .drop(.split(.down)): ("rectangle.bottomhalf.inset.filled", "Split Bottom")
        case .drop(.edge(.left)): ("sidebar.left", "Full Left")
        case .drop(.edge(.right)): ("sidebar.right", "Full Right")
        case .drop(.edge(.up)): ("menubar.rectangle", "Full Top")
        case .drop(.edge(.down)): ("dock.rectangle", "Full Bottom")
        case .drop(.joinGroup): ("rectangle.stack", "Join Tab Group")
        case .drop(.acrossDisplay): ("display.2", "Move to Display")
        case .drop(.float): ("macwindow.on.rectangle", "Release to Float")
        case let .resize(w, h, share):
            if let share { ("arrow.left.and.right", "\(w) × \(h) · \(share)%") }
            else { ("arrow.left.and.right", "\(w) × \(h)") }
        }
    }

    var body: some View {
        ZStack {
            Color.clear.modifier(StyledBox(style: style))
            HStack(spacing: 6) {
                Image(systemName: badge.symbol).font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Chrome.accent)
                Text(badge.title).font(Chrome.font(12, .semibold)).monospacedDigit()
                    .foregroundStyle(Chrome.wash())
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(PanelBackground(surface: .hudPanel, style: styles.book.hud.panel))
        }
        .environment(\.colorScheme, Chrome.scheme)
    }
}
