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

    /// Search the whole owner stack. A settings window can precede the capture editor.
    public static func editor<Element>(in stack: [Element], owner: String?, title: (Element) -> String?) -> Element? {
        stack.first { element in title(element).map { isEditor(owner: owner, title: $0) } ?? false }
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
        private var held: (element: Element, placement: Placement)?
        private var pending: Element?
        private var blocked = false
        private var foremost = false
        private var closedAt: Double?

        public init(same: @escaping (Element, Element) -> Bool) { self.same = same }
        public var holding: Bool { held != nil }

        public func clear(restart: Bool = false) {
            gate.cut()
            blocked = !restart
            held = nil
            pending = nil
            focusChanged()
        }

        public func focusChanged() {
            foremost = false
            closedAt = nil
        }

        public func opened(_ element: Element) {
            focusChanged()
            pending = element
        }

        /// Do not cancel B's creation when A's destroy notification arrives late.
        @discardableResult
        public func removed(_ element: Element, closed: Bool, at time: Double) -> Bool {
            if let pending, same(pending, element) { self.pending = nil; gate.cut() }
            guard let held, same(held.element, element) else { return false }
            if pending == nil { gate.cut() }
            self.held = nil
            blocked = true
            closedAt = closed && foremost ? time : nil
            foremost = false
            return true
        }

        public struct Inspection {
            fileprivate let gate: WriteGate
            fileprivate let pass: Int
            public var valid: Bool { gate.open(pass) }
        }

        public func begin() -> Inspection? {
            guard !blocked || pending != nil else { return nil }
            gate.cut()
            return Inspection(gate: gate, pass: gate.pass)
        }

        public func accept(_ element: Element?, foremost: Bool, for lookup: Inspection) -> Placement? {
            guard lookup.valid else { return nil }
            guard let element else {
                held = nil
                self.foremost = false
                return nil
            }
            guard !blocked || pending.map({ same($0, element) }) == true else { return nil }
            blocked = false
            pending = nil
            self.foremost = foremost
            closedAt = nil
            if let held, same(held.element, element) { return held.placement }
            let placement = Placement()
            held = (element, placement)
            return placement
        }

        /// Consume a stale accessory activation only on the first tap following this editor.
        public func switchFrom(front: WindowID?, ownerActive: Bool, underneath: WindowID?, at time: Double) -> WindowID? {
            defer { focusChanged() }
            let recent = closedAt.map { time >= $0 && time - $0 < WindowSwitchOrder.landing } ?? false
            return front ?? (ownerActive && (foremost || recent) ? underneath : nil)
        }
    }
}

private extension CGRect {
    var area: CGFloat { width * height }
}
