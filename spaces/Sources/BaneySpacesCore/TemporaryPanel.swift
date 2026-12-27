import Foundation

/// A capture editor is a guest above the tiles. Never insert it into window order or a layout.
public enum TemporaryPanel {
    public static let bundle = "com.baney.yapshot"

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
        private var centered = false
        public func centerOnce(_ write: () -> Bool) {
            if !centered { centered = write() }
        }
    }

    /// Main-thread observer state. A switch blocks rediscovery by activation alone, even
    /// when the first lookup has not yet identified its editor.
    public final class Session<Element> {
        private let same: (Element, Element) -> Bool
        private let gate = WriteGate()
        private var placements: [(element: Element, placement: Placement)] = []
        private var pending: [Element] = []
        private var blocked = false
        private var presenting: Int?
        private var foremost: Element?
        private var closedAt: Double?

        public init(same: @escaping (Element, Element) -> Bool) { self.same = same }
        public var holding: Bool { !placements.isEmpty }

        public func clear(restart: Bool = false) {
            gate.cut()
            blocked = !restart
            placements.removeAll()
            pending.removeAll()
            forgetFront()
        }

        private func forgetFront() {
            foremost = nil
            closedAt = nil
        }

        /// A focus note from the owner may simply precede the editor's destruction.
        /// Wait for the new window list before treating it as a different choice.
        @discardableResult
        public func focusChanged(owner: Bool = true) -> Inspection? {
            if !owner { forgetFront() }
            return owner || holding ? begin() : nil
        }

        public func opened(_ element: Element) {
            forgetFront()
            if !pending.contains(where: { same($0, element) }) { pending.append(element) }
        }

        /// nil is an inconclusive read. A complete observation can retire missing editors
        /// and rule out unrelated creations without forgetting another editor's placement.
        public func observed(visible: [Element]?, editors: [Element], for lookup: Inspection) -> (Int, Placement)? {
            guard lookup.valid, let visible else { return nil }
            placements.removeAll { old in !editors.contains { same(old.element, $0) } }
            pending.removeAll { new in
                visible.contains { same(new, $0) } && !editors.contains { same(new, $0) }
            }
            guard let front = visible.first else { return nil }
            for (index, element) in editors.enumerated() {
                if let placement = accept(element, foremost: same(front, element), for: lookup) { return (index, placement) }
            }
            forgetFront()
            return nil
        }

        /// Keep a replacement's discovery alive when its predecessor closes.
        @discardableResult
        public func removed(_ element: Element, closed: Bool, at time: Double) -> Bool {
            let wasHeld = placements.contains { same($0.element, element) }
            let wasPending = pending.contains { same($0, element) }
            let wasFront = foremost.map { same($0, element) } == true
            guard wasHeld || wasPending || wasFront else { return false }
            if wasFront {
                closedAt = closed ? time : nil
                foremost = nil
            }
            pending.removeAll { same($0, element) }
            placements.removeAll { same($0.element, element) }
            // An unclassified toast may coexist with a presentation. Only a lookup, never
            // a write for the disappearing editor, may survive its removal.
            if pending.isEmpty || presenting == gate.pass { gate.cut() }
            if wasHeld || wasFront { blocked = true }
            return wasHeld
        }

        public struct Inspection {
            fileprivate let gate: WriteGate
            fileprivate let pass: Int
            public var valid: Bool { gate.open(pass) }
        }

        public func begin() -> Inspection? {
            guard !blocked || !pending.isEmpty || holding || closedAt != nil else { return nil }
            gate.cut()
            return Inspection(gate: gate, pass: gate.pass)
        }

        func accept(_ element: Element, foremost: Bool, for lookup: Inspection) -> Placement? {
            guard lookup.valid else { return nil }
            let existing = placements.first { same($0.element, element) }
            guard !blocked || existing != nil || pending.contains(where: { same($0, element) }) else {
                forgetFront()
                return nil
            }
            pending.removeAll { same($0, element) }
            presenting = lookup.pass
            self.foremost = foremost ? element : nil
            closedAt = nil
            if let existing { return existing.placement }
            let placement = Placement()
            placements.append((element, placement))
            return placement
        }

        /// Consume a stale accessory activation only on the first tap following this editor.
        public func switchFrom(front: WindowID?, ownerActive: Bool, underneath: WindowID?, at time: Double) -> WindowID? {
            defer { forgetFront() }
            let recent = closedAt.map { time >= $0 && time - $0 < WindowSwitchOrder.landing } ?? false
            return front ?? (ownerActive && ((holding && foremost != nil) || recent) ? underneath : nil)
        }
    }
}

private extension CGRect {
    var area: CGFloat { width * height }
}
