import AppKit
import BaneySpacesCore
import SwiftUI

/// The `tiling` settings as Settings shows and changes them. A change shows at once and is written in order behind it.
/// Main thread only.
final class TilingSettings: ObservableObject {
    static let shared = TilingSettings()

    @Published private(set) var tiling = SurfacesStore.shared.current.tiling
    /// Why the last change wasn't written.
    @Published private(set) var failed: String?
    /// Commands whose key macOS refused, and those whose key VoiceOver has now.
    @Published var refused: Set<String> = []
    @Published var toVoiceOver: Set<String> = []
    /// The command whose new key is waited for. While one is, Polycarp takes no tiling key, so it can be pressed.
    @Published var recording: String? { didSet { if oldValue != recording { onRecording() } } }
    var onRecording: () -> Void = {}
    private var writing = 0
    private var takeWork: DispatchWorkItem?
    private var dragging = false

    private init() {
        NotificationCenter.default.addObserver(forName: SurfacesStore.didChange, object: nil, queue: .main) { [weak self] _ in
            self?.take()
        }
    }

    private func take() { if writing == 0, !dragging { tiling = SurfacesStore.shared.current.tiling } }

    /// Updates live preview state during a slider drag without writing surfaces.json on every step.
    func preview(_ change: (inout Surfaces.Tiling) -> Void) {
        dragging = true
        takeWork?.cancel()
        change(&tiling)
    }

    /// Commits a slider change once dragging ends (or immediately on click/keyboard step).
    func commit(_ path: String, _ value: SurfaceValue, _ change: (inout Surfaces.Tiling) -> Void) {
        dragging = false
        set(path, value, change)
    }

    func set(_ path: String, _ value: SurfaceValue, _ change: (inout Surfaces.Tiling) -> Void) {
        takeWork?.cancel()
        change(&tiling)
        write { SurfacesOps.set("tiling." + path, value, file: SurfacesFile.path()).failure }
    }

    func toggle(_ n: Int) {
        let was = TilingOptions(tiling, agentWorkspace: Spaces.agentWorkspace), next = was.toggled(n)
        (tiling.on, tiling.off) = (next.on, next.off)
        write { Tiling.write(from: was, to: next) }
    }

    func setKey(_ name: String, _ text: String) {
        let writes = tiling.keyWrites(giving: name, text), chord = KeyChord(text)
        if let chord { for (other, c) in tiling.keys where c == chord { tiling.keys[other] = nil } }
        tiling.keys[name] = chord
        write {
            for w in writes { if let failure = SurfacesOps.set(w.path, w.value, file: SurfacesFile.path()).failure { return failure } }
            return nil
        }
    }

    private func write(_ go: @escaping () -> String?) {
        takeWork?.cancel()
        writing += 1
        Spaces.writer.async {
            let failure = go()
            DispatchQueue.main.async {
                self.failed = failure
                self.writing -= 1
                // The file's watcher may be a moment behind the write.
                if self.writing == 0 {
                    let work = DispatchWorkItem { [weak self] in self?.take() }
                    self.takeWork = work
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: work)
                }
            }
        }
    }
}

extension SurfacesOps.Result {
    var failure: String? { if case .failure(let f) = self { return f.message } else { return nil } }
}

/// Settings > Windows.
struct WindowsPane: View {
    @ObservedObject private var appearance = Appearance.shared
    @ObservedObject private var settings = TilingSettings.shared
    @State private var sliderEditing = false

    private var t: Surfaces.Tiling { settings.tiling }

    var body: some View {
        SettingsGroup("Tiling") {
            SettingsRow("Tile every workspace", help: toggleHelp) {
                Toggle("Tile every workspace", isOn: value({ t.enabled }) { v in settings.set("enabled", .bool(v)) { $0.enabled = v } }).labelsHidden()
            }
            SettingsRow("Workspaces", help: t.enabled ? "Deselect any that should float." : "Choose which ones to tile.") { workspaces }
            if let failed = settings.failed { SettingsNote("That wasn't saved: \(failed)", tone: .urgent) }
            LearnMore("Nothing is read or moved on a workspace that doesn't tile. Turning it off puts every window back where it was. A window that can't be resized, dialogs, full-screen windows and everything on the agent workspace are never tiled. Drag a tiled window onto another to trade places or to an edge to split it; hold the float key while you let go to leave it there.")
        }

        SettingsGroup("Layout") {
            SettingsBlock { TilingPreview(tiling: t).frame(maxWidth: .infinity) }
            SettingsBlock {
                VStack(alignment: .leading, spacing: 4) {
                    Picker("Style", selection: value({ t.style }) { v in settings.set("style", .string(v)) { $0.style = v } }) {
                        ForEach(TileStyle.allCases, id: \.rawValue) { Text($0.rawValue.capitalized).tag($0.rawValue) }
                    }
                    .pickerStyle(.segmented)
                    Text(styleHelp).font(Chrome.font(11.5)).foregroundStyle(Chrome.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .contain)
            }
            number("Space between windows", "gaps.inner", \.inner, 0...64)
            number("Space around them", "gaps.outer", \.outer, 0...64)
            SettingsRow("A workspace's only window", help: "Smart is a 16:10 shape in the middle of a wide display, and all of any other.") {
                Picker("A workspace's only window", selection: value({ lone }) { setLone($0) }) {
                    Text("Smart").tag("smart")
                    Text("All of it").tag("fill")
                    Text("A width").tag("points")
                }
                .labelsHidden()
            }
            if case .points(let w) = t.loneWidth {
                SettingsRow("Width") { stepper("Width", w, 400...6000, 50) { setLoneWidth($0) } }
            }
            SettingsRow("A new window goes", help: "Beside the window you are in.") {
                Picker("A new window goes", selection: value({ t.newWindow }) { v in settings.set("newWindow", .string(v)) { $0.newWindow = v } }) {
                    Text("Right or below").tag("after")
                    Text("Left or above").tag("before")
                }
                .labelsHidden()
            }
        }

        SettingsGroup("Never tiled") {
            ForEach(t.float, id: \.self) { id in
                SettingsRow(Self.name(of: id)) {
                    Button("Remove") { setFloat(t.float.filter { $0 != id }) }.accessibilityLabel("Remove \(Self.name(of: id))")
                }
            }
            SettingsRow("Add an app", help: "Its windows float, wherever you put them.") {
                Menu("Running Apps") {
                    ForEach(Self.running(without: t.float), id: \.id) { app in Button(app.name) { setFloat(t.float + [app.id]) } }
                }
            }
            SettingsRow("Hold to float a dragged window") {
                Picker("Hold to float a dragged window", selection: value({ t.floatModifier }) { v in
                    settings.set("floatModifier", .string(v.rawValue)) { $0.floatModifier = v }
                }) {
                    ForEach(Surfaces.Tiling.FloatModifier.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0) }
                }
                .labelsHidden()
            }
        }

        TilingRulesGroup()
    }

    private var toggleHelp: String {
        t.keys["toggle"].map { "\($0.symbols) toggles tiling on the current workspace." } ?? "Tile windows side by side."
    }

    private var workspaces: some View {
        let options = TilingOptions(t, agentWorkspace: Spaces.agentWorkspace)
        return HStack(spacing: 4) {
            ForEach(1...9, id: \.self) { n in
                let on = options.tiles(n)
                let agent = n == options.agentWorkspace
                Button { settings.toggle(n) } label: {
                    Text("\(n)").font(Chrome.font(12, on ? .semibold : .regular)).frame(width: 24, height: 24)
                        .foregroundStyle(agent ? Chrome.muted : (on ? Chrome.wash() : Chrome.wash(0.7)))
                        .background(Chrome.shape(.settingsCell, continuous: false).fill(on ? Chrome.lit(Chrome.accent, 0.28) : Chrome.cell(0.12)))
                        .overlay(Chrome.shape(.settingsCell, continuous: false).strokeBorder(
                            on ? Chrome.focusEdge(Chrome.accent) : Chrome.edge(0.12),
                            lineWidth: Chrome.width(.settingsCell, focused: on)))
                }
                .buttonStyle(.plain)
                .disabled(agent)
                .opacity(agent ? 0.45 : 1)
                .accessibilityLabel("Workspace \(n)")
                .accessibilityValue(agent ? "the agent workspace, never tiled" : on ? "tiles" : "doesn't tile")
            }
        }
    }

    private var styleHelp: String {
        switch TileStyle(rawValue: t.style) ?? .dwindle {
        case .dwindle: "A new window halves the one you are in."
        case .columns: "Windows stand side by side at full height."
        case .main: "One large window beside a stack of the rest."
        case .scrolling: "Columns in a strip wider than the screen. Going to a window scrolls it in."
        case .floating: "Windows stay where you put them. The focus keys still work."
        }
    }

    private var lone: String {
        switch t.loneWidth {
        case .smart: "smart"
        case .fill: "fill"
        case .points: "points"
        }
    }

    private func setLone(_ v: String) {
        switch v {
        case "fill": settings.set("loneWidth", .string(v)) { $0.loneWidth = .fill }
        case "points": setLoneWidth(1400)
        default: settings.set("loneWidth", .string("smart")) { $0.loneWidth = .smart }
        }
    }

    private func setLoneWidth(_ w: Int) { settings.set("loneWidth", .string("points:\(w)")) { $0.loneWidth = .points(w) } }

    private func setFloat(_ apps: [String]) {
        settings.set("float", .array(apps.map { .string($0) })) { $0.float = apps }
    }

    private func value<T>(_ get: @escaping () -> T, _ set: @escaping (T) -> Void) -> Binding<T> { Binding(get: get, set: set) }

    private func number(_ label: String, _ path: String, _ key: WritableKeyPath<Surfaces.Tiling, Int>, _ range: ClosedRange<Int>) -> some View {
        let current = t[keyPath: key]
        return SettingsRow(label) {
            HStack(spacing: 8) {
                Slider(value: Binding(
                    get: { Double(current) },
                    set: { v in
                        let snapped = min(max(Int((v / 2).rounded()) * 2, range.lowerBound), range.upperBound)
                        guard snapped != t[keyPath: key] else { return }
                        if sliderEditing {
                            settings.preview { $0[keyPath: key] = snapped }
                        } else {
                            settings.commit(path, .number(Double(snapped))) { $0[keyPath: key] = snapped }
                        }
                    }), in: Double(range.lowerBound)...Double(range.upperBound), step: 2, onEditingChanged: { editing in
                    sliderEditing = editing
                    if !editing {
                        let v = settings.tiling[keyPath: key]
                        settings.commit(path, .number(Double(v))) { $0[keyPath: key] = v }
                    }
                })
                    .frame(width: 120)
                    .accessibilityLabel(label)
                    .accessibilityValue("\(current) points")
                Text("\(current) pt").font(Chrome.font(12).monospacedDigit()).foregroundStyle(Chrome.muted).frame(width: 40, alignment: .trailing)
            }
        }
    }

    private func stepper(_ label: String, _ n: Int, _ range: ClosedRange<Int>, _ step: Int, _ set: @escaping (Int) -> Void) -> some View {
        Stepper(value: value({ n }, { set(min(max($0, range.lowerBound), range.upperBound)) }), in: range, step: step) {
            Text("\(n) pt").font(Chrome.font(12).monospacedDigit()).foregroundStyle(Chrome.muted)
        }
        .accessibilityLabel(label)
        .accessibilityValue("\(n) points")
    }

    static func name(of bundle: String) -> String {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle) else { return bundle }
        return FileManager.default.displayName(atPath: url.path)
    }

    private static func running(without listed: [String]) -> [(id: String, name: String)] {
        NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }.compactMap { app in
            guard let id = app.bundleIdentifier, !listed.contains(id), id != Product.bundleID else { return nil }
            return (id, app.localizedName ?? id)
        }.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }
}

/// Live miniature desktop laid out by the tiling layout engine itself.
struct TilingPreview: View {
    @ObservedObject private var appearance = Appearance.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var tiling: Surfaces.Tiling
    @State private var windowCount = 4

    // Wide (>2:1) canvas so Smart loneWidth demonstrates its 16:10 centering via TilingOptions.lone.width(in:).
    private static let area = CGRect(x: 0, y: 0, width: 1920, height: 900)
    private static let barHeight: CGFloat = 14

    /// Windows as a person leaves them, for `floating`.
    private static let loose: [(id: WindowID, frame: CGRect)] = [
        (2, CGRect(x: 140, y: 80, width: 840, height: 480)), (3, CGRect(x: 980, y: 150, width: 740, height: 420)),
        (4, CGRect(x: 280, y: 420, width: 700, height: 390)), (1, CGRect(x: 640, y: 260, width: 800, height: 450)),
    ]

    private var frames: [(id: WindowID, frame: CGRect, offscreen: Bool)] {
        let o = TilingOptions(tiling, agentWorkspace: nil)
        let ids = (1...windowCount).map { WindowID($0) }
        if o.style == .floating { return Self.loose.filter { ids.contains($0.id) }.map { ($0.id, $0.frame, false) } }
        var l = TileLayout(style: o.style)
        l.sync(ids, focused: 1, area: Self.area)
        let loneMax = o.lone.width(in: Self.area).map { CGSize(width: $0, height: .infinity) }
        let raw = l.frames(in: Self.area, gaps: o.gaps, loneMax: loneMax)
        return raw.sorted { $0.key < $1.key }.map { item -> (id: WindowID, frame: CGRect, offscreen: Bool) in
            (item.key, item.value, item.value.maxX > Self.area.maxX + 1)
        }
    }

    var body: some View {
        let scale = 0.15
        let desktopW = Self.area.width * scale
        let desktopH = Self.area.height * scale
        VStack(spacing: 10) {
            VStack(spacing: 0) {
                // Miniature Polycarp top bar
                HStack(spacing: 4) {
                    Capsule().fill(Chrome.accent).frame(width: 10, height: 4)
                    Capsule().fill(Chrome.wash(0.28)).frame(width: 6, height: 4)
                    Capsule().fill(Chrome.wash(0.28)).frame(width: 6, height: 4)
                    Spacer()
                    Capsule().fill(Chrome.wash(0.32)).frame(width: 24, height: 4)
                }
                .padding(.horizontal, 8)
                .frame(height: Self.barHeight)
                .background(Chrome.panel(0.92))

                ZStack(alignment: .topLeading) {
                    Chrome.cell(0.14)
                    ForEach(frames, id: \.id) { w in
                        let active = w.id == 1
                        VStack(spacing: 0) {
                            HStack(spacing: 2) {
                                Circle().fill(active ? Chrome.accent : Chrome.wash(0.25)).frame(width: 3, height: 3)
                                Circle().fill(Chrome.wash(0.2)).frame(width: 3, height: 3)
                                Spacer()
                            }
                            .padding(.horizontal, 4)
                            .padding(.top, 3)
                            Spacer()
                        }
                        .frame(width: max(6, w.frame.width * scale), height: max(6, w.frame.height * scale))
                        .background(Chrome.shape(.settingsCell).fill(active ? Chrome.lit(Chrome.accent, 0.24) : Chrome.panel(0.88)))
                        .overlay(Chrome.shape(.settingsCell).strokeBorder(
                            active ? Chrome.focusEdge(Chrome.accent) : Chrome.edge(0.22),
                            lineWidth: Chrome.width(.settingsCell, focused: active)))
                        .opacity(w.offscreen ? 0.42 : 1)
                        .offset(x: w.frame.minX * scale, y: w.frame.minY * scale)
                    }
                }
                .frame(width: desktopW, height: desktopH)
                .clipped()
            }
            .frame(width: desktopW)
            .clipShape(Chrome.shape(.settingsTile))
            .overlay(Chrome.shape(.settingsTile).strokeBorder(Chrome.edge(0.22), lineWidth: Chrome.width(.settingsTile, focused: false)))

            Picker("Preview windows", selection: $windowCount) {
                Text("1 window").tag(1)
                Text("2 windows").tag(2)
                Text("4 windows").tag(4)
            }
            .pickerStyle(.segmented).labelsHidden().frame(width: 220)
        }
        .animation(reduceMotion ? nil : Chrome.ease(0.15), value: tiling)
        .animation(reduceMotion ? nil : Chrome.ease(0.15), value: windowCount)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(windowCount) windows in the \(tiling.style) style")
    }
}

/// Settings > Keys > Tiling: each command and its key. Click a key, then press the new one; Delete leaves it none.
struct TilingKeysGroup: View {
    @ObservedObject private var appearance = Appearance.shared
    @ObservedObject private var settings = TilingSettings.shared
    @State private var said: String?
    @State private var monitor: Any?

    var body: some View {
        SettingsGroup("Tiling") {
            if let said { SettingsNote(said, tone: .urgent) }
            if let failed = settings.failed { SettingsNote("That wasn't saved: \(failed)", tone: .urgent) }
            ForEach(TilingKeys.all, id: \.name) { command in
                SettingsRow(command.title, help: help(command.name)) {
                    Button { settings.recording == command.name ? stop() : record(command.name) } label: {
                        Text(settings.recording == command.name ? "Press a key" : settings.tiling.keys[command.name]?.symbols ?? "None")
                            .font(Chrome.font(12)).frame(minWidth: 76)
                    }
                    .accessibilityLabel("\(command.title): \(settings.tiling.keys[command.name]?.symbols ?? "no key")")
                }
            }
            LearnMore("Click a key, then press the new one. Delete takes the key away and Escape leaves it as it was. A key needs ⌃ and another modifier, or ⌘ and ⌥, so it takes nothing from the app in front. While no workspace tiles only the first key is taken. With VoiceOver on, keys with ⌃⌥ stay VoiceOver's.")
        }
        .onDisappear { stop() }
    }

    private func help(_ name: String) -> String? {
        if settings.refused.contains(name) { return "Another app has this key." }
        return settings.toVoiceOver.contains(name) ? "VoiceOver has this key while it is on." : nil
    }

    private func record(_ name: String) {
        stop()
        said = nil
        settings.recording = name
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
            if event.keyCode == 53, flags.isEmpty { stop(); return nil }
            if event.keyCode == 51, flags.isEmpty { settings.setKey(name, ""); stop(); return nil }
            switch KeyChord.read(keyCode: Int(event.keyCode), ctrl: flags.contains(.control), opt: flags.contains(.option),
                                 shift: flags.contains(.shift), cmd: flags.contains(.command)) {
            case .failure(let p): said = p.message
            case .success(let chord):
                let other = TilingKeys.all.first { $0.name != name && settings.tiling.keys[$0.name] == chord }
                settings.setKey(name, chord.text)
                said = other.map { "\(chord.symbols) was: \($0.title). That one has no key now." }
                stop()
            }
            return nil
        }
    }

    private func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        settings.recording = nil
    }
}
