import Foundation

/// A capture editor is a guest above the tiles. Never insert it into window order or a layout.
public enum TemporaryPanel {
    public static let bundle = "com.baney.yapshot"

    /// AppKit can announce a window before populating its role, subrole or title.
    public static func identifyingText(_ value: String?) -> String? {
        guard let value, value.contains(where: { !$0.isWhitespace }) else { return nil }
        return value
    }

    public enum PresentationState {
        case eligible, minimized, excluded, unresolved

        public init(minimized: Bool?, modal: Bool?, fullScreen: Bool) {
            if minimized == true { self = .minimized }
            else if modal == true || fullScreen { self = .excluded }
            else if minimized == nil || modal == nil { self = .unresolved }
            else { self = .eligible }
        }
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

    /// Only the serial presentation queue reads or changes this acknowledgement.
    /// A transient loss of visibility must not undo a drag or an in-flight success.
    fileprivate final class Centering { var done = false }

    /// Each visible interval gets its own write permission. A suspended placement
    /// can never become valid again, even if the same editor later reappears.
    public final class Placement {
        private let lifetime = WriteGate()
        public var valid: Bool { lifetime.open(0) }
        fileprivate func cancel() { lifetime.cut() }
        private let centering: Centering
        fileprivate init(_ centering: Centering) { self.centering = centering }
        public func centerOnce(_ write: () -> Bool) {
            if valid && !centering.done { centering.done = write() }
        }
    }

    /// Main-thread observer state. A switch blocks rediscovery by activation alone, even
    /// when the first lookup has not yet identified its editor.
    public final class Session<Element> {
        private let same: (Element, Element) -> Bool
        private let gate = WriteGate()
        // Allow three empty snapshots between creation and visibility. After the
        // fourth, unrelated apps should not keep waking an absent candidate.
        private static var absenceLimit: Int { 4 }
        private struct Candidate {
            let element: Element
            var ownerMisses = 0
            var regularRetries = 0
            var titleProbes = 0
        }
        private struct Editor {
            var misses = 0
            let element: Element
            let centering = Centering()
            var placement: Placement?
            mutating func suspend() {
                placement?.cancel()
                placement = nil
            }
        }
        private var admitted: [Editor] = []
        private var pending: [Candidate] = []
        // A workspace change ends presentation, not the AX window's lifetime.
        private var dismissed: [Element] = []
        private var watched: [Element] = []
        // A stale owner snapshot may still list a window after its removal.
        private var retired: [(element: Element, pass: Int)] = []
        // An ordinary activation can arrive on either side of the first AX
        // response. Pair it with one failed read, never a timer or a poll.
        private enum Discovery { case startup, activationPending, retryOnFocus, open, retired, dismissed }
        private var discovery = Discovery.startup
        private var blocked: Bool { discovery == .retired || discovery == .dismissed }
        private enum Phase { case idle, inspecting, presented }
        private var phase = Phase.idle
        // A missing window may have closed or minimized. Keep its identity until
        // AX confirms the reason, another editor takes focus or a tap consumes it.
        private enum Front {
            case visible(Element, inheritedClose: Double? = nil)
            case closed(Element, at: Double, inferred: Bool)
            case consumed(Element)

            var element: Element {
                switch self {
                case .visible(let e, _), .closed(let e, _, _), .consumed(let e): return e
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
        public var holding: Bool { admitted.contains { $0.placement != nil } }
        public func watches(_ element: Element) -> Bool { watched.contains { same($0, element) } }

        public func clear(restart: Bool = false) {
            gate.cut()
            discovery = restart ? .startup : .dismissed
            phase = .idle
            if restart {
                dismissed.removeAll()
            } else {
                for element in admitted.map(\.element) + pending.map(\.element) where !dismissed.contains(where: { same($0, element) }) {
                    dismissed.append(element)
                }
            }
            for editor in admitted { editor.placement?.cancel() }
            admitted.removeAll()
            pending.removeAll()
            watched.removeAll()
            retired.removeAll()
            front = nil
        }

        /// A focus note from the owner may simply precede the editor's destruction.
        /// Wait for the new window list before treating it as a different choice.
        @discardableResult
        public func focusChanged(owner: Bool = true, frontmost: @autoclosure () -> Bool = true) -> Inspection? {
            // A background tab can change its own focus without taking the keyboard.
            if !owner, front != nil, frontmost() { front = nil }
            // A nonactivating panel may finish setting its title without an owner focus note.
            if owner { return begin() }
            if pending.contains(where: { $0.regularRetries < Self.absenceLimit }) ||
                admitted.contains(where: { $0.misses < Self.absenceLimit }) {
                return begin(regularFocus: true)
            }
            // Probe only the titles of previously visible, unresolved dialogs.
            if phase != .inspecting, pending.contains(where: { $0.titleProbes > 0 }), frontmost() {
                let titles = pending.filter { $0.titleProbes > 0 }.map(\.element)
                for index in pending.indices where pending[index].titleProbes > 0 { pending[index].titleProbes -= 1 }
                return begin(regularFocus: true, titles: titles)
            }
            if discovery == .retryOnFocus, frontmost() { return begin() }
            if discovery == .startup, phase == .inspecting, frontmost() { discovery = .activationPending }
            return nil
        }

        public func retryAfterFailure() -> Inspection? {
            guard discovery == .activationPending, phase == .idle else { return nil }
            return begin()
        }

        public func opened(_ element: Element, restored: Bool = false) {
            // A restore may reuse an identity even if the minimize note was lost.
            // Duplicate creation alone never ends a suspended editor's lifetime.
            if restored {
                dismissed.removeAll { same($0, element) }
                admitted.removeAll { $0.placement == nil && same($0.element, element) }
            } else if dismissed.contains(where: { same($0, element) }) { return }
            if consumed(element), !admitted.contains(where: { same($0.element, element) }) { front = nil }
            retired.removeAll { same($0.element, element) }
            remember(element)
        }

        private func remember(_ element: Element, renewed: Bool = true) {
            if let index = pending.firstIndex(where: { same($0.element, element) }) {
                if renewed { pending[index] = Candidate(element: element) }
            } else if let index = admitted.firstIndex(where: { same($0.element, element) }) {
                if renewed { admitted[index].misses = 0 }
            } else {
                pending.append(Candidate(element: element))
            }
        }

        /// A complete observation can retire missing editors. An incomplete one can
        /// still place verified editors, without losing a drag or classifying a toast.
        public func observed(visible: [Element]?, editors: [Element], for lookup: Inspection,
                             listed: [Element] = [], unresolved: [Element] = [], minimized: [Element] = [],
                             excludedSources: [Element] = [], untitled: [Element] = [], focused: Element? = nil,
                             at time: Double = ProcessInfo.processInfo.systemUptime)
            -> [(index: Int, placement: Placement)]? {
            guard lookup.valid else { return nil }
            phase = .idle
            guard let visible else {
                if discovery == .startup { discovery = .retryOnFocus }
                return nil
            }
            if !blocked { discovery = .open }
            func present(_ e: Element) -> Bool { listed.contains { same(e, $0) } }
            func shown(_ e: Element) -> Bool { visible.contains { same(e, $0) } }
            func excluded(_ e: Element) -> Bool { excludedSources.contains { same(e, $0) } }
            func unknown(_ e: Element) -> Bool { !excluded(e) && unresolved.contains { same(e, $0) } }
            func minimizedNow(_ e: Element) -> Bool { minimized.contains { same(e, $0) } }
            func known(_ e: Element) -> Bool { editors.contains { same(e, $0) } }
            retired.removeAll { old in
                old.pass != lookup.pass && !present(old.element) && !shown(old.element) && !unknown(old.element) && !known(old.element)
            }
            func removed(_ e: Element) -> Bool { retired.contains { same($0.element, e) } }
            // Existing windows at startup never sent a creation note. After a
            // workspace clear, only a genuine open or restore can qualify one.
            if discovery != .dismissed {
                for element in unresolved where !removed(element) && !excluded(element) { remember(element, renewed: false) }
                for element in listed where !shown(element) && !removed(element) && !minimizedNow(element) && !excluded(element) {
                    remember(element, renewed: false)
                }
            }
            // A visible window can become modal or full screen. Only absence
            // suggests a close, and repeat observations cannot extend its deadline.
            switch front {
            case let .visible(prior, _), let .closed(prior, _, true):
                if minimizedNow(prior) || excluded(prior) {
                    front = nil
                } else if !unknown(prior) && !known(prior) {
                    if shown(prior) { front = nil }
                    else if case .visible = front { front = .closed(prior, at: time, inferred: true) }
                }
            default: break
            }
            // A successful but empty stack is not proof of destruction. Revoke
            // the write, keeping admission until a removal or workspace clear.
            func misses(_ element: Element, after previous: Int) -> Int {
                if shown(element) || unknown(element) || known(element) || minimizedNow(element) || excluded(element) { return 0 }
                return min(Self.absenceLimit, previous + 1)
            }
            for index in admitted.indices {
                let element = admitted[index].element
                admitted[index].misses = excluded(element) || minimizedNow(element)
                    ? Self.absenceLimit : misses(element, after: admitted[index].misses)
                if !known(element) && !unknown(element) { admitted[index].suspend() }
            }
            // AX can list the window long before WindowServer draws it. Exhausting
            // retries from other apps does not revoke a listed editor's admission.
            for index in pending.indices {
                let e = pending[index].element
                if !shown(e) || !unknown(e) || !untitled.contains(where: { same(e, $0) }) { pending[index].titleProbes = 0 }
                else if lookup.titles.isEmpty { pending[index].titleProbes = Self.absenceLimit }
                pending[index].ownerMisses = present(e) ? 0 : misses(e, after: pending[index].ownerMisses)
                if lookup.regularFocus {
                    pending[index].regularRetries = min(Self.absenceLimit, pending[index].regularRetries + 1)
                }
            }
            pending.removeAll { candidate in
                let e = candidate.element
                return candidate.ownerMisses >= Self.absenceLimit || (shown(e) && !unknown(e) && !known(e) && !minimizedNow(e) && !excluded(e))
            }
            watched.removeAll()
            // AX can confirm a focus choice before it supplies a window ID.
            // Only a fully identified editor in the stack may be presented.
            let confirmed = focused.flatMap { element -> Element? in
                guard shown(element) || unknown(element) || excluded(element) || present(element), !removed(element), !minimizedNow(element) else { return nil }
                if case let .closed(prior, _, _) = front, same(prior, element), !known(element) { return nil }
                return element
            }
            if let confirmed, !consumed(confirmed) {
                front = admitted.first { $0.placement != nil && same($0.element, confirmed) }.map { .visible($0.element) }
            }
            guard let top = visible.first else { return nil }
            let accepted = editors.enumerated().compactMap { index, element -> (Int, Placement)? in
                let foremost = same(confirmed ?? top, element)
                guard let placement = accept(element, foremost: foremost, for: lookup) else { return nil }
                return (index, placement)
            }
            // Watch the editors and owner surfaces above them. A nonactivating
            // toast can uncover an ordinary tile without changing focus.
            if let last = visible.lastIndex(where: { e in admitted.contains { $0.placement != nil && same($0.element, e) } }) {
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
            return inspection()
        }

        /// Keep a replacement's discovery alive when its predecessor closes.
        @discardableResult
        public func removed(_ element: Element, closed: Bool, at time: Double) -> Bool {
            dismissed.removeAll { same($0, element) }
            let affected = watches(element) || admitted.contains { same($0.element, element) }
            let wasPending = pending.contains { same($0.element, element) }
            let attributed = front.map { same($0.element, element) } == true
            // Startup can capture a window that has never sent a creation notification.
            guard phase == .inspecting || discovery == .retryOnFocus || affected || wasPending || attributed else { return false }
            watched.removeAll { same($0, element) }
            if attributed {
                switch front {
                case .visible:
                    // Use the last confirmed stack even if the next AX read times out.
                    let survivor = watched.first { candidate in
                        admitted.contains { $0.placement != nil && same($0.element, candidate) }
                    }
                    // Until focus confirms the successor, only the original close
                    // deadline permits a tap. Its own close starts a fresh deadline.
                    front = survivor.map { .visible($0, inheritedClose: closed ? time : -.infinity) }
                        ?? (closed ? .closed(element, at: time, inferred: false) : nil)
                case .consumed:
                    front = nil
                case let .closed(_, original, true):
                    // A late destruction confirms the original deadline without extending it.
                    front = closed ? .closed(element, at: original, inferred: false) : nil
                default: break
                }
            }
            pending.removeAll { same($0.element, element) }
            admitted.removeAll { old in
                guard same(old.element, element) else { return false }
                old.placement?.cancel()
                return true
            }
            // Reject only this element, preserving the lookup for other startup editors.
            retired.removeAll { same($0.element, element) }
            retired.append((element, gate.pass))
            if !holding && phase == .presented {
                gate.cut()
                phase = .idle
                if !blocked { discovery = .retired }
            }
            return affected
        }

        public struct Inspection {
            fileprivate let gate: WriteGate
            fileprivate let pass: Int
            fileprivate let blocked: Bool
            fileprivate let regularFocus: Bool
            public let switchSource: Element?
            public let tracked: [Element]
            public let titles: [Element]
            fileprivate let recentClose: Bool

            // After a clear, even the only visible editor might be one we cannot
            // present again. Its explicit focus still supersedes a recent close.
            public func needsFocus(visible: Int, editors: Int, unresolved: Int = 0, listed: Int = 0) -> Bool {
                (recentClose && listed > 0) || unresolved > 0 || (visible > 0 && (blocked || visible > 1 || editors == 0))
            }
            public var valid: Bool { gate.open(pass) }
        }

        private func inspection(regularFocus: Bool = false, titles: [Element] = []) -> Inspection {
            let candidate: Element?
            switch front {
            case .visible(let element, _), .closed(let element, _, true): candidate = element
            default: candidate = nil
            }
            let recentClose: Bool
            if case .closed = front { recentClose = true } else { recentClose = false }
            return Inspection(gate: gate, pass: gate.pass, blocked: blocked, regularFocus: regularFocus,
                              switchSource: candidate, tracked: admitted.map(\.element), titles: titles, recentClose: recentClose)
        }

        public func creation(presentationQueued: Bool) -> Inspection? {
            // A new toast must not cancel work already accepted for another
            // editor. Both operations run in order on the presentation queue.
            if presentationQueued && phase == .presented && holding {
                phase = .inspecting
                return inspection()
            }
            return begin()
        }

        public func begin() -> Inspection? { begin(regularFocus: false) }

        private func begin(regularFocus: Bool, titles: [Element] = []) -> Inspection? {
            if blocked && pending.isEmpty && admitted.isEmpty {
                guard case .closed = front else { return nil }
            }
            if discovery == .retryOnFocus || discovery == .activationPending { discovery = .open }
            gate.cut()
            phase = .inspecting
            return inspection(regularFocus: regularFocus, titles: titles)
        }

        func accept(_ element: Element, foremost: Bool, for lookup: Inspection) -> Placement? {
            guard lookup.valid, !retired.contains(where: { same($0.element, element) }) else { return nil }
            let existing = admitted.firstIndex { same($0.element, element) }
            guard !blocked || existing != nil || pending.contains(where: { same($0.element, element) }) else { return nil }
            pending.removeAll { same($0.element, element) }
            phase = .presented
            if foremost, !consumed(element) { front = .visible(element) }
            let index = existing ?? admitted.endIndex
            if existing == nil { admitted.append(Editor(element: element)) }
            if let active = admitted[index].placement { return active }
            let placement = Placement(admitted[index].centering)
            admitted[index].placement = placement
            return placement
        }

        /// Consume a stale accessory activation only on the first tap following this editor.
        public func switchFrom(front: WindowID?, ownerActive: Bool, underneath: WindowID?, at time: Double) -> WindowID? {
            guard let source = self.front else { return front }
            let eligible: Bool
            switch source {
            case .visible(_, nil): eligible = holding
            case let .visible(_, at?), let .closed(_, at, _):
                eligible = time >= at && time - at < WindowSwitchOrder.landing
            case .consumed: return front
            }
            // Only a still-admitted editor can reappear from the same lifetime.
            // A tap during a reopen belongs to the previous, already removed editor.
            self.front = admitted.contains { same($0.element, source.element) } ? .consumed(source.element) : nil
            return front ?? (ownerActive && eligible ? underneath : nil)
        }
    }
}

private extension CGRect {
    var area: CGFloat { width * height }
}
