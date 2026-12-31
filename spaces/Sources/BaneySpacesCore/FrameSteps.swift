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
        let screen = display.flatMap { valid($0) ? $0 : nil }
        #if BLOOD_LAUNCHER
        if valid(from), valid(to), let plan = bloodPlan(from, to, screen) { return plan.steps }
        #endif
        return swiftPlan(from, to, screen).steps
    }

    static func valid(_ r: CGRect) -> Bool {
        !r.isNull && !r.isInfinite && r.size.width > 0 && r.size.height > 0 && r.maxX.isFinite && r.maxY.isFinite
    }

    #if BLOOD_LAUNCHER
    static func bloodPlan(_ from: CGRect, _ to: CGRect, _ screen: CGRect?) -> Plan? {
        var values: [Double] = [from.minX, from.minY, from.width, from.height, to.minX, to.minY, to.width, to.height]
        if let s = screen { values += [s.minX, s.minY, s.width, s.height] }
        return values.withUnsafeBufferPointer {
            let code = polycarp_frame_order($0.baseAddress, $0.count)
            return blood_last_trap_code() == 0 ? Plan(rawValue: code) : nil
        }
    }
    #endif

    static func swiftPlan(_ from: CGRect, _ to: CGRect, _ display: CGRect?) -> Plan {
        let sameSize = abs(from.width - to.width) < 0.5 && abs(from.height - to.height) < 0.5
        let sameOrigin = abs(from.minX - to.minX) < 0.5 && abs(from.minY - to.minY) < 0.5
        if sameSize { return sameOrigin ? .unchanged : .move }
        if sameOrigin { return .resize }
        guard let display else { return .legacy }
        // Between the two messages: moved first it has its old size at the new place; sized first, the new size here.
        let moved = CGRect(origin: to.origin, size: from.size), sized = CGRect(origin: from.origin, size: to.size)
        let movedFits = fits(moved, display), sizedFits = fits(sized, display)
        switch (movedFits, sizedFits) {
        case (true, false): return .moveFirst
        case (false, true): return .resizeFirst
        case (false, false): return fits(from, display) && fits(to, display) ? .staged : .legacy
        case (true, true):
            // Both stay on the display: the one drawn inside the new frame, else inside the old one.
            if fits(moved, to) { return .moveFirst }
            if fits(sized, to) { return .resizeFirst }
            return fits(sized, from) ? .resizeFirst : .moveFirst
        }
    }

    private static func fits(_ r: CGRect, _ area: CGRect) -> Bool { area.insetBy(dx: -0.5, dy: -0.5).contains(r) }
}

extension FrameSteps {
    public enum Delivery: Sendable { case complete, interrupted, incomplete }

    /// Check the previous message only when dropping it could push the next frame past the edge.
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
                if index > 0, let screen, !fits(CGRect(origin: to.origin, size: from.size), screen) {
                    guard let actual = size(), actual.width > 0, actual.height > 0,
                          fits(CGRect(origin: to.origin, size: actual), screen) else { return .incomplete }
                }
                guard move(to.origin) else { return .interrupted }
            case .size:
                if index > 0, let screen, !fits(CGRect(origin: from.origin, size: to.size), screen) {
                    guard let actual = origin(), fits(CGRect(origin: actual, size: to.size), screen) else { return .incomplete }
                }
                guard resize(to.size) else { return .interrupted }
            }
        }
        return .complete
    }
}
