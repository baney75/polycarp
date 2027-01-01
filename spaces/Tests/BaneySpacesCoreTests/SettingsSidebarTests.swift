import XCTest
import BaneySpacesCore

/// The settings window is a sidebar of sections. The app target can't be imported here, so this reads the sources: every
/// `SettingsTab` case is in the sidebar exactly once, so a new section can't be forgotten, and the window stays one fixed size.
final class SettingsSidebarTests: XCTestCase {
    func testWorkspaceStatusTracksStartupAndRevocation() {
        for trusted in [true, false] {
            for blocked in [true, false] {
                for started in [true, false] {
                    let status = WorkspaceStatus(trusted: trusted, aeroSpaceRunning: blocked, started: started)
                    let available = AutomationGate.reason(trusted: trusted, aeroSpaceRunning: blocked, started: started) == nil
                    XCTAssertEqual(status == .running, available)
                    if !trusted { XCTAssertEqual(status, .needsAccess) }
                    else if blocked { XCTAssertEqual(status, .blocked) }
                    else if !started { XCTAssertEqual(status, .starting) }
                    if blocked {
                        XCTAssertEqual(status.aeroSpaceHelp.contains("Accessibility"), !trusted)
                        XCTAssertEqual(status.aeroSpaceHelp.contains("as soon as"), trusted)
                    }
                    for modifier in ["⌘", "⌃⌥"] {
                        for justEnabled in [true, false] {
                            let hint = status.guidance(modifier: modifier, conflicts: false, justEnabled: justEnabled)
                            let conflict = status.guidance(modifier: modifier, conflicts: true, justEnabled: justEnabled)
                            switch status {
                            case .needsAccess: XCTAssertEqual(hint, "Allow access to arrange your windows.")
                            case .blocked: XCTAssertEqual(hint, "Quit AeroSpace to start managing windows.")
                            case .starting: XCTAssertEqual(hint, "Wait for Running before switching workspaces.")
                            case .running:
                                XCTAssertEqual(hint, justEnabled ? "You’re ready. Try \(modifier)2 to switch workspaces."
                                                                 : "Switch workspaces with \(modifier)1 through \(modifier)9.")
                            }
                            XCTAssertEqual(conflict, available ? "Review conflicting shortcuts in Keys." : hint)
                        }
                    }
                }
            }
        }
    }

    private let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    private func read(_ path: String) throws -> String { try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8) }

    private func captures(_ pattern: String, in text: String) -> [String] {
        let re = try! NSRegularExpression(pattern: pattern)
        return re.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { m in
            Range(m.range(at: 1), in: text).map { String(text[$0]) }
        }
    }

    private func tabCases() throws -> [String] {
        let setup = try read("Sources/BaneySpacesCore/SettingsTab.swift")
        let start = try XCTUnwrap(setup.range(of: "enum SettingsTab: String, CaseIterable, Identifiable {"))
        let rest = setup[start.upperBound...]
        let end = try XCTUnwrap(rest.range(of: "public var id: Self"))
        let body = String(rest[..<end.lowerBound])
        let names = captures(#"(?:case|,)\s*(\w+)\s*=\s*""#, in: body)
        XCTAssertFalse(names.isEmpty)
        return names
    }

    private func sidebarTabs() throws -> [String] {
        let kit = try read("Sources/BaneySpaces/SettingsKit.swift")
        let start = try XCTUnwrap(kit.range(of: "static let groups: [Group] = ["))
        let end = try XCTUnwrap(kit[start.upperBound...].range(of: "static var order"))
        return captures(#"\.(\w+)(?=[,\]])"#, in: String(kit[start.upperBound..<end.lowerBound]))
    }

    func testEverySectionIsInTheSidebarOnce() throws {
        let cases = try tabCases()
        let listed = try sidebarTabs()
        XCTAssertEqual(Set(cases), Set(listed), "a SettingsTab is missing from SettingsSidebar.groups, or listed there without a case")
        XCTAssertEqual(listed.count, Set(listed).count, "a section is listed twice")
    }

    func testSectionsAreGroupedAsDesigned() throws {
        let kit = try read("Sources/BaneySpaces/SettingsKit.swift")
        XCTAssertTrue(kit.contains(#"tabs: [.general, .keys, .windows, .defaults, .agents, .appearance, .launcher]"#))
        // The sandbox was removed (2026-11-21). Settings > Agents holds the hooks and the finished list,
        // which lived under Settings > Dock until the Workspace Dock went (2026-11-23).
        XCTAssertFalse(kit.contains("Your tools"))
        XCTAssertFalse(try tabCases().contains("dock"))
        XCTAssertTrue(kit.contains(#"header: "System", tabs: [.permissions, .automation, .updates]"#))
    }

    func testTheWindowIsOneFixedSizeAndHasNoDoneButtonOrRefit() throws {
        let kit = try read("Sources/BaneySpaces/SettingsKit.swift")
        XCTAssertTrue(kit.contains("CGSize(width: 760, height: 560)"))
        XCTAssertTrue(kit.contains("static let width: CGFloat = 190"))
        let setup = try read("Sources/BaneySpaces/Setup.swift")
        XCTAssertFalse(setup.contains(#"Button("Done""#))
        XCTAssertTrue(setup.contains("host.sizingOptions = []"), "the window alone owns its size")
        XCTAssertTrue(setup.contains(".ignoresSafeArea()"), "the title bar's inset would clip the bottom of the fixed frame")
        XCTAssertFalse(setup.contains("fittingSize"))
        XCTAssertTrue(setup.contains(#"keyboardShortcut("w", modifiers: .command)"#))
        XCTAssertFalse(setup.contains("Picker(\"\", selection: $model.tab)"), "the segmented picker is gone")
    }

    func testStatusColorsComeFromTheTheme() throws {
        let setup = try read("Sources/BaneySpaces/Setup.swift")
        for literal in ["Color.green", ".foregroundStyle(.green)", "Color.orange", ".foregroundStyle(.orange)"] {
            XCTAssertFalse(setup.contains(literal), "Setup.swift still draws \(literal)")
        }
        let kit = try read("Sources/BaneySpaces/SettingsKit.swift")
        for role in ["done", "working", "urgent"] { XCTAssertTrue(kit.contains("role(\"\(role)\")")) }
    }

    /// Settings offers every built-in theme, and each pick is the one command a person could run themselves.
    func testThemePickerOffersEveryBuiltInTheme() throws {
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("themes")
        let files = try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasSuffix(".toml") }.map { String($0.dropLast(5)) }
        XCTAssertEqual(Set(files), Set(ThemeChoice.builtIn.map(\.name)))
        XCTAssertEqual(ThemeChoice.arguments(name: "calm"), ["theme", "set", "calm"])
        XCTAssertEqual(ThemeChoice.arguments(name: "calm", mode: .dark), ["theme", "set", "calm", "--mode", "dark"])
        XCTAssertEqual(ThemeChoice.arguments(name: ThemeChoice.ownColors), ["theme", "off"])
        // "My own colors" runs a real subcommand: the command's own tests cover what `theme off` does to the files.
        let cli = try String(contentsOf: folder.deletingLastPathComponent().appendingPathComponent("cli/src/theme.rs"), encoding: .utf8)
        XCTAssertTrue(cli.contains("\"off\" => cmd(rest"))
    }

    /// `Chrome` is a plain static, so a kit view with no closure input redraws on a theme change only if it observes `Appearance`.
    func testKitViewsWithoutClosuresObserveTheTheme() throws {
        let kit = try read("Sources/BaneySpaces/SettingsKit.swift")
        for name in ["SettingsNote", "LearnMore", "SettingsStatusLabel", "SettingsSidebarView"] {
            let start = try XCTUnwrap(kit.range(of: "struct \(name)"))
            let body = kit[start.upperBound...].prefix(200)
            XCTAssertTrue(body.contains("Appearance.shared"), "\(name) won't redraw on a theme change")
        }
    }
}
