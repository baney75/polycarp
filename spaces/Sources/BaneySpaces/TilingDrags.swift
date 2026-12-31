import AppKit
import BaneySpacesCore

/// Drags and pulled edges of tiled windows: the outline while the button is down, and the layout once the window has been
/// let go and holds still. Nothing is written while the button is down or the window still moves.
extension Tiling {
    /// Whether a drag of this window is tiling's to end: the title bar rescue leaves it alone.
    func holds(_ id: WindowID) -> Bool { drag?.window == id && drag?.phase != .still }

    /// A window's button went down. Any drag before it is over.
    func pressed(_ id: WindowID?, frame: CGRect?) {
        endDrag()
        if let id { cancelConfirmation(id) }
        guard let id, let frame, spaces.shownWorkspaces.contains(where: engine.options.tiles), engine.tile(of: id) != nil else { return }
        drag = TilingDrag(window: id, press: frame)
    }

    /// The button is still down. `frame` is nil while the overview has the window.
    func held(_ id: WindowID, frame: CGRect?, at point: CGPoint) {
        guard drag?.window == id, !dragLetGo else { return }
        let was = drag?.phase
        drag?.saw(frame)
        guard let d = drag, d.phase != .still else { return }
        if d.phase == .resizing {
            guard let frame, !d.cancelled else { return outline.hide() }
            if was != .resizing { watchEscape() }
            let area = spaces.model.workspace(of: id).flatMap { spaces.model.display(showing: $0) }
                .flatMap { Spaces.displayFrames()[$0] }
            outline.showResize(frame, area: area)
            return
        }
        if was != .moving { watchEscape(); drawStrips() }
        preview(at: point, flags: NSEvent.modifierFlags)
    }

    private func preview(at point: CGPoint, flags: NSEvent.ModifierFlags) {
        guard !dragLetGo, drag?.phase == .moving, let id = drag?.window else { return }
        let modifier = SurfacesStore.shared.current.tiling.floatModifier
        guard let target = drag?.preview(modifier, flags: flags, drop: engine.dropTarget(id, at: point))
        else { return outline.hide() }
        outline.show(target)
    }

    func letGo(_ id: WindowID, at point: CGPoint?, taken: Bool) {
        outline.hide()
        guard let d = drag, d.window == id, !dragLetGo else { return }
        let frames = Spaces.displayFrames()
        let under = point.flatMap { p in frames.first { $0.value.contains(p) }?.key }
        let home = spaces.model.workspace(of: id).flatMap { spaces.model.display(showing: $0) }
        let end = d.release(at: point, floating: floatKeyDown(NSEvent.modifierFlags), taken: taken, under: under, home: home)
        guard end != .nothing else { return endDrag() }
        let at = Self.uptime
        dragLetGo = true
        stopEscape()
        dragTimer = Timer.scheduledTimer(withTimeInterval: 0.01, repeats: true) { [weak self] timer in
            guard let self, self.dragTimer === timer else { return timer.invalidate() }
            let now = TopDragWatcher.bounds(of: id)
            guard self.drag?.settled(now) ?? true else { return }
            self.endDrag()
            self.finish(end, id, now, from: d.press, at: at)
        }
    }

    private func finish(_ end: TilingDrag.Release, _ id: WindowID, _ now: CGRect?, from press: CGRect, at: Double) {
        switch end {
        case .nothing: return
        case .back: engine.touched(id)
        case .float: engine.setFloating(id, true)
        case .drop(let p):
            // Timed from the let-go (R-TS10).
            if engine.drop(id, on: p), let n = spaces.model.workspace(of: id) { action(.move, how: "drag", at: at, workspace: n) }
        case .resize: if let now { engine.resized(id, to: now, from: press) } else { engine.touched(id) }
        case .across(let display, let p):
            engine.touched(id)
            engine.lands(id, at: p)
            if !spaces.send(id, to: display, placing: false) { Trace.log("tiling: window=\(id) let go over another display stays") }
        }
        changed()
        look()
    }

    private func endDrag() {
        dragTimer?.invalidate()
        dragTimer = nil
        dragLetGo = false
        drag = nil
        outline.hide()
        stopEscape()
        drawStrips()
    }

    private func floatKeyDown(_ flags: NSEvent.ModifierFlags) -> Bool {
        drag?.wantsFloat(SurfacesStore.shared.current.tiling.floatModifier, flags: flags) == true
    }

    /// Record shortcuts even while the pointer is still between two drag samples.
    private func watchEscape() {
        guard escape == nil else { return }
        escape = NSEvent.addGlobalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { [weak self] e in
            guard e.type == .keyDown, e.keyCode == 53 else {
                self?.preview(at: TopDragWatcher.cursor, flags: e.modifierFlags)
                return
            }
            self?.drag?.cancelled = true
            self?.outline.hide()
        }
    }

    private func stopEscape() {
        if let escape { NSEvent.removeMonitor(escape) }
        escape = nil
    }
}
