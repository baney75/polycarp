import AppKit
import BaneySpacesCore

/// What tiling takes from Spaces: the window list of the last scan, with where the window server has each window now.
/// Nothing here asks an app.
extension Spaces {
    struct TilingView {
        var facts: [TilingFacts]
        var windows: [WindowID: Window]
        var shown: [Int: TilingShot.Place]
        var focused: WindowID?
        var displays: [CGRect]
    }

    /// The workspaces in sight, one for each display.
    var shownWorkspaces: [Int] { model.shown.isEmpty ? [model.current] : Array(model.shown.values) }

    /// R-TS12.4: the probe's area, left of every display, the size of the main display's tiling area.
    func probeArea(_ displays: [(key: DisplayKey, frame: CGRect, visible: CGRect)] = Windows.displays(), bar: (DisplayKey) -> CGFloat) -> CGRect? {
        guard let d = displays.first else { return nil }
        return TilingProbe.area(screens: displays.map(\.frame), usable: TilingRead.area(frame: d.frame, visible: d.visible, bar: bar(d.key)))
    }

    /// The displays' frames, for a command that goes to another one.
    static func displayFrames() -> [DisplayKey: CGRect] {
        Dictionary(Windows.displays().map { ($0.key, $0.frame) }, uniquingKeysWith: { a, _ in a })
    }

    /// Nil while windows on the target workspace are moving: a switch before `done`, or displays that just changed.
    func tilingView(bar: (DisplayKey) -> CGFloat) -> TilingView? {
        guard active, !switching || parking, !displaysSettling else { return nil }
        let displays = Windows.displays()
        var shown: [Int: TilingShot.Place] = [:]
        for (i, d) in displays.enumerated() {
            guard let n = model.shown.isEmpty ? (i == 0 ? model.current : nil) : model.shown[d.key] else { continue }
            shown[n] = .init(display: d.key, area: TilingRead.area(frame: d.frame, visible: d.visible, bar: bar(d.key)))
        }
        // A probe's workspace is in sight off screen, with its helpers' windows alone (spec/tiling-speed.md R-TS12.5).
        if let p = probe, let area = probeArea(displays, bar: bar) { shown[p.workspace] = .init(display: TilingProbe.display, area: area) }
        var mine: [WindowID: Window] = [:]
        var inSight = Set<WindowID>()
        for (id, n) in model.home {
            guard let w = window(id), w.temporaryForTiling != true else { continue }
            mine[id] = w
            if shown[n] != nil, n != probe?.workspace || probe?.pids.contains(w.pid) == true { inSight.insert(id) }
        }
        guard let places = WindowMoves.places(of: inSight) else { return nil }
        let full = Windows.fullScreenFrames()
        var facts: [TilingFacts] = []
        for (id, n) in model.home {
            guard let w = mine[id] else { continue }
            var f = TilingFacts(id: id, pid: w.pid, bundle: "", workspace: n, frame: places[id]?.bounds)
            f.onScreen = places[id]?.onScreen ?? false
            f.minimized = minimizedJustNow(id) || !f.onScreen && isMinimized(id)
            f.over = model.isScratch(id) ? .scratchpad : model.pinned.contains(id) ? .pinned : nil
            f.parked = !inSight.contains(id) || isParked(id)
            if let frame = f.frame {
                f.filled = filledHere(id, frame: frame)
                f.screenSized = full.contains { TilingEngine.near($0, frame) }
            }
            if let scanned = scannedTiling[id] {
                f.answer = TilingAnswer(resizable: scanned.resizable, fullScreen: f.screenSized && scanned.fullScreen, screenSized: f.screenSized)
            }
            facts.append(f)
        }
        return TilingView(facts: facts, windows: mine, shown: shown, focused: model.lastFocused[model.current],
                          displays: displays.map(\.frame))
    }
}

extension WindowMoves {
    struct Place {
        let bounds: CGRect
        let onScreen: Bool
    }

    /// `bounds(of:)`, with whether each window is drawn on the desktop macOS shows now.
    static func places(of ids: Set<WindowID>, read: Read = CGWindowListCreateDescriptionFromArray) -> [WindowID: Place]? {
        describe(ids, read: read) { _, shown, bounds in Place(bounds: bounds, onScreen: shown) }
    }
}
