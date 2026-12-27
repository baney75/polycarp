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

    /// Only cross familiar ordinary windows. A sheet, alert, another panel, or even
    /// an incomplete read means waiting for the next window event.
    public static func mayRaise(_ id: WindowID, stack: [WindowID], ordinary: (WindowID) -> Bool) -> Bool {
        guard let index = stack.firstIndex(of: id), index > 0 else { return false }
        return stack[..<index].allSatisfy(ordinary)
    }

    /// macOS can still report the accessory app as active on the first tap after closing.
    public static func switchFrom(front: WindowID?, accessory: Bool, underneath: WindowID?) -> WindowID? {
        front ?? (accessory ? underneath : nil)
    }
}

private extension CGRect {
    var area: CGFloat { width * height }
}
