import Foundation

/// A capture editor is a guest above the tiles. Never insert it into window order or a layout.
public enum TemporaryPanel {
    public static let bundle = "com.baney.yapshot"

    /// AppKit can announce a window before populating its role, subrole or title.
    public static func identifyingText(_ value: String?) -> String? {
        guard let value, value.contains(where: { !$0.isWhitespace }) else { return nil }
        return value
    }

    public static func isEditor(owner: String?, title: String) -> Bool {
        guard owner == bundle else { return false }
        return title == "Capture & Redact" ||
            title.range(of: #"^Yapshot [0-9]{4}-[0-9]{2}-[0-9]{2} at [0-9]{2}\.[0-9]{2}\.[0-9]{2}( [0-9]+)?$"#,
                        options: .regularExpression) != nil
    }

    public static func center(_ frame: CGRect, areas: [CGRect]) -> CGPoint? {
        guard !frame.isEmpty, let area = areas.filter({ $0.intersects(frame) }).max(by: {
            $0.intersection(frame).area < $1.intersection(frame).area
        }) else { return nil }
        return CGPoint(x: (area.minX + max(0, (area.width - frame.width) / 2)).rounded(),
                       y: (area.minY + max(0, (area.height - frame.height) / 2)).rounded())
    }

    public static func ordinaryChildren<Child>(_ children: [Child], role: (Child) -> String?) -> Bool {
        children.allSatisfy { child in
            guard let role = role(child) else { return false }
            return role != "AXSheet" && role != "AXWindow"
        }
    }

    /// Layer zero is global across displays. Retain unknown geometry as a blocker.
    public static func covering(_ id: WindowID, stack: [WindowID], bounds: [WindowID: CGRect]) -> [WindowID] {
        guard let index = stack.firstIndex(of: id), let frame = bounds[id], !frame.isEmpty else { return [] }
        return stack[..<index].filter { other in
            guard let otherFrame = bounds[other], !otherFrame.isEmpty else { return true }
            return frame.intersects(otherFrame)
        } + [id]
    }

    /// Check every covering tile, but the focused window only once per app. Either can have a sheet.
    public static func mayRaise<Element>(_ id: WindowID, stack: [WindowID], tile: (WindowID) -> (Int32, Element)?,
                                        focus: (Int32) -> Element?, ordinary: (Element) -> Bool) -> Bool {
        guard let index = stack.firstIndex(of: id), index > 0 else { return false }
        var checked = Set<Int32>()
        for window in stack[..<index] {
            guard let (pid, element) = tile(window), ordinary(element) else { return false }
            if checked.insert(pid).inserted {
                guard let focused = focus(pid), ordinary(focused) else { return false }
            }
        }
        return true
    }

    /// One instance per editor lifetime, used only on the serial presentation queue.
    /// An inspection arriving during a successful write cannot undo the acknowledgement.
    public final class Placement {
        private let lifetime = WriteGate()
        public var valid: Bool { lifetime.open(0) }
        fileprivate func cancel() { lifetime.cut() }
        private var centered = false
        public func centerOnce(_ write: () -> Bool) {
            if valid && !centered { centered = write() }
        }
    }

    /// Main-thread observer state. A switch blocks rediscovery by activation alone, even
    /// when the first lookup has not yet identified its editor.
    public final class Session<Element> {
        private let same: (Element, Element) -> Bool
        private let gate = WriteGate()
        private var placements: [(element: Element, placement: Placement)] = []
        private var pending: [Element] = []
        private var watched: [Element] = []
        // A stale owner snapshot may still list a window after its removal.
        private var retired: [(element: Element, pass: Int)] = []
        private enum Discovery { case startup, retired, dismissed }
        private var discovery = Discovery.startup
        private var blocked: Bool { discovery != .startup }
        private enum Phase { case idle, inspecting, presented }
        private var phase = Phase.idle
        // A missing window may have closed or minimized. Keep its identity until
        // AX confirms the reason, another editor takes focus or a tap consumes it.
        private enum Front {
            case visible(Element)
            case closed(Element, at: Double, inferred: Bool)
            case consumed(Element)

            var element: Element {
                switch self {
                case .visible(let e), .closed(let e, _, _), .consumed(let e): return e
                }
            }
        }
        private var front: Front?

        // A new owner snapshot is not a new editor. Toasts can trigger many
        // inspections between the first switch and the editor's destruction.
        private func consumed(_ element: Element) -> Bool {
            guard case let .consumed(prior) = front else { return false }
            return same(prior, element)
        }

        public init(same: @escaping (Element, Element) -> Bool) { self.same = same }
        public var holding: Bool { !placements.isEmpty }
        public func watches(_ element: Element) -> Bool { watched.contains { same($0, element) } }

        public func clear(restart: Bool = false) {
            gate.cut()
            discovery = restart ? .startup : .dismissed
            phase = .idle
            placements.removeAll()
            pending.removeAll()
            watched.removeAll()
            retired.removeAll()
            front = nil
        }

        /// A focus note from the owner may simply precede the editor's destruction.
        /// Wait for the new window list before treating it as a different choice.
        @discardableResult
        public func focusChanged(owner: Bool = true) -> Inspection? {
            if !owner { front = nil }
            return owner || holding ? begin() : nil
        }

        public func opened(_ element: Element) {
            // Restore can reuse the same AX identity. A duplicate creation
            // while this placement is alive must not reset the first tap.
            if consumed(element), !placements.contains(where: { same($0.element, element) }) { front = nil }
            retired.removeAll { same($0.element, element) }
            remember(element)
        }

        private func remember(_ element: Element) {
            if !pending.contains(where: { same($0, element) }) { pending.append(element) }
        }

        /// A complete observation can retire missing editors. An incomplete one can
        /// still place verified editors, without losing a drag or classifying a toast.
        public func observed(visible: [Element]?, editors: [Element], for lookup: Inspection,
                             unresolved: [Element] = [], minimized: [Element] = [],
                             focused: Element? = nil, at time: Double = ProcessInfo.processInfo.systemUptime)
            -> [(index: Int, placement: Placement)]? {
            guard lookup.valid else { return nil }
            phase = .idle
            guard let visible else { return nil }
            func shown(_ e: Element) -> Bool { visible.contains { same(e, $0) } }
            func unknown(_ e: Element) -> Bool { unresolved.contains { same(e, $0) } }
            func minimizedNow(_ e: Element) -> Bool { minimized.contains { same(e, $0) } }
            func known(_ e: Element) -> Bool { editors.contains { same(e, $0) } }
            retired.removeAll { old in
                old.pass != lookup.pass && !shown(old.element) && !unknown(old.element) && !known(old.element)
            }
            func removed(_ e: Element) -> Bool { retired.contains { same($0.element, e) } }
            // Existing windows at startup never sent a creation note. After a
            // workspace clear, only a genuine open or restore can qualify one.
            if discovery != .dismissed {
                for element in unresolved where !removed(element) { remember(element) }
            }
            switch front {
            case let .visible(prior) where !unknown(prior) && !known(prior):
                front = minimizedNow(prior) ? nil : .closed(prior, at: time, inferred: true)
            case let .closed(prior, _, true) where minimizedNow(prior):
                front = nil
            default: break
            }
            placements.removeAll { old in
                guard !unknown(old.element), !known(old.element) else { return false }
                old.placement.cancel()
                return true
            }
            // A restore notification can precede the AX flag change. Keep only
            // already pending editors eligible. A clear or minimize still wins.
            pending.removeAll { shown($0) && !unknown($0) && !known($0) && !minimizedNow($0) }
            watched.removeAll()
            guard let top = visible.first else { return nil }
            // Stacking alone cannot tell a nonactivating toast from a focus choice.
            let confirmed = focused.flatMap { shown($0) && !removed($0) && !minimizedNow($0) ? $0 : nil }
            if let confirmed, !consumed(confirmed) {
                // A visible focus choice ends the previous close fallback, even for
                // an incomplete or dismissed window. Preserve an existing editor.
                front = placements.first { same($0.element, confirmed) }.map { .visible($0.element) }
            }
            let accepted = editors.enumerated().compactMap { index, element -> (Int, Placement)? in
                let foremost = same(confirmed ?? top, element)
                guard let placement = accept(element, foremost: foremost, for: lookup) else { return nil }
                return (index, placement)
            }
            // Watch the editors and owner surfaces above them. A nonactivating
            // toast can uncover an ordinary tile without changing focus.
            if let last = visible.lastIndex(where: { e in placements.contains { same($0.element, e) } }) {
                watched = visible[...last].filter { !removed($0) }
            }
            return accepted.isEmpty ? nil : accepted
        }

        /// A queued presentation will read the live stack. Otherwise recheck
        /// behind any active writes without invalidating the surviving editors.
        public func refreshAfterRemoval(_ element: Element, closed: Bool, at time: Double,
                                        presentationQueued: Bool = false) -> Inspection? {
            guard removed(element, closed: closed, at: time), holding,
                  phase != .inspecting, !presentationQueued else { return nil }
            phase = .inspecting
            return Inspection(gate: gate, pass: gate.pass, blocked: blocked)
        }

        /// Keep a replacement's discovery alive when its predecessor closes.
        @discardableResult
        public func removed(_ element: Element, closed: Bool, at time: Double) -> Bool {
            let affected = watches(element) || placements.contains { same($0.element, element) }
            let wasPending = pending.contains { same($0, element) }
            let attributed = front.map { same($0.element, element) } == true
            // Startup can capture a window that has never sent a creation notification.
            guard phase == .inspecting || affected || wasPending || attributed else { return false }
            watched.removeAll { same($0, element) }
            if attributed {
                switch front {
                case .visible:
                    front = closed ? .closed(element, at: time, inferred: false) : nil
                case .consumed:
                    front = nil
                case let .closed(_, original, true):
                    // A late destruction confirms the original deadline without extending it.
                    front = closed ? .closed(element, at: original, inferred: false) : nil
                default: break
                }
            }
            pending.removeAll { same($0, element) }
            placements.removeAll { old in
                guard same(old.element, element) else { return false }
                old.placement.cancel()
                return true
            }
            // Reject only this element, preserving the lookup for other startup editors.
            retired.removeAll { same($0.element, element) }
            retired.append((element, gate.pass))
            if !holding && phase == .presented {
                gate.cut()
                phase = .idle
                if discovery == .startup { discovery = .retired }
            }
            return affected
        }

        public struct Inspection {
            fileprivate let gate: WriteGate
            fileprivate let pass: Int
            fileprivate let blocked: Bool

            // After a clear, even the only visible editor might be one we cannot
            // present again. Its explicit focus still supersedes a recent close.
            public func needsFocus(visible: Int, editors: Int) -> Bool {
                visible > 0 && (blocked || visible > 1 || editors == 0)
            }
            public var valid: Bool { gate.open(pass) }
        }

        public func begin() -> Inspection? {
            if blocked && pending.isEmpty && !holding {
                guard case .closed = front else { return nil }
            }
            gate.cut()
            phase = .inspecting
            return Inspection(gate: gate, pass: gate.pass, blocked: blocked)
        }

        func accept(_ element: Element, foremost: Bool, for lookup: Inspection) -> Placement? {
            guard lookup.valid, !retired.contains(where: { same($0.element, element) }) else { return nil }
            let existing = placements.first { same($0.element, element) }
            guard !blocked || existing != nil || pending.contains(where: { same($0, element) }) else { return nil }
            pending.removeAll { same($0, element) }
            phase = .presented
            if foremost, !consumed(element) { front = .visible(element) }
            if let existing { return existing.placement }
            let placement = Placement()
            placements.append((element, placement))
            return placement
        }

        /// Consume a stale accessory activation only on the first tap following this editor.
        public func switchFrom(front: WindowID?, ownerActive: Bool, underneath: WindowID?, at time: Double) -> WindowID? {
            guard let source = self.front else { return front }
            let eligible: Bool
            switch source {
            case .visible: eligible = holding
            case let .closed(_, at, _): eligible = time >= at && time - at < WindowSwitchOrder.landing
            case .consumed: return front
            }
            // Keep centering independent of the one-shot switch decision.
            self.front = .consumed(source.element)
            return front ?? (ownerActive && eligible ? underneath : nil)
        }
    }
}

private extension CGRect {
    var area: CGFloat { width * height }
}
