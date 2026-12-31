import CoreGraphics
#if BLOOD_LAUNCHER
@_implementationOnly import BloodLauncher
#endif

/// The Accessibility messages that take a window from one frame to another (spec/tiling-speed.md R-TS9). An app takes
/// a size and a position one after the other, and the window server draws the window between them: sent in the wrong
/// order, a window growing to the left was first widened where it stood, clamped by the display's edge, and only then
/// moved and widened again (2026-11-26: 744 to 1420 to 1496 wide).
public enum FrameSteps {
    public enum Step: Equatable, Sendable { case size, position, stage }

    enum Plan: Int32 {
        case unchanged, move, resize, moveFirst, resizeFirst, legacy, staged

        var steps: [Step] {
            switch self {
            case .unchanged: return []
            case .move: return [.position]
            case .resize: return [.size]
            case .moveFirst: return [.position, .size]
            case .resizeFirst: return [.size, .position]
            case .legacy: return [.size, .position, .size]
            case .staged: return [.stage, .position, .size]
            }
        }
    }

    public static func order(from: CGRect, to: CGRect, display: CGRect?) -> [Step] {
        select(from: from, to: to, display: display, native: bloodPlan)
    }

    static func select(from: CGRect, to: CGRect, display: CGRect?,
                       native: (CGRect, CGRect, CGRect?) -> Plan?) -> [Step] {
        let screen = display.flatMap { valid($0) ? $0 : nil }
        #if BLOOD_LAUNCHER
        if valid(from), valid(to), let plan = native(from, to, screen) { return plan.steps }
        #endif
        return swiftPlan(from, to, screen).steps
    }

    static func valid(_ r: CGRect) -> Bool {
        !r.isNull && !r.isInfinite && r.size.width > 0 && r.size.height > 0 && r.maxX.isFinite && r.maxY.isFinite
    }

    static func decode(_ code: Int32, trap: Int32) -> Plan? {
        trap == 0 ? Plan(rawValue: code) : nil
    }

    static func bloodPlan(_ from: CGRect, _ to: CGRect, _ screen: CGRect?) -> Plan? {
        #if BLOOD_LAUNCHER
        var values: [Double] = [from.minX, from.minY, from.width, from.height, to.minX, to.minY, to.width, to.height]
        if let s = screen { values += [s.minX, s.minY, s.width, s.height] }
        return values.withUnsafeBufferPointer {
            let code = polycarp_frame_order($0.baseAddress, $0.count)
            return decode(code, trap: blood_last_trap_code())
        }
        #else
        return nil
        #endif
    }

    static func swiftPlan(_ from: CGRect, _ to: CGRect, _ display: CGRect?) -> Plan {
        let sameSize = abs(from.width - to.width) < 0.5 && abs(from.height - to.height) < 0.5
        let sameOrigin = abs(from.minX - to.minX) < 0.5 && abs(from.minY - to.minY) < 0.5
        if sameSize && sameOrigin { return .unchanged }
        guard let display else { return sameSize ? .move : sameOrigin ? .resize : .legacy }
        // Between the two messages: moved first it has its old size at the new place; sized first, the new size here.
        let moved = CGRect(origin: to.origin, size: from.size), sized = CGRect(origin: from.origin, size: to.size)
        let bounded = fits(from, display) && fits(to, display)
        // Keep the old half-point tolerance for a transition that already starts or ends outside.
        let limit = bounded ? display : display.insetBy(dx: -0.5, dy: -0.5)
        let movedFits = fits(moved, limit), sizedFits = fits(sized, limit)
        if sameSize && (!bounded || movedFits) { return .move }
        if sameOrigin && (!bounded || sizedFits) { return .resize }
        switch (movedFits, sizedFits) {
        case (true, false): return .moveFirst
        case (false, true): return .resizeFirst
        case (false, false): return bounded ? .staged : .legacy
        case (true, true):
            // Both stay on the display: the one drawn inside the new frame, else inside the old one.
            let destination = bounded ? to : to.insetBy(dx: -0.5, dy: -0.5)
            if fits(moved, destination) { return .moveFirst }
            if fits(sized, destination) { return .resizeFirst }
            return fits(sized, bounded ? from : from.insetBy(dx: -0.5, dy: -0.5)) ? .resizeFirst : .moveFirst
        }
    }

    private static func fits(_ r: CGRect, _ area: CGRect) -> Bool { area.contains(r) }
}

extension FrameSteps {
    public enum Delivery: Sendable {
        case complete, staged, interrupted, incomplete

        public func accounting(dispatched: Bool) -> Self {
            self == .interrupted && dispatched ? .incomplete : self
        }
    }

    /// A successful AX call can still round or adjust its value. Read the one component the
    /// next message depends on, even when both of the planned intermediate frames would fit.
    /// A rejected prerequisite still consumed an attempt. Settle it before replanning.
    public static func deliver(from: CGRect, to: CGRect, display: CGRect?,
                               origin: () -> CGPoint?, size: () -> CGSize?,
                               move: (CGPoint) -> Bool, resize: (CGSize) -> Bool) -> Delivery {
        let steps = order(from: from, to: to, display: display)
        let screen = display.flatMap { valid($0) && fits(from, $0) && fits(to, $0) ? $0 : nil }
        for (index, step) in steps.enumerated() {
            switch step {
            case .stage:
                guard resize(CGSize(width: min(from.width, to.width), height: min(from.height, to.height))) else { return .interrupted }
            case .position:
                if index > 0, let screen {
                    guard let actual = size(), actual.width > 0, actual.height > 0,
                          fits(CGRect(origin: to.origin, size: actual), screen) else { return .incomplete }
                }
                guard move(to.origin) else { return .interrupted }
            case .size:
                if index > 0, let screen {
                    guard let actual = origin(), fits(CGRect(origin: actual, size: to.size), screen) else { return .incomplete }
                }
                guard resize(to.size) else { return .interrupted }
            }
        }
        return steps.first == .stage ? .staged : .complete
    }
}
