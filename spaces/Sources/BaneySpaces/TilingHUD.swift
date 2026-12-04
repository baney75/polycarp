import AppKit
import BaneySpacesCore
import SwiftUI

/// Brief, non-activating confirmation pill for keyboard and bar tiling actions (style cycle, toggle, monocle, zoom,
/// float, balance, flip, promote, group, pin). Never steals focus or clicks, and skips motion under Reduce Motion.
final class TilingHUD {
    enum Content: Equatable {
        case style(TileStyle)
        case badge(symbol: String, title: String)
    }

    private var panel: NSPanel?
    private var hideWork: DispatchWorkItem?
    private var generation = 0

    func show(_ content: Content, on display: DisplayKey? = nil) {
        generation &+= 1
        let gen = generation
        hideWork?.cancel()
        let p = panel ?? makePanel(content: content)
        panel = p
        let size: CGSize
        if let host = p.contentView as? NSHostingView<TilingHUDView> {
            host.rootView = TilingHUDView(content: content)
            host.layoutSubtreeIfNeeded()
            size = host.fittingSize
        } else {
            size = p.frame.size
        }
        if let screen = display.flatMap(Windows.screen(for:))
            ?? NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main {
            let origin = NSPoint(x: screen.frame.midX - size.width / 2, y: screen.frame.minY + screen.frame.height * 0.12)
            p.setFrame(NSRect(origin: origin, size: size), display: true)
        } else {
            p.setContentSize(size)
        }
        // Cancel any in-flight fade-out animation before showing again.
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = .zero
            p.animator().alphaValue = 1
        }
        p.orderFrontRegardless()
        let work = DispatchWorkItem { [weak self, weak p] in
            guard let self, self.generation == gen, let p else { return }
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = Chrome.duration(0.16, .panelOut)
                p.animator().alphaValue = 0
            }, completionHandler: { [weak self, weak p] in
                if self?.generation == gen { p?.orderOut(nil) }
            })
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.7, execute: work)
    }

    private func makePanel(content: Content) -> NSPanel {
        let host = NSHostingView(rootView: TilingHUDView(content: content))
        host.sizingOptions = []
        let p = NSPanel(contentRect: NSRect(origin: .zero, size: host.fittingSize),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.ignoresMouseEvents = true
        p.level = .statusBar
        p.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        p.contentView = host
        return p
    }
}

private struct TilingHUDView: View {
    let content: TilingHUD.Content
    @ObservedObject private var appearance = Appearance.shared
    @ObservedObject private var styles = Styles.shared

    var body: some View {
        Group {
            switch content {
            case .style(let active):
                HStack(spacing: 6) {
                    ForEach(TileStyle.allCases, id: \.self) { style in
                        let on = style == active
                        HStack(spacing: 4) {
                            Image(systemName: Self.symbol(for: style)).font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(on ? Chrome.accent : Chrome.muted)
                            if on {
                                Text(Self.label(for: style)).font(Chrome.font(12, .semibold))
                                    .foregroundStyle(Chrome.wash())
                            }
                        }
                        .padding(.horizontal, on ? 8 : 6)
                        .padding(.vertical, 5)
                        .background(Chrome.shape(.hudCell).fill(on ? Chrome.lit(Chrome.accent, 0.24) : Color.clear))
                    }
                }
            case let .badge(symbol, title):
                HStack(spacing: 8) {
                    Image(systemName: symbol).font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Chrome.accent)
                    Text(title).font(Chrome.font(12, .semibold))
                        .foregroundStyle(Chrome.wash())
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(PanelBackground(surface: .hudPanel, style: styles.book.hud.panel))
        .environment(\.colorScheme, Chrome.scheme)
    }

    private static func label(for style: TileStyle) -> String {
        switch style {
        case .dwindle: "Dwindle"
        case .columns: "Columns"
        case .main: "Main"
        case .scrolling: "Scroll"
        case .floating: "Float"
        }
    }

    private static func symbol(for style: TileStyle) -> String {
        switch style {
        case .dwindle: "square.split.2x2"
        case .columns: "rectangle.split.3x1"
        case .main: "rectangle.leftthird.inset.filled"
        case .scrolling: "rectangle.split.3x1.fill"
        case .floating: "macwindow.on.rectangle"
        }
    }
}
