import AppKit
import BaneySpacesCore
import SwiftUI

/// The strips of tabs above the groups in sight, a small panel for each. They lie under every window, so one that floats
/// covers them, and take no focus: a click on a tab goes to its window.
final class TilingStrips {
    typealias Tab = TilingTabs.Tab
    typealias Strip = TilingTabs.Drawn

    private var panels: [NSPanel] = []
    private var shown: [Strip] = []
    private var lastFocused: WindowID?

    /// Shows these and no others; `pick` is told which tab was clicked.
    func show(_ strips: [Strip], focused: WindowID? = nil, pick: @escaping (WindowID) -> Void) {
        guard (strips != shown || focused != lastFocused), let screen = NSScreen.screens.first else { return }
        for (i, s) in strips.enumerated() {
            if i == panels.count { panels.append(makePanel()) }
            let p = panels[i]
            let old = shown.indices.contains(i) ? shown[i] : nil
            let groupFocused = focused.map { id in s.tabs.contains { $0.id == id } } ?? false
            let oldFocused = lastFocused.map { id in old?.tabs.contains { $0.id == id } ?? false } ?? false
            if old?.tabs != s.tabs || groupFocused != oldFocused {
                (p.contentView as? StripHost)?.rootView = TilingStripView(tabs: s.tabs, groupFocused: groupFocused, pick: pick)
            }
            if old?.frame != s.frame { p.setFrame(Geometry.toAX(s.frame, primaryHeight: screen.frame.height), display: true) }
            if !p.isVisible { p.orderFrontRegardless() }
        }
        for p in panels.dropFirst(strips.count) { p.orderOut(nil) }
        shown = strips
        lastFocused = focused
    }

    private func makePanel() -> NSPanel {
        let p = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.hidesOnDeactivate = false
        p.animationBehavior = .none
        // One under the bar, whose level is how tiling tells the bar's own windows.
        p.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.normalWindow)) + BarLayout.levelBelowWindows - 1)
        p.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        let view = StripHost(rootView: TilingStripView(tabs: [], groupFocused: false, pick: { _ in }))
        view.sizingOptions = []
        p.contentView = view
        return p
    }
}

/// A click counts though another app is in front.
private final class StripHost: NSHostingView<TilingStripView> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

private struct TilingStripView: View {
    let tabs: [TilingStrips.Tab]
    let groupFocused: Bool
    let pick: (WindowID) -> Void
    @ObservedObject private var appearance = Appearance.shared
    @State private var hovered: WindowID?

    var body: some View {
        let indicator = BarWorkspaces.marker(Chrome.spec.indicator)
        HStack(spacing: 3) {
            ForEach(tabs) { tab in
                let active = tab.front
                let isHovered = hovered == tab.id
                let blockActive = active && groupFocused && indicator == .block
                Button { pick(tab.id) } label: {
                    HStack(spacing: 6) {
                        if let icon = NSRunningApplication(processIdentifier: tab.pid)?.icon {
                            Image(nsImage: icon).resizable().frame(width: 14, height: 14)
                                .opacity(active || isHovered ? 1 : 0.72)
                        }
                        Text(tab.title).font(Chrome.font(11, active ? .semibold : .medium)).lineLimit(1).truncationMode(.middle)
                            .foregroundStyle(blockActive ? Chrome.onAccent : Chrome.wash(active ? (groupFocused ? 1 : 0.85) : (isHovered ? 0.9 : 0.62)))
                    }
                    .padding(.horizontal, 8)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(tabFill(active: active, hovered: isHovered, indicator: indicator))
                    .overlay(alignment: .bottom) {
                        if active, indicator == .underline {
                            Capsule().fill(groupFocused ? Chrome.accent : Chrome.wash(0.45))
                                .frame(height: max(2, Chrome.width(.overviewChip, focused: groupFocused)))
                                .padding(.horizontal, 10)
                        }
                    }
                    .overlay(Chrome.shape(.overviewChip).strokeBorder(
                        active && groupFocused ? Chrome.focusEdge(Chrome.accent) : Chrome.edge(active ? 0.18 : 0.08),
                        lineWidth: Chrome.width(.overviewChip, focused: active && groupFocused)))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .background { PointerArea { inside in if inside { hovered = tab.id } else if hovered == tab.id { hovered = nil } } }
                .accessibilityLabel(tab.title)
                .accessibilityAddTraits(active ? [.isButton, .isSelected] : .isButton)
            }
        }
        .padding(2)
        .background(Chrome.shape(.overviewChip).fill(Chrome.panel(0.92)))
        .overlay(Chrome.shape(.overviewChip).strokeBorder(groupFocused ? Chrome.edge(0.22) : Chrome.edge(0.1),
                                                          lineWidth: Chrome.width(.overviewChip, focused: false)))
        .environment(\.colorScheme, Chrome.scheme)
    }

    @ViewBuilder private func tabFill(active: Bool, hovered: Bool, indicator: BarWorkspaces.Marker) -> some View {
        if active {
            switch indicator {
            case .block:
                Chrome.shape(.overviewChip).fill(groupFocused ? Chrome.accent : Chrome.cell(0.16))
            case .underline:
                Chrome.shape(.overviewChip).fill(Chrome.cell(groupFocused ? 0.14 : 0.08))
            case .pill:
                Chrome.shape(.overviewChip).fill(groupFocused ? Chrome.lit(Chrome.accent, 0.28) : Chrome.cell(0.14))
            }
        } else if hovered {
            Chrome.shape(.overviewChip).fill(Chrome.cell(0.1))
        } else {
            Color.clear
        }
    }
}

extension Tiling {
    /// Draws the strips of the workspaces in sight. One on the move has none until it is let go.
    func drawStrips(focused overrideFocused: WindowID? = nil) {
        let moving = drag.flatMap { $0.phase == .moving ? $0.window : nil }
        let tabs = spaces.active ? spaces.shownWorkspaces.sorted().flatMap(engine.tabs) : []
        guard !tabs.isEmpty || strips != nil else { return }
        if strips == nil { strips = TilingStrips() }
        // Asked only while there are strips: the window list is no small call.
        let onScreen = tabs.isEmpty ? [] : Windows.onScreenIDs()
        let focused = overrideFocused ?? spaces.front() ?? spaces.model.lastFocused[spaces.model.current]
        strips?.show(TilingTabs.drawn(tabs, moving: moving, onScreen: onScreen) { id in
            let pid = spaces.window(id)?.pid ?? 0
            return (spaces.title(of: id), NSRunningApplication(processIdentifier: pid)?.localizedName ?? "", pid)
        }, focused: focused) { [weak self] id in
            guard let self, let n = self.spaces.model.workspace(of: id) else { return }
            self.engine.focused(id)
            self.drawStrips(focused: id)
            self.spaces.focus(id, on: n, announce: false)
        }
    }
}
