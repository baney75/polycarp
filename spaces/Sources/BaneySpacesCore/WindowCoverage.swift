import Foundation
import CoreGraphics

/// One switch phase, one front-to-back sample. Never carry a sample past a hide, move or unhide.
public final class WindowCoverage {
    public struct Row {
        let id: WindowID?
        let pid: Int32
        let frame: CGRect
        let opaque: Bool

        public init?(id: WindowID?, pid: Int32?, frame: CGRect?, layer: Int?, alpha: Double?) {
            guard let pid, pid > 0, layer == 0, let frame,
                  !frame.isNull, !frame.isInfinite, frame.size.width > 0, frame.size.height > 0,
                  frame.maxX.isFinite, frame.maxY.isFinite else { return nil }
            // A missing number cannot prove coverage, but the visible app would still blink if hidden.
            self.id = id == 0 ? nil : id
            self.pid = pid
            self.frame = frame
            opaque = alpha == 1
        }
    }

    private let screens: [CGRect]
    private let usable: [CGRect]
    private let read: () -> [Row]
    private lazy var rows = read()
    public private(set) lazy var inSight: Set<Int32> = Set(rows.compactMap { row in
        let f = row.frame
        return f.width > 50 && f.height > 50 && !Geometry.isStranded(f, screens: screens) ? row.pid : nil
    })

    public init(screens: [CGRect], usable: [CGRect], read: @escaping () -> [Row]) {
        self.screens = screens
        self.usable = usable
        self.read = read
    }

    public func covers(_ id: WindowID, ignoring moving: Set<WindowID>, apps leaving: Set<Int32>, path: CGRect) -> Bool {
        guard !usable.isEmpty, !path.isNull, !path.isEmpty, !path.isInfinite,
              let index = rows.firstIndex(where: { $0.id == id }) else { return false }
        let walls = rows[..<index].compactMap { row -> CGRect? in
            guard let number = row.id, row.opaque, !moving.contains(number), !leaving.contains(row.pid), row.frame.intersects(path) else { return nil }
            return row.frame
        }
        return usable.allSatisfy { display in
            let area = display.intersection(path)
            return area.isNull || walls.contains { $0.contains(area) } || Geometry.covers(walls, area: area)
        }
    }
}

/// Completion of a temporary hide belongs to the switch which requested it.
/// Cancellation leaves the recorded apps with the successor switch or restoreAll.
public enum HiddenMove {
    public static func finish(_ requested: Int, current: Int, active: Bool, move: () -> Void, then: () -> Void) {
        guard active, requested == current else { return }
        move()
        then()
    }
}
