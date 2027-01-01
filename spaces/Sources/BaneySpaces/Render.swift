import AppKit
import BaneySpacesCore
import SwiftUI

/// `BaneySpaces --render <folder>` draws the overview, still and mid-drag, with sample windows
/// into PNGs, for the README and the website. It never touches real windows.
@MainActor
enum Render {
    static func run(into folder: URL) -> Int32 {
        if let asked = ProcessInfo.processInfo.environment["BANEYSPACES_RENDER_MOVE_HELPER"] { return MoveTiming.help(asked) }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // BANEYSPACES_RENDER_ICONS=<folder of theme.json files> draws the app icon in each theme, light and dark
        // (scripts/render-icons.sh makes the folder from themes/), and the icon with no theme. Nothing else is drawn.
        if let themes = ProcessInfo.processInfo.environment["BANEYSPACES_RENDER_ICONS"] {
            return renderIcons(themes: URL(fileURLWithPath: themes), into: folder)
        }
        // Run from `swift build` rather than the app bundle, macOS hands out a generic folder for
        // the app icon; settings would show that. Use the repo's icon when it's there.
        if Bundle.main.bundleURL.pathExtension != "app", let icon = NSImage(contentsOfFile: "../brand/export/macos/icon-512.png") {
            NSApp.applicationIconImage = icon
        }
        // BANEYSPACES_RENDER_SAMPLE=reported draws seven windows on workspace 1 and none elsewhere.
        let sample = ProductRenderPlan.windows(ProductRenderPlan.sample(named: ProcessInfo.processInfo.environment["BANEYSPACES_RENDER_SAMPLE"]))
        // Product shots always show the default look, whatever this Mac has picked.
        Appearance.shared.useDefaultLookWithoutSaving()
        // BANEYSPACES_RENDER_POLYCARP=<theme.json> draws what an install really shows: `polycarp theme set` writes this file.
        if let path = ProcessInfo.processInfo.environment["BANEYSPACES_RENDER_POLYCARP"],
           case .theme(let theme) = PolycarpThemeFile.load(path: path) {
            Appearance.shared.usePolycarp(theme)
        }
        PermissionsModel.shared.useRenderSample()
        DefaultAppsStore.shared.useRenderSample()
        // BANEYSPACES_RENDER_THEME=omarchy|minimal draws the same shots in that theme (a check, saved nowhere).
        if let t = ProcessInfo.processInfo.environment["BANEYSPACES_RENDER_THEME"], let id = ThemeID(rawValue: t) {
            Appearance.shared.settings.theme = id
        }
        // BANEYSPACES_RENDER_PALETTE=<name> likewise picks a palette.
        if let p = ProcessInfo.processInfo.environment["BANEYSPACES_RENDER_PALETTE"], PaletteCatalog.shared.named(p) != nil {
            Appearance.shared.settings.colorPalette = p
        }
        // BANEYSPACES_RENDER_STYLE=<style.css> draws the same shots with that sheet in force. Without it no sheet is read.
        if let path = ProcessInfo.processInfo.environment["BANEYSPACES_RENDER_STYLE"] {
            StyleSheetStore.shared.start(path: path, firstLookWithin: 2, log: { print($0) })
        }
        Styles.shared.sync()
        let model = ViewerModel()
        model.current = 1
        var id: WindowID = 100
        model.tiles = ProductRenderPlan.tiles(from: sample.mapValues { windows in
            windows.map { w in
                id += 1
                model.icons[id] = NSWorkspace.shared.icon(forFile: w.path)
                return Spaces.Entry(id: id, pid: 0, app: w.app, title: w.title)
            }
        })
        let size = CGSize(width: 1512, height: 945)
        // Tile frames as the live layout places them, so the drag image can light its target.
        // Drawn by AppKit in an offscreen window (never shown), so colors match the live app.
        // BANEYSPACES_RENDER_ONLY=<prefix> draws only the images whose names start with it.
        let only = ProcessInfo.processInfo.environment["BANEYSPACES_RENDER_ONLY"] ?? ""
        func save(_ view: some View, _ name: String, _ size: CGSize, scale: CGFloat? = nil) -> Bool {
            guard name.hasPrefix(only) else { return true }
            let height: CGFloat? = size.height == 0 ? nil : size.height
            let framed = view.frame(width: size.width, height: height).environment(\.colorScheme, Chrome.scheme).environment(\.controlActiveState, .key)
                .transformEnvironment(\.displayScale) { if let scale { $0 = scale } }
            let host = NSHostingView(rootView: framed)
            // Height 0 means "as tall as the content".
            let size = size.height == 0 ? CGSize(width: size.width, height: host.fittingSize.height) : size
            let window = RenderWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless],
                                      backing: .buffered, defer: false)
            window.appearance = NSAppearance(named: Chrome.scheme == .dark ? .darkAqua : .aqua)
            window.contentView = host
            host.frame = NSRect(origin: .zero, size: size)
            host.layoutSubtreeIfNeeded()
            RunLoop.current.run(until: Date().addingTimeInterval(0.3))
            // `scale` draws at that many pixels a point, whatever the screen's own (1x and 2x checks of thin lines).
            let made = scale.flatMap { k in
                NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * k), pixelsHigh: Int(size.height * k),
                                 bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                 bytesPerRow: 0, bitsPerPixel: 0)
            }
            made?.size = size
            guard let rep = made ?? host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return false }
            host.cacheDisplay(in: host.bounds, to: rep)
            let png = rep.representation(using: .png, properties: [:])
            return (try? png?.write(to: folder.appendingPathComponent(name))) != nil
        }
        if let r = ProcessInfo.processInfo.environment["BANEYSPACES_RENDER_SETTINGS_TIMING"].flatMap(Int.init) {
            return SettingsTiming.run(rounds: r)
        }
        if let r = ProcessInfo.processInfo.environment["BANEYSPACES_RENDER_THEME_RELOAD"].flatMap(Int.init) {
            return ThemeReloadTiming.run(rounds: r)
        }
        if let r = ProcessInfo.processInfo.environment["BANEYSPACES_RENDER_MOVE_TIMING"].flatMap(Int.init) {
            return MoveTiming.run(rounds: r)
        }
        if let r = ProcessInfo.processInfo.environment["BANEYSPACES_RENDER_LAUNCHER_TIMING"].flatMap(Int.init) {
            return LauncherTiming.run(rounds: r)
        }
        // BANEYSPACES_RENDER_OPEN_TIMING=<rounds> times opening the launcher and the switcher instead.
        if let r = ProcessInfo.processInfo.environment["BANEYSPACES_RENDER_OPEN_TIMING"].flatMap(Int.init) {
            return OpenTiming.run(rounds: max(r, 1))
        }
        // BANEYSPACES_RENDER_TILE_TIMING=<rounds> times tiling a workspace of helper windows instead.
        if let r = ProcessInfo.processInfo.environment["BANEYSPACES_RENDER_TILE_TIMING"].flatMap(Int.init) {
            return TilingTiming.run(rounds: r)
        }
        // BANEYSPACES_RENDER_STYLE_PROOF=1 draws every style sheet selector and property instead, and fails on one that shows nothing.
        if ProcessInfo.processInfo.environment["BANEYSPACES_RENDER_STYLE_PROOF"] == "1" { return StyleProof.run() }
        // BANEYSPACES_RENDER_SWATCHES=1 checks only what the workspace colors sit on in dark mode (scripts/swatch-check.sh).
        if ProcessInfo.processInfo.environment["BANEYSPACES_RENDER_SWATCHES"] == "1" { return SwatchCheck.run(into: folder) }
        // BANEYSPACES_RENDER_THEME_EDITOR=<user theme> draws only the theme editor and the Appearance tab, light and dark.
        if let name = ProcessInfo.processInfo.environment["BANEYSPACES_RENDER_THEME_EDITOR"], !name.isEmpty {
            return ThemeEditorRender.run(name) { save($0, $1, $2) }
        }
        guard save(ViewerView(model: model, stillBackdrop: true), "overview.png", size) else { return 1 }

        // The same overview mid-drag: Mail's window on its way to workspace 6. A sample with no
        // window to drag skips the drag and carry shots and draws the rest.
        if let source = ProductRenderPlan.dragSource(in: model.tiles) {
            // Mirrors ViewerView's layout: 48pt padding, 20pt gaps, a 40pt footer.
            let pad: CGFloat = 48, gap: CGFloat = 20, footer: CGFloat = 40
            let gridWidth: CGFloat = min(size.width, 1600) - 2 * pad
            let tileW: CGFloat = (gridWidth - 2 * gap) / 3
            let tileH: CGFloat = (size.height - 2 * pad - footer - 2 * gap) / 3
            let targetX: CGFloat = pad + 2 * (tileW + gap)
            let targetY: CGFloat = pad + tileH + gap
            let target = CGRect(x: targetX, y: targetY, width: tileW, height: tileH)
            model.tileFrames = [6: target]
            model.drag = ViewerModel.Drag(entry: source.entry, from: source.workspace, location: CGPoint(x: target.midX - 40, y: target.midY + 10))
            guard save(ViewerView(model: model, stillBackdrop: true), "overview-drag.png", size) else { return 1 }
            // A window carried up by its title bar opens the same view; the footer says what letting go does.
            model.carrying = true
            guard save(ViewerView(model: model, stillBackdrop: true), "overview-carry.png", size) else { return 1 }
            model.carrying = false
            model.drag = nil
        }

        let setup = SetupModel()
        setup.trusted = true
        setup.aeroSpaceRunning = false
        setup.started = true
        setup.modifier = .command
        setup.conflicts = []
        setup.desktops = 1
        setup.openAtLogin = true
        setup.viewerKeys = true
        setup.parkedApps = { [.init(id: "com.apple.Safari", name: "Safari", on: false, animates: false),
                            .init(id: "com.example.automation", name: "Automation Helper", on: true, animates: false),
                            .init(id: "com.mitchellh.ghostty", name: "Ghostty", on: true, animates: true)] }
        setup.update = .init(have: "0.4.0 (abc1234)", daily: true, notice: UpdateNotice(name: "Polycarp 0.4.0 (2026-11-25)", installing: false))
        setup.finished = [.init(id: "a", label: "Claude Code · polycarp")]
        guard save(SetupView(model: setup, close: {}).background(Color(nsColor: .windowBackgroundColor)),
                   "setup.png", SettingsSidebar.windowSize) else { return 1 }
        // Each settings tab, for checks.
        for tab in SettingsTab.allCases.dropFirst() {
            setup.tab = tab
            guard save(SetupView(model: setup, close: {}).background(Color(nsColor: .windowBackgroundColor)),
                       "setup-\(tab.slug).png", SettingsSidebar.windowSize) else { return 1 }
        }
        // Every row, past the window's height.
        setup.tab = .defaults
        guard save(SetupView(model: setup, close: {}, height: 860).background(Color(nsColor: .windowBackgroundColor)),
                   "setup-default-apps-all.png", CGSize(width: SettingsSidebar.windowSize.width, height: 860)) else { return 1 }
        setup.tab = .keys
        guard save(SetupView(model: setup, close: {}, height: 1300).background(Color(nsColor: .windowBackgroundColor)),
                   "setup-keys-all.png", CGSize(width: SettingsSidebar.windowSize.width, height: 1300)) else { return 1 }
        setup.tab = .general
        // The shortcut sheet with tiling on, in three columns and in five: Windows goes on in the next column.
        var tiled = Surfaces.defaults
        tiled.tiling.enabled = true
        for count in [3, 5] {
            let sheet = KeysSheetView(modifier: "⌃⌥", count: count, given: Keymap.rows(tiled)).environment(\.colorScheme, .dark)
            guard save(sheet, "keys-sheet-\(count).png", NSHostingView(rootView: sheet).fittingSize) else { return 1 }
        }
        // The ⌘Tab workspace switcher, second tile selected.
        let switcher = SwitcherModel()
        let icon = { (path: String) in NSWorkspace.shared.icon(forFile: path) }
        switcher.tiles = [
            .init(n: 1, icons: [icon("/Applications/Safari.app"), icon("/System/Applications/Notes.app"), icon("/System/Applications/Utilities/Terminal.app")], count: 3, isCurrent: true),
            .init(n: 2, icons: [icon("/System/Applications/Mail.app"), icon("/System/Applications/Calendar.app")], count: 2, isCurrent: false),
            .init(n: 5, icons: [icon("/System/Applications/Photos.app")], count: 1, isCurrent: false),
            .init(n: 3, icons: [icon("/System/Applications/Music.app")], count: 1, isCurrent: false),
        ]
        switcher.selected = 1
        guard save(SwitcherView(model: switcher), "switcher.png", CGSize(width: max(520, Styles.shared.book.switcher.panelSize(tileCount: 4, maxWidth: 1512).width), height: 0)) else { return 1 }

        // The ⌘Tab app switcher across workspaces, Mail selected.
        let appSwitcher = SwitcherModel()
        appSwitcher.mode = .apps
        // Ghostty is on workspaces 1 and 4 (two windows there): two entries, told apart by color.
        appSwitcher.apps = [("Safari", "/Applications/Safari.app", 1, 1, false), ("Ghostty", "/System/Applications/Utilities/Terminal.app", 4, 2, true),
                            ("Mail", "/System/Applications/Mail.app", 2, 1, false), ("Ghostty", "/System/Applications/Utilities/Terminal.app", 1, 1, true),
                            ("Music", "/System/Applications/Music.app", 3, 1, false), ("Maps", "/System/Applications/Maps.app", 7, 1, false)]
            .enumerated().map { i, a in SwitcherModel.AppTile(pid: a.4 ? 99 : pid_t(i + 1), name: a.0, icon: icon(a.1), workspace: a.2, windows: a.3, isSplit: a.4) }
        appSwitcher.selected = 1
        guard save(SwitcherView(model: appSwitcher).padding(30), "switcher-apps.png", CGSize(width: 820, height: 0)) else { return 1 }
        // The same switcher as an image sequence (selection 0→1→2→3), for `ffmpeg -framerate 2 -i switcher-seq-%02d.png`.
        for frame in ProductRenderPlan.switcherSequence(tileCount: appSwitcher.apps.count) {
            appSwitcher.selected = frame.selected
            guard save(SwitcherView(model: appSwitcher).padding(30), frame.name, CGSize(width: 820, height: 0)) else { return 1 }
        }

        // The Ledger top bar, on a screen without a notch and on one with it (the middle sits on the camera's right).
        let topBar = TopBarModel()
        topBar.occupied = [1, 2, 4]
        topBar.now = Calendar.current.date(from: DateComponents(year: 2026, month: 11, day: 21, hour: 9, minute: 12)) ?? Date()
        if let screen = NSScreen.main, let id = screen.displayID {
            topBar.current[id] = 2
            guard save(TopBarView(model: topBar, display: id, screen: screen, sides: nil).background(Color(white: 0.35)), "topbar.png", CGSize(width: 1512, height: 24)) else { return 1 }
            guard save(TopBarView(model: topBar, display: id, screen: screen, sides: (left: 656, right: 656)).background(Color(white: 0.35)), "topbar-notch.png", CGSize(width: 1512, height: 37)) else { return 1 }
            topBar.notices = "3"
            guard save(TopBarView(model: topBar, display: id, screen: screen, sides: nil).background(Color(white: 0.35)), "topbar-notices.png", CGSize(width: 1512, height: 26)) else { return 1 }
            for count in ["9", "10", "99+"] {
                topBar.notices = count
                guard save(TopBarView(model: topBar, display: id, screen: screen, sides: (left: 656, right: 656)).background(Color(white: 0.35)),
                           "topbar-notices-\(count).png", CGSize(width: 1512, height: 37)) else { return 1 }
            }
            // The bar as a working Mac has it: the front app's menus, its status items, the battery and a strip of workspaces.
            topBar.bar.left = [.mark, .workspaces, .split, .appMenus]
            topBar.bar.center = [.clock]
            topBar.bar.right = [.status, .split, .notifications]
            topBar.occupied = [1, 2, 3, 5, 7]
            topBar.notices = ""
            topBar.charge = .init(percent: 82, charging: false, onPower: false, lowPower: false)
            topBar.menus = BarMenus.items(["", "Ghostty", "File", "Edit", "View", "Window", "Help"])
            let apps = ["/System/Applications/Music.app", "/System/Applications/Messages.app", "/System/Applications/Notes.app",
                        "/System/Applications/Maps.app", "/System/Applications/Podcasts.app"]
            for (i, path) in apps.enumerated() { topBar.icons["sample.\(i)"] = icon(path) }
            topBar.status = apps.indices.map { BarStatus.Item(owner: "sample.\($0)", label: "App \($0)") }
                + [("wifi", "Wi-Fi"), ("sound", "Sound"), ("battery", "Battery"), ("controlcenter", "Control Center")]
                .map { BarStatus.Item(owner: "com.apple.controlcenter", identifier: "com.apple.menuextra." + $0.0, label: $0.1) }
            let sample = [("a", "Fix the window jump", "Claude needs your permission to use Bash"), ("b", "Polycarp browser import", ""), ("c", "Course site", "")]
                .map { id, title, notice in
                    var i = Item(id: id, bundleID: "com.apple.Terminal", appName: "Terminal", role: .terminal, kind: .terminal, group: id, title: title,
                                 detail: "~/code", activity: id == "a" ? .waiting : .working)
                    i.notice = notice
                    i.workspace = id == "c" ? 3 : 0
                    return i
                }
            topBar.agents = BarAgents(items: sample, unseen: ["a"])
            topBar.bar.right = [.agents, .status, .split, .notifications]
            for (name, sides, height) in [("topbar-full.png", nil, 26.0), ("topbar-full-notch.png", (left: 656.0, right: 656.0), 37.0),
                                          ("topbar-drawer.png", nil, 26.0), ("topbar-drawer-notch.png", (left: 656.0, right: 656.0), 37.0)]
                as [(String, (left: CGFloat, right: CGFloat)?, CGFloat)] {
                topBar.trayHeld = name.contains("drawer")
                topBar.bar.style = .islands
                guard save(TopBarView(model: topBar, display: id, screen: screen, sides: sides).background(Color(white: 0.35)), name.replacingOccurrences(of: "topbar-", with: "topbar-islands-"), CGSize(width: 1512, height: height)) else { return 1 }
                topBar.bar.style = .solid
                guard save(TopBarView(model: topBar, display: id, screen: screen, sides: sides).background(Color(white: 0.35)), name, CGSize(width: 1512, height: height)) else { return 1 }
            }
            // Moving a module (R-BA1): the clock, taken with ⌘, held over the right before the status row. The first
            // render measures the bar, the second draws the drag from what it measured.
            topBar.trayHeld = false
            topBar.bar.style = .islands
            for sides in [nil, (left: 656.0, right: 656.0)] as [(left: CGFloat, right: CGFloat)?] {
                let name = sides == nil ? "topbar-drag.png" : "topbar-drag-notch.png", height: CGFloat = sides == nil ? 26 : 37
                topBar.drag = nil
                guard save(TopBarView(model: topBar, display: id, screen: screen, sides: sides).background(Color(white: 0.35)), name, CGSize(width: 1512, height: height)) else { return 1 }
                if let m = topBar.measure[id], let clock = m.frames[.item(.center, 0)], let status = m.frames[.item(.right, 1)] {
                    topBar.drag = BarDrag(display: id, from: BarSlot(.center, 0), module: .clock, rows: m.rows(topBar.bar),
                                          grab: Double(clock.width) / 2, width: Double(clock.width), x: Double(status.minX) + 4)
                    guard save(TopBarView(model: topBar, display: id, screen: screen, sides: sides).background(Color(white: 0.35)), name, CGSize(width: 1512, height: height)) else { return 1 }
                }
            }
            topBar.drag = nil
            // Arrange mode (R-BA1): every module outlined, the island splits as grips, Done after the middle.
            topBar.arranging = true
            guard save(TopBarView(model: topBar, display: id, screen: screen, sides: nil).background(Color(white: 0.35)), "topbar-arrange.png", CGSize(width: 1512, height: 26)) else { return 1 }
            guard save(TopBarView(model: topBar, display: id, screen: screen, sides: (left: 656, right: 656)).background(Color(white: 0.35)), "topbar-arrange-notch.png", CGSize(width: 1512, height: 37)) else { return 1 }
            topBar.arranging = false
        }

        // The right of the bar for each battery case, at 1x and 2x, under SF Symbols' own battery at the bar's size:
        // the tray's chevron, Now Playing, Wi-Fi, the battery, Control Center, the bell and the date.
        if let screen = NSScreen.main, let id = screen.displayID {
            let cases: [(Int, Bool, Bool, Bool, Bool)] = [ // percent, charging, on power, Low Power, percent shown
                (100, false, false, false, false), (50, false, false, false, false), (5, false, false, false, false),
                (72, false, false, true, false), (80, true, true, true, false), (100, false, true, false, false),
                (82, false, false, false, true),
            ]
            let rows = cases.map { c -> TopBarModel in
                let m = TopBarModel()
                m.now = topBar.now
                m.bar.left = []
                m.bar.center = []
                m.bar.right = [.status, .split, .notifications, .split, .date]
                m.bar.batteryPercent = c.4
                m.charge = .init(percent: c.0, charging: c.1, onPower: c.2, lowPower: c.3)
                m.battery = BarText.battery(percent: c.0, charging: c.1, onPower: c.2) ?? ""
                for (i, path) in ["/System/Applications/Music.app", "/System/Applications/Notes.app"].enumerated() {
                    m.icons["sample.\(i)"] = icon(path)
                }
                m.status = (0..<2).map { BarStatus.Item(owner: "sample.\($0)", label: "App \($0)") }
                    + [("nowplaying", "Now Playing"), ("wifi", "Wi-Fi"), ("battery", "Battery"), ("controlcenter", "Control Center")]
                    .map { BarStatus.Item(owner: "com.apple.controlcenter", identifier: "com.apple.menuextra." + $0.0, label: $0.1) }
                return m
            }
            let sheet = VStack(alignment: .trailing, spacing: 4) {
                HStack(spacing: 10) {
                    Image(systemName: "battery.100percent").font(.system(size: CGFloat(BarGeometry.symbol), weight: .medium))
                    Image(systemName: "battery.50percent").font(.system(size: CGFloat(BarGeometry.symbol), weight: .medium))
                    Image(systemName: "battery.100percent.bolt").font(.system(size: CGFloat(BarGeometry.symbol), weight: .medium))
                }
                .foregroundStyle(Chrome.wash(0.88))
                .frame(height: 22)
                .padding(.horizontal, 12)
                .background(Chrome.panel(0.94), in: Chrome.shape(.overviewChip))
                ForEach(rows.indices, id: \.self) { i in
                    TopBarView(model: rows[i], display: id, screen: screen, sides: nil).frame(width: 760, height: 26)
                }
            }
            .padding(8)
            .background(Color(white: 0.35))
            for k in [1.0, 2.0] {
                guard save(sheet, "battery-\(Int(k))x.png", CGSize(width: 776, height: 22 + 4 + Double(rows.count) * 30 + 16), scale: k) else { return 1 }
            }
        }

        // The bar's `page` module: a page with its icon, one playing elsewhere and a download.
        if let screen = NSScreen.main, let id = screen.displayID {
            topBar.bar.style = .islands
            topBar.bar.left = [.mark, .workspaces, .split, .page]
            topBar.pages = [id: BrowserRender.page()]
            guard save(TopBarView(model: topBar, display: id, screen: screen, sides: nil).background(Color(white: 0.35)), "topbar-page.png", CGSize(width: 1512, height: 26)) else { return 1 }
        }

        // The bell's list: two apps with one quiet, then nothing new.
        let notices = NoticeWatcher()
        var shelf = NoticeShelf()
        for (app, bundle, title, subtitle, body) in [
            ("Calendar", "com.apple.iCal", "Choir practice", "", "In 15 minutes"),
            ("Mail", "com.apple.mail", "Anna Reed", "Saturday", "The hall is ours from nine, so bring the long table and the good coffee. I will have the keys and can let the others in if they come early."),
            ("Mail", "com.apple.mail", "Library", "", "Two books are ready to pick up."),
        ] {
            let node = NoticeNode(subrole: "AXNotificationCenterBanner", label: app + ", " + title, stacking: "bundleIdentifier=" + bundle, children: [
                NoticeNode(identifier: "title", text: title), NoticeNode(identifier: "subtitle", text: subtitle), NoticeNode(identifier: "body", text: body)])
            shelf.take(NoticeReader.read([node]), at: topBar.now)
        }
        shelf.add(BrowserRender.download(), opens: BrowserRender.page().now.downloads!.one, at: topBar.now)
        notices.icon = { $0.place == nil ? nil : NSImage(systemSymbolName: "tree.fill", accessibilityDescription: nil) }
        notices.sample(shelf, quiet: ["com.apple.Music": "Music"])
        guard save(AgentsList(model: topBar, room: 620, open: { _ in }) {}.padding(20), "agents.png", CGSize(width: 380, height: 0)) else { return 1 }
        guard save(BarCalendar(model: CalendarModel(now: topBar.now)) {}.padding(20), "calendar.png", CGSize(width: 316, height: 0)) else { return 1 }
        guard save(NoticeList(watcher: notices, room: 620) {}.padding(20), "notices.png", CGSize(width: 412, height: 0)) else { return 1 }
        if only.hasPrefix("notices") {
            shelf.see()
            for i in 1...NoticeShelf.most {
                let title = "Service update \(i) for people arriving at the north entrance this Saturday"
                let message = "The north entrance is closed. Follow the signs from the parking lot to the west door. The first shuttle leaves at 8:30. Contact the front desk if you need a ride."
                shelf.take(NoticeReader.read([NoticeNode(subrole: "AXNotificationCenterBanner", label: "Mail, \(title), \(message)")]), at: topBar.now)
            }
            notices.sample(shelf)
            guard save(NoticeList(watcher: notices, room: 620) {}.padding(20), "notices-full.png", CGSize(width: 412, height: 0)) else { return 1 }
        }
        notices.sample(NoticeShelf())
        guard save(NoticeList(watcher: notices, room: 620, trusted: true) {}.padding(20), "notices-empty.png", CGSize(width: 412, height: 0)) else { return 1 }

        // The switch HUD, landing on workspace 4.
        let hud = HUDModel()
        hud.current = 4
        hud.occupied = [1, 2, 3, 4, 5, 7]
        hud.icons = [icon("/System/Applications/Mail.app"), icon("/System/Applications/Utilities/Terminal.app"), icon("/System/Applications/Messages.app")]
        guard save(HUDView(model: hud).background(Color(white: 0.35)), "hud.png", CGSize(width: 260, height: 0)) else { return 1 }
        // The two toasts: work that finished after the launcher closed, and an agent that finished or needs you.
        guard save(Toast.Message(text: "Tea is installed", symbol: "checkmark.circle.fill").background(Color(white: 0.35)),
                   "toast.png", CGSize(width: 260, height: 0)) else { return 1 }
        guard save(ToastView(title: "Claude: finished", detail: "polycarp", bundleID: "com.apple.Terminal").background(Color(white: 0.2)),
                   "agent-notice.png", CGSize(width: 320, height: 64)) else { return 1 }

        // The ⌘Tab window bar: Tab held on Helium.
        let bar = SwitcherModel()
        bar.mode = .apps
        bar.windowBar = .init(pid: 1, name: "Helium", icon: icon("/Applications/Safari.app"),
                              windows: [.init(id: 1, title: "YouTube — I finally ported TypeScript to Go", workspace: 4),
                                        .init(id: 2, title: "baney75/polycarp pull request 3 · GitHub", workspace: 4),
                                        .init(id: 3, title: "Gmail — Inbox", workspace: 1)], selected: 1)
        guard save(SwitcherView(model: bar).padding(30), "switcher-windows.png", CGSize(width: 820, height: 0)) else { return 1 }
        // The same from a browser with the extension: each window's site icon on the browser's.
        for (i, symbol) in ["play.rectangle.fill", "chevron.left.forwardslash.chevron.right", "envelope.fill"].enumerated() {
            var w = bar.windowBar!.windows[i]
            w.site = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            bar.windowBar!.windows[i] = w
        }
        guard save(SwitcherView(model: bar).padding(30), "switcher-sites.png", CGSize(width: 820, height: 0)) else { return 1 }

        // ⌘Tab across windows: thirty on a small screen, so the cards are on one line.
        bar.windowBar = nil
        bar.mode = .windows
        bar.windows = (0..<30).map { i in
            let app = [("Safari", "/Applications/Safari.app"), ("Mail", "/System/Applications/Mail.app"), ("Notes", "/System/Applications/Notes.app")][i % 3]
            return .init(id: WindowID(i + 1), title: "\(app.0) window \(i + 1)", workspace: i % 9 + 1, app: app.0, icon: icon(app.1))
        }
        for (count, name) in [(30, "switcher-all-windows.png"), (7, "switcher-few-windows.png")] {
            bar.windows = Array(bar.windows.prefix(count))
            bar.selected = 1
            guard save(SwitcherView(model: bar), name, bar.grid.size) else { return 1 }
        }

        // The launcher: the opening menu, then a search.
        let launcher = LauncherModel(actions: LauncherActions())
        launcher.prepare(scope: .root)
        let launcherShot = CGSize(width: LauncherView.size(Styles.shared.book.launcher.panel, within: 1512).width + 60, height: 0)
        guard save(LauncherView(model: launcher).frame(height: 512).padding(30).background(Color(white: 0.3)), "launcher.png", launcherShot) else { return 1 }
        launcher.query = "ma"
        guard save(LauncherView(model: launcher).frame(height: 512).padding(30).background(Color(white: 0.3)), "launcher-search.png", launcherShot) else { return 1 }
        // What the browsers running the Polycarp extension have open, beside the apps: a better match goes above them.
        let pages = LauncherModel(actions: BrowserRender.actions())
        pages.prepare(scope: .root)
        for (typed, name) in [("orchard", "launcher-browser.png"), ("map", "launcher-browser-below.png"), ("page", "launcher-share.png")] {
            pages.query = typed
            guard save(LauncherView(model: pages).frame(height: 512).padding(30).background(Color(white: 0.3)), name, launcherShot) else { return 1 }
        }
        // A quick look at a page's text.
        guard save(PagePeekView(page: BrowserRender.text(), site: "guide.example").frame(width: 680, height: 420).padding(30)
            .background(Color(white: 0.3)), "page-peek.png", CGSize(width: 740, height: 0)) else { return 1 }
        // A coding agent by name, offered in your terminal.
        launcher.agents = ["claude": "/usr/local/bin/claude", "codex": "/usr/local/bin/codex"]
        launcher.query = "claude"
        guard save(LauncherView(model: launcher).frame(height: 512).padding(30).background(Color(white: 0.3)), "launcher-agents.png", launcherShot) else { return 1 }

        // Bangs: typing "!", then a question for the default agent.
        launcher.query = "!y"
        guard save(LauncherView(model: launcher).frame(height: 512).padding(30).background(Color(white: 0.3)), "launcher-bangs.png", launcherShot) else { return 1 }
        // The default apps: a job by its name, and a prompt for the agent.
        launcher.query = "browser"
        guard save(LauncherView(model: launcher).frame(height: 512).padding(30).background(Color(white: 0.3)), "launcher-role.png", launcherShot) else { return 1 }
        launcher.query = "> fix the build"
        guard save(LauncherView(model: launcher).frame(height: 512).padding(30).background(Color(white: 0.3)), "launcher-ask.png", launcherShot) else { return 1 }
        launcher.query = "sunset photos"
        guard save(LauncherView(model: launcher).frame(height: 512).padding(30).background(Color(white: 0.3)), "launcher-web.png", launcherShot) else { return 1 }

        // The first thing a new person sees: permission not granted yet.
        let fresh = SetupModel()
        fresh.trusted = false
        fresh.aeroSpaceRunning = false
        fresh.modifier = .command
        fresh.conflicts = []
        fresh.desktops = 1
        fresh.openAtLogin = false
        fresh.viewerKeys = true
        guard save(SetupView(model: fresh, close: {}).background(Color(nsColor: .windowBackgroundColor)),
                   "setup-first-run.png", SettingsSidebar.windowSize) else { return 1 }
        fresh.trusted = true
        fresh.modifier = .controlOption
        guard save(SetupView(model: fresh, close: {}).background(Color(nsColor: .windowBackgroundColor)),
                   "setup-starting.png", SettingsSidebar.windowSize) else { return 1 }
        fresh.aeroSpaceRunning = true
        guard save(SetupView(model: fresh, close: {}).background(Color(nsColor: .windowBackgroundColor)),
                   "setup-blocked.png", SettingsSidebar.windowSize) else { return 1 }
        fresh.aeroSpaceRunning = false
        fresh.started = true
        fresh.conflicts = ["Workspace shortcut in use"]
        guard save(SetupView(model: fresh, close: {}).background(Color(nsColor: .windowBackgroundColor)),
                   "setup-conflict.png", SettingsSidebar.windowSize) else { return 1 }
        // The whole Permissions section, Optional open, at the section's width.
        let pane = PermissionsPane(optionalOpen: true).padding(28).frame(width: SettingsSidebar.windowSize.width - SettingsSidebar.width)
            .foregroundStyle(Chrome.wash()).tint(Chrome.accent).background(Chrome.panel())
        guard save(pane, "permissions-pane.png", CGSize(width: SettingsSidebar.windowSize.width - SettingsSidebar.width, height: 0)) else { return 1 }

        // The drag helper beside System Settings: the tile, then the check once the permission is on.
        let helper = HelperViewModel()
        helper.appURL = Bundle.main.bundleURL.pathExtension == "app" ? Bundle.main.bundleURL : URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app")
        guard save(HelperView(model: helper), "permission-helper.png", PermissionHelper.size) else { return 1 }
        helper.done = true
        guard save(HelperView(model: helper), "permission-helper-done.png", PermissionHelper.size) else { return 1 }

        // The welcome window, as a new person sees it.
        let welcome = WelcomeModel()
        welcome.granted = [.accessibility]
        guard save(WelcomeView(model: welcome), "welcome.png", CGSize(width: 560, height: 0)) else { return 1 }

        // The idle screen at 9:41 on a 1512-point laptop screen: Martyr Night with embers, and one verse on black.
        let idleAt = Calendar.current.date(from: DateComponents(year: 2026, month: 11, day: 21, hour: 21, minute: 41)) ?? Date()
        let idleSize = CGSize(width: 1512, height: 982)
        var idle = Surfaces.defaults.idle
        guard save(IdleView(settings: idle, machine: "Rectory1", size: idleSize, backdrop: nil, at: idleAt), "idle-night.png", idleSize) else { return 1 }
        idle.style = .verse
        guard save(IdleView(settings: idle, machine: "Rectory1", size: idleSize, backdrop: nil, at: idleAt), "idle-verse.png", idleSize) else { return 1 }
        idle.style = .theme
        guard save(IdleView(settings: idle, machine: "Rectory1", size: idleSize, backdrop: nil, at: idleAt), "idle-theme.png", idleSize) else { return 1 }
        return 0
    }

    static func renderIcons(themes: URL, into folder: URL) -> Int32 {
        var made = [("icon-no-theme.png", ThemeIcon.brand)]
        let files = (try? FileManager.default.contentsOfDirectory(atPath: themes.path)) ?? []
        for file in files.sorted() where file.hasSuffix(".json") {
            guard case .theme(let theme) = PolycarpThemeFile.load(path: themes.appendingPathComponent(file).path) else {
                print("render: \(file) is not a theme"); return 1
            }
            for dark in [false, true] {
                made.append(("icon-\(file.dropLast(5))-\(dark ? "dark" : "light").png", ThemeIcon.colors(theme, systemDark: dark)))
            }
        }
        for (name, colors) in made {
            guard let png = ThemeIcon.png(colors, pixels: 512), (try? png.write(to: folder.appendingPathComponent(name))) != nil else {
                print("render: \(name) not written"); return 1
            }
            let ratio = colors.background.contrast(with: colors.mark)
            print("\(name) \(colors.background.hex) \(colors.mark.hex) \(String(format: "%.2f", ratio)):1")
        }
        return 0
    }
}

/// Draws its controls as they look in the window you're using. A window that's never on screen is otherwise inactive, and
/// every switch and button comes out gray.
final class RenderWindow: NSWindow {
    override var isKeyWindow: Bool { true }
    override var isMainWindow: Bool { true }
}
