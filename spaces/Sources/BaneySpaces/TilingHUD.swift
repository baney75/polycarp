import AppKit
import BaneySpacesCore
import SwiftUI

/// Brief, non-activating confirmation pill for keyboard and bar tiling actions (style cycle, toggle, monocle, float,
/// balance, flip, group, pin). Never steals focus or clicks, and skips motion under Reduce Motion.
final class TilingHUD {
    enum Content: Equatable {
        case style(TileStyle)
        case badge(symbol: String, title: String)
    }

    private var panel: NSPanel?
    private var hideWork: DispatchWorkItem?
    private let model = TilingHUDModel()

    func show(_ content: Content, on display: DisplayKey? = nil) {
        model.content = content
        let p = panel ?? makePanel()
        panel = p
        if let host = p.contentView { host.layoutSubtreeIfNeeded(); p.setContentSize(host.fittingSize) }
        if let screen = display.flatMap(Windows.screen(for:))
            ?? NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main {
            let size = p.frame.size
            p.setFrameOrigin(NSPoint(x: screen.frame.midX - size.width / 2, y: screen.frame.minY + screen.frame.height * 0.12))
        }
        hideWork?.cancel()
        p.alphaValue = 1
        p.orderFrontRegardless()
        let work = DispatchWorkItem { [weak p] in
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = Chrome.duration(0.16, .panelOut)
                p?.animator().alphaValue = 0
            }
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.7, execute: work)
    }

    private func makePanel() -> NSPanel {
        let host = NSHostingView(rootView: TilingHUDView(model: model))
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

private final class TilingHUDModel: ObservableObject {
    @Published var content: TilingHUD.Content = .style(.dwindle)
}

private struct TilingHUDView: View {
    @ObservedObject var model: TilingHUDModel
    @ObservedObject private var appearance = Appearance.shared
    @ObservedObject private var styles = Styles.shared

    var body: some View {
        Group {
            switch model.content {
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
