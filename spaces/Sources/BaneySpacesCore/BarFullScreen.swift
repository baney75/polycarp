import CoreGraphics
import Foundation

/// Decides which displays currently have a full-screen app (video, game, presentation, Split View) so Polycarp's top
/// bar hides on those displays while keeping its reserved tiling height (`spec/bar.md`).
///
/// Mirrors Windows' `bar::full_screen_on` (`crates/baneyspaces-core/src/bar.rs`) and adds macOS native Full Screen
/// Spaces (`SLSCopyManagedDisplaySpaces`, where a notched Mac places the video below the camera housing while painting
/// the notch strip black).
public enum BarFullScreen {
    /// Main thread only. A workspace switch can hide, deactivate and activate apps
    /// in one turn. Read the current window list once when those events drain.
    public final class AppChanges {
        private let enqueue: (@escaping () -> Void) -> Void
        private var pending = false

        public init(enqueue: @escaping (@escaping () -> Void) -> Void) {
            self.enqueue = enqueue
        }

        public func request(_ sync: @escaping () -> Void) {
            guard !pending else { return }
            pending = true
            enqueue { [weak self] in
                guard let self else { return }
                pending = false
                sync()
            }
        }
    }

    /// Displays currently showing a non-desktop macOS Space (full screen or Split View, `type != 0`).
    public struct SpacesState: Equatable, Sendable {
        /// True when "Displays have separate Spaces" is off (`Display Identifier == "Main"`) and macOS is in full screen.
        public var allDisplays: Bool
        /// Display UUIDs (`CGDisplayCreateUUIDFromDisplayID`) currently on a non-desktop Space.
        public var displays: Set<String>

        public init(allDisplays: Bool = false, displays: Set<String> = []) {
            self.allDisplays = allDisplays
            self.displays = displays
        }

        public func has(_ displayKey: String?) -> Bool {
            if allDisplays { return true }
            guard let displayKey else { return false }
            return displays.contains(displayKey)
        }
    }

    /// One display as the full-screen rule sees it, in Accessibility / WindowServer coordinates (top-left origin, y down).
    public struct Display: Equatable, Sendable {
        public var id: UInt32
        public var key: String?
        public var frame: CGRect

        public init(id: UInt32, key: String?, frame: CGRect) {
            self.id = id
            self.key = key
            self.frame = frame
        }
    }

    /// One on-screen window from `CGWindowListCopyWindowInfo` (front to back), in Accessibility / WindowServer coordinates.
    public struct Window: Equatable, Sendable {
        public var id: UInt32
        public var pid: Int32
        public var owner: String
        public var bundleID: String?
        public var frame: CGRect
        public var layer: Int
        public var alpha: Double
        /// True for click-through overlays (screen recorders, HUDs) that must not hide the bar or cancel full screen.
        public var ignoresEvents: Bool

        public init(id: UInt32 = 0, pid: Int32 = 1, owner: String = "", bundleID: String? = nil, frame: CGRect,
                    layer: Int = 0, alpha: Double = 1, ignoresEvents: Bool = false) {
            self.id = id
            self.pid = pid
            self.owner = owner
            self.bundleID = bundleID
            self.frame = frame
            self.layer = layer
            self.alpha = alpha
            self.ignoresEvents = ignoresEvents
        }
    }

    /// macOS shell and system UI processes whose overlays (menu bar, Dock, backdrops, notifications, screen capture)
    /// never count as a full-screen app and never cancel one. Includes both spaced (`kCGWindowOwnerName`) and unspaced
    /// names.
    public static let systemOwners: Set<String> = [
        "Window Server",
        "WindowManager",
        "Dock",
        "MenuBarAgent",
        "Control Center",
        "ControlCenter",
        "Notification Center",
        "NotificationCenter",
        "SystemUIServer",
        "Spotlight",
        "ScreenCapture",
        "screencaptureui",
        "CoreServicesUIAgent",
        "AccessibilityVisualsAgent",
        "TextInputSwitcher",
        "loginwindow",
        "SecurityAgent",
        "Siri",
        "UniversalControl",
        "OSDUIHelper",
    ]

    /// Bundle identifiers for macOS shell and system UI overlays, so localized `kCGWindowOwnerName` strings are
    /// recognized too.
    public static let systemBundleIDs: Set<String> = [
        "com.apple.WindowManager",
        "com.apple.dock",
        "com.apple.MenuBarAgent",
        "com.apple.controlcenter",
        "com.apple.notificationcenterui",
        "com.apple.systemuiserver",
        "com.apple.Spotlight",
        "com.apple.screencaptureui",
        "com.apple.CoreServicesUIAgent",
        "com.apple.AccessibilityVisualsAgent",
        "com.apple.TextInputSwitcher",
        "com.apple.loginwindow",
        "com.apple.SecurityAgent",
        "com.apple.campo",
        "com.apple.universalcontrol",
        "com.apple.OSDUIHelper",
    ]

    /// Parses `SLSCopyManagedDisplaySpaces` into per-display full-screen Space state. Space type 0 is an ordinary
    /// desktop; any other type (4 for native Full Screen / Split View) hides that display's bar.
    public static func parseSpaces(_ displays: [[String: Any]]) -> SpacesState {
        var state = SpacesState()
        for entry in displays {
            guard let current = entry["Current Space"] as? [String: Any],
                  let type = current["type"] as? Int, type != 0,
                  let id = entry["Display Identifier"] as? String else { continue }
            if id == "Main" {
                state.allDisplays = true
            } else {
                state.displays.insert(id)
            }
        }
        return state
    }

    /// Whether `w` can either be a borderless full-screen app or a window brought in front of one.
    /// Polycarp's own panels/overlays (`layer != 0`) are ignored so the bar, launcher, borders and HUDs never interfere,
    /// while a normal-layer Polycarp window (`layer == 0`, such as the built-in media player filled to `screen.frame`)
    /// still counts.
    public static func isCandidate(_ w: Window, selfPID: Int32, ignoredIDs: Set<UInt32> = []) -> Bool {
        guard w.alpha > 0, w.layer >= 0, !w.ignoresEvents, !ignoredIDs.contains(w.id),
              !(w.pid == selfPID && w.layer != 0),
              !systemOwners.contains(w.owner),
              w.bundleID.map({ !systemBundleIDs.contains($0) }) ?? true,
              w.frame.width > 0, w.frame.height > 0 else { return false }
        return true
    }

    /// Whether `frame` overlaps `display` (touching an edge does not count).
    public static func reaches(_ frame: CGRect, onto display: CGRect) -> Bool {
        max(frame.minX, display.minX) < min(frame.maxX, display.maxX)
            && max(frame.minY, display.minY) < min(frame.maxY, display.maxY)
    }

    /// Whether `frame` covers the display's whole rect (within `tolerance` points for scaled-display rounding).
    /// A window below the notch (32+ pt) or below the bar (26+ pt) does not cover the display.
    public static func covers(_ frame: CGRect, display: CGRect, tolerance: CGFloat = 1) -> Bool {
        guard display.width > 0, display.height > 0 else { return false }
        return frame.minX <= display.minX + tolerance
            && frame.minY <= display.minY + tolerance
            && frame.maxX >= display.maxX - tolerance
            && frame.maxY >= display.maxY - tolerance
    }

    /// Whether a borderless or exclusive full-screen window is in front on `display`.
    /// Floating / always-on-top windows (`layer > 0`) that do not cover the display (Picture-in-Picture, floating notes,
    /// meeting mini windows) are passed over, matching Windows' `bar::full_screen_on`.
    public static func fullScreenOn(display: CGRect, windows: [Window], selfPID: Int32,
                                    ignoredIDs: Set<UInt32> = []) -> Bool {
        for w in windows where isCandidate(w, selfPID: selfPID, ignoredIDs: ignoredIDs) && reaches(w.frame, onto: display) {
            if w.layer > 0 && !covers(w.frame, display: display) { continue }
            return covers(w.frame, display: display)
        }
        return false
    }

    /// Display IDs whose top bar should be hidden right now: any display on a native full-screen Space, or with a
    /// full-screen window in front on its desktop Space.
    /// Read front to back. A normal window can settle one display while a different display
    /// still needs a window behind it. Resolve identity and click-through only for contenders.
    public static func hiddenDisplays<S: Sequence>(_ displays: [Display], spaces: SpacesState, windows: S,
                                                   selfPID: Int32, ignoredIDs: Set<UInt32> = [],
                                                   accepts: (Window) -> Bool = { _ in true }) -> Set<UInt32>
        where S.Element == Window {
        var hidden = Set<UInt32>()
        var pending = displays.filter { d in
            guard spaces.has(d.key) else { return true }
            hidden.insert(d.id)
            return false
        }
        guard !pending.isEmpty else { return hidden }
        for w in windows where isCandidate(w, selfPID: selfPID, ignoredIDs: ignoredIDs) {
            var accepted: Bool?
            for i in pending.indices.reversed() {
                let d = pending[i]
                guard reaches(w.frame, onto: d.frame) else { continue }
                let coversDisplay = covers(w.frame, display: d.frame)
                guard w.layer == 0 || coversDisplay else { continue }
                if accepted == nil { accepted = accepts(w) }
                guard accepted == true else { break }
                if coversDisplay { hidden.insert(d.id) }
                pending.remove(at: i)
            }
            if pending.isEmpty { break }
        }
        return hidden
    }
}
