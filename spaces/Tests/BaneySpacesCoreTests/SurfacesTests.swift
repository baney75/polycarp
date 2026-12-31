import XCTest
@testable import BaneySpacesCore

/// surfaces.json: defaults, checks with exact paths, unknown keys kept, edits that write whole files, and the watcher
/// that brings a change to the app within 150 ms and keeps the last good config through a broken file.
final class SurfacesTests: XCTestCase {
    private var dir: URL!
    private var file: String { dir.appendingPathComponent("surfaces.json").path }

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("polycarp-surfaces-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: dir) }

    private func tree(_ json: String) -> SurfaceValue {
        guard case .success(let v) = SurfaceValue.parse(Data(json.utf8)) else { XCTFail("not JSON: \(json)"); return .null }
        return v
    }

    /// Islands: "|" may repeat in any place; every other id is still listed once.
    func testAFileMaySplitIntoIslandsManyTimes() {
        let json = #"{"bar": {"style": "islands", "modules": {"right": ["status", "|", "battery", "|", "network"], "center": ["clock", "|", "date"]}}}"#
        guard case .success(let c) = Surfaces.check(tree(json)) else { return XCTFail("repeated splits must read") }
        XCTAssertEqual(c.surfaces.bar.right, [.status, .split, .battery, .split, .network])
        XCTAssertEqual(BarLayout.islands(c.surfaces.bar.right), [[.status], [.battery], [.network]])
        XCTAssertEqual(c.surfaces.bar.left, [.mark, .workspaces, .split, .appMenus], "a split elsewhere takes nothing from the left")
        XCTAssertFalse(errors(#"{"bar": {"modules": {"right": ["status", "|", "status"]}}}"#).isEmpty, "a module is still listed once")
        XCTAssertFalse(errors(#"{"bar": {"style": "puddles"}}"#).isEmpty)
    }

    private func errors(_ json: String) -> [SurfacesIssue] {
        if case .failure(let e) = Surfaces.check(tree(json)) { return e.issues }
        return []
    }

    // MARK: Defaults

    func testEveryDefaultIsCompiledInAndAnEmptyFileIsTheDefaults() throws {
        let d = Surfaces.defaults
        XCTAssertEqual(d.bar.enabled, false)
        XCTAssertEqual(d.bar.height, 26)
        XCTAssertEqual(d.bar.style, .islands)
        XCTAssertEqual(d.bar.left, [.mark, .workspaces, .split, .appMenus])
        XCTAssertEqual(d.bar.center, [.clock])
        XCTAssertEqual(d.bar.right, [.agents, .status, .split, .notifications])
        XCTAssertEqual(d.bar.clockFormat, .dayTwelveHour)
        XCTAssertTrue(d.bar.hourNames)
        XCTAssertEqual(d.desktop.scene, .field)
        XCTAssertTrue(d.desktop.followDaylight)
        XCTAssertTrue(d.desktop.verse)
        XCTAssertEqual(d.desktop.versePosition, .bottomRight)
        XCTAssertEqual(d.desktop.verseRotation, .daily)
        XCTAssertEqual(d.menu.rows, Surfaces.MenuRow.allCases)
        XCTAssertEqual(d.menu.hidden, [])
        XCTAssertEqual(d.newtab.question, "Search or type an address", "a placeholder, never a question about your hour")
        XCTAssertTrue(d.newtab.verse)
        XCTAssertEqual(d.newtab.searchURL(for: "purity of heart")?.absoluteString, "https://duckduckgo.com/?q=purity%20of%20heart")
        XCTAssertFalse(d.idle.enabled, "the idle screen waits until you turn it on")
        XCTAssertEqual(d.idle.style, .martyrNight)
        XCTAssertTrue(d.idle.effects && d.idle.showMachineName && d.idle.showVerse && d.idle.showKierkegaard)
        XCTAssertEqual(d.idle.startAfterMinutes, 10)
        XCTAssertEqual(d.text.translation, .bsb)
        XCTAssertEqual(d.text.verseSource, .builtIn)

        guard case .success(let empty) = Surfaces.check(tree("{}")) else { return XCTFail("{} is a valid file") }
        XCTAssertEqual(empty.surfaces, d)
        XCTAssertEqual(empty.warnings, [])
        guard case .success(let full) = Surfaces.check(SurfaceField.defaultTree) else { return XCTFail("the defaults pass their own checks") }
        XCTAssertEqual(full.surfaces, d)
        XCTAssertEqual(full.warnings, [], "the default tree has no key the checker doesn't know")
        XCTAssertEqual(SurfacesFile.load(path: file), .missing)
    }

    func testEveryFieldsDefaultPassesItsOwnKindAndEveryPathIsUnique() {
        for f in SurfaceField.all {
            XCTAssertNil(SurfaceCheck.problem(f.defaultValue, kind: f.kind), f.path)
            XCTAssertFalse(f.help.isEmpty, f.path)
        }
        XCTAssertEqual(Set(SurfaceField.all.map(\.path)).count, SurfaceField.all.count)
        // No rhythm or alarm section: nothing here asks what you are doing or wakes you to ask (2026-11-22).
        XCTAssertFalse(SurfaceField.all.contains { $0.path.hasPrefix("rhythm") || $0.path.hasPrefix("alarm") })
        XCTAssertFalse(SurfaceField.groups.contains { $0.path == "alarm" || $0.path == "rhythm" })
    }

    func testTheSupportFolderHoldsTheFileUnlessTheTestHookPointsElsewhere() {
        let home = URL(fileURLWithPath: "/Users/someone")
        XCTAssertEqual(SurfacesFile.path(env: [:], home: home), "/Users/someone/Library/Application Support/Polycarp/surfaces.json")
        XCTAssertEqual(SurfacesFile.path(env: ["POLYCARP_SURFACES_FILE": "/x/s.json"], home: home), "/x/s.json")
        XCTAssertEqual(SurfacesFile.path(env: ["POLYCARP_SURFACES_FILE": "relative.json"], home: home),
                       "/Users/someone/Library/Application Support/Polycarp/surfaces.json", "a relative override is ignored")
    }

    // MARK: Round trip

    func testASetIsReadBackAndTheFileHoldsOnlyWhatWasSet() throws {
        let sets: [(String, String)] = [
            ("bar.enabled", "true"), ("bar.height", "34"), ("bar.style", "\"glass\""),
            ("bar.modules", #"{"left":["mark","custom:weather"],"center":["hour","verse"],"right":["clock"]}"#),
            ("bar.clockFormat", "\"24h\""), ("bar.hourNames", "false"), ("bar.tray", "\"row\""), ("bar.batteryPercent", "true"),
            ("desktop.scene", "\"image:dawn-field.heic\""), ("desktop.followDaylight", "false"), ("desktop.verse", "false"),
            ("desktop.versePosition", "\"top-center\""), ("desktop.verseRotation", "\"fixed:1 Corinthians 13:4-7\""),
            ("menu.order", #"["quit","settings"]"#), ("menu.hidden", #"["update","agents"]"#),
            ("newtab.question", "\"Find it.\""), ("newtab.verse", "false"),
            ("newtab.searchURL", "\"https://search.brave.com/search?q={query}&source=web\""),
            ("idle.enabled", "true"), ("idle.style", "\"verse\""), ("idle.effects", "false"), ("idle.showMachineName", "false"), ("idle.showVerse", "false"),
            ("idle.showKierkegaard", "false"), ("idle.startAfterMinutes", "5"),
            ("text.translation", "\"BSB\""), ("text.verseSource", "\"file:psalms.json\""),
        ]
        for (p, v) in sets {
            guard case .success = SurfacesOps.set(p, tree(v), file: file) else { return XCTFail("set \(p) \(v) was refused: \(SurfacesOps.set(p, tree(v), file: file))") }
        }
        guard case .document(let d) = SurfacesFile.load(path: file) else { return XCTFail("the file reads back") }
        let s = d.surfaces
        XCTAssertEqual(s.bar, .init(enabled: true, height: 34, style: .glass, left: [.mark, .custom("weather")], center: [.hour, .verse],
                                    right: [.clock], clockFormat: .twentyFourHour, hourNames: false, tray: .row,
                                    batteryPercent: true))
        XCTAssertEqual(s.desktop, .init(scene: .image("dawn-field.heic"), followDaylight: false, verse: false, versePosition: .topCenter,
                                        verseRotation: .fixed("1 Corinthians 13:4-7")))
        XCTAssertEqual(s.menu.rows, [.quit, .settings, .workspaces, .showAll, .find], "left-out rows follow; hidden ones go")
        XCTAssertEqual(s.newtab, .init(question: "Find it.", verse: false, searchURL: "https://search.brave.com/search?q={query}&source=web"))
        XCTAssertEqual(s.idle, .init(enabled: true, style: .verse, effects: false, showMachineName: false, showVerse: false, showKierkegaard: false, startAfterMinutes: 5))
        XCTAssertEqual(s.text, .init(translation: .bsb, verseSource: .file("psalms.json")))
        // Reading the tree's text again gives the same tree: nothing is lost or reordered into something else.
        XCTAssertEqual(tree(d.tree.json()), d.tree)
        XCTAssertEqual(d.tree.at(["version"]), .number(1), "a set stamps the format")
        // get answers the value in force and whether the file sets it.
        XCTAssertEqual(try SurfacesOps.get("idle.startAfterMinutes", file: file).get().object?["value"], .number(5))
        XCTAssertEqual(try SurfacesOps.get("idle.startAfterMinutes", file: file).get().object?["set"], .bool(true))
    }

    func testGetMergesTheFileOverTheDefaults() throws {
        XCTAssertEqual(try SurfacesOps.get("bar.height", file: file).get().object?["value"], .number(26), "no file: the default")
        XCTAssertEqual(try SurfacesOps.get("bar.height", file: file).get().object?["set"], .bool(false))
        _ = SurfacesOps.set("bar.height", .number(36), file: file)
        let bar = try SurfacesOps.get("bar", file: file).get().object?["value"]
        XCTAssertEqual(bar?.at(["height"]), .number(36))
        XCTAssertEqual(bar?.at(["style"]), .string("islands"), "fields the file leaves out are the defaults")
        let all = try SurfacesOps.get(nil, file: file).get().object?["value"]
        XCTAssertEqual(all?.at(["idle", "style"]), .string("martyr-night"))
    }

    func testResetTakesOnePathBackOrTheWholeFile() throws {
        _ = SurfacesOps.set("bar.height", .number(36), file: file)
        _ = SurfacesOps.set("newtab.verse", .bool(false), file: file)
        let r = try SurfacesOps.reset("bar.height", file: file).get()
        XCTAssertEqual(r.object?["value"], .number(26))
        guard case .document(let d) = SurfacesFile.load(path: file) else { return XCTFail() }
        XCTAssertNil(d.tree.at(["bar"]), "an emptied group leaves the file")
        XCTAssertEqual(d.tree.at(["newtab", "verse"]), .bool(false))
        _ = try SurfacesOps.reset(nil, file: file).get()
        guard case .document(let all) = SurfacesFile.load(path: file) else { return XCTFail() }
        XCTAssertEqual(all.tree, .object(["version": .number(1)]))
        XCTAssertEqual(all.surfaces, .defaults)
    }

    // MARK: Every error, with its path

    func testEveryValueErrorNamesItsPathAndWhatItTakes() {
        let cases: [(json: String, path: String, says: String)] = [
            (#"[]"#, "$", "must be a JSON object, not a list"),
            (#"{"version":"1"}"#, "version", "must be a whole number from 1 to 1000, not a string"),
            (#"{"version":0}"#, "version", "must be from 1 to 1000, not 0"),
            (#"{"bar":true}"#, "bar", "must be an object, not a boolean"),
            (#"{"bar":{"modules":[]}}"#, "bar.modules", "must be an object, not a list"),
            (#"{"bar":{"enabled":"yes"}}"#, "bar.enabled", "must be true or false, not a string"),
            (#"{"bar":{"height":21}}"#, "bar.height", "must be from 22 to 40, not 21"),
            (#"{"bar":{"height":41}}"#, "bar.height", "must be from 22 to 40, not 41"),
            (#"{"bar":{"height":28.5}}"#, "bar.height", "must be a whole number from 22 to 40, not 28.5"),
            (#"{"bar":{"height":null}}"#, "bar.height", "must be a whole number from 22 to 40, not null"),
            (#"{"bar":{"style":"frosted"}}"#, "bar.style", #"must be one of "islands", "solid", "glass", "hairline", not "frosted""#),
            (#"{"bar":{"style":1}}"#, "bar.style", "must be one of"),
            (#"{"bar":{"clockFormat":"24"}}"#, "bar.clockFormat", #"not "24""#),
            (#"{"bar":{"clockFormat":"day"}}"#, "bar.clockFormat", #"must be one of "12h", "24h", "day-12h", "day-24h", not "day""#),
            (#"{"bar":{"modules":{"left":"mark"}}}"#, "bar.modules.left", "must be a list of ids, not a string"),
            (#"{"bar":{"modules":{"left":["mark",3]}}}"#, "bar.modules.left[1]", "must be an id (a string), not a number"),
            (#"{"bar":{"modules":{"left":["mark","wifi"]}}}"#, "bar.modules.left[1]", #""wifi" is not a known id"#),
            (#"{"bar":{"modules":{"left":["custom:Bad Name"]}}}"#, "bar.modules.left[0]", "custom:<name>"),
            (#"{"bar":{"modules":{"left":["mark","mark"]}}}"#, "bar.modules.left[1]", #""mark" is listed twice"#),
            (#"{"bar":{"modules":{"left":["mark"],"center":["mark"]}}}"#, "bar.modules.center[0]", #""mark" is already in bar.modules.left; a module goes in one place"#),
            (#"{"desktop":{"scene":"forest"}}"#, "desktop.scene", #"must be one of "field", "olive", "water", "parchment", "solid" or image:<...>"#),
            (#"{"desktop":{"scene":"image:../etc/x.png"}}"#, "desktop.scene", #""../etc/x.png" is not a valid image value"#),
            (#"{"desktop":{"scene":"image:Dawn.PNG"}}"#, "desktop.scene", "is not a valid image value"),
            (#"{"desktop":{"versePosition":"middle"}}"#, "desktop.versePosition", #"not "middle""#),
            (#"{"desktop":{"verseRotation":"weekly"}}"#, "desktop.verseRotation", "fixed:<...>"),
            (#"{"desktop":{"verseRotation":"fixed:3:16"}}"#, "desktop.verseRotation", #""3:16" is not a valid fixed value"#),
            (#"{"bar":{"clockFormat":"name"}}"#, "bar.clockFormat", #"not "name""#),
            (#"{"idle":{"startAfterMinutes":0}}"#, "idle.startAfterMinutes", "not 0"),
            (#"{"menu":{"order":["workspaces","help"]}}"#, "menu.order[1]", #""help" is not a known id"#),
            (#"{"menu":{"order":["custom:x"]}}"#, "menu.order[0]", "is not a known id"),
            (#"{"menu":{"hidden":["find","find"]}}"#, "menu.hidden[1]", "listed twice"),
            (#"{"menu":{"hidden":["find","settings"]}}"#, "menu.hidden[1]", #""settings" can't be hidden"#),
            (#"{"newtab":{"question":"   "}}"#, "newtab.question", "must not be blank"),
            (#"{"newtab":{"question":"\#(String(repeating: "a", count: 161))"}}"#, "newtab.question", "at most 160 characters, not 161"),
            (#"{"newtab":{"question":"two\nlines"}}"#, "newtab.question", "must be one line"),
            (#"{"newtab":{"searchURL":"http://x.com/?q={query}"}}"#, "newtab.searchURL", "must start with https://"),
            (#"{"newtab":{"searchURL":"https://x.com/"}}"#, "newtab.searchURL", "{query} exactly once"),
            (#"{"newtab":{"searchURL":"https://x.com/?q={query}&r={query}"}}"#, "newtab.searchURL", "{query} exactly once"),
            (#"{"newtab":{"searchURL":"https://x .com/?q={query}"}}"#, "newtab.searchURL", "is not a valid URL"),
            (#"{"newtab":{"searchURL":"https:///?q={query}"}}"#, "newtab.searchURL", "is not a valid URL"),
            (#"{"idle":{"style":"martyr"}}"#, "idle.style", #"not "martyr""#),
            (#"{"idle":{"startAfterMinutes":241}}"#, "idle.startAfterMinutes", "must be from 1 to 240, not 241"),
            (#"{"idle":{"effects":1}}"#, "idle.effects", "must be true or false, not a number"),
            (#"{"text":{"translation":"KJV"}}"#, "text.translation", #"must be one of "BSB", not "KJV""#),
            (#"{"text":{"verseSource":"file:psalms.txt"}}"#, "text.verseSource", "is not a valid file value"),
        ]
        for c in cases {
            let got = errors(c.json)
            XCTAssertEqual(got.count, 1, "\(c.json): \(got)")
            XCTAssertEqual(got.first?.path, c.path, c.json)
            XCTAssertTrue(got.first?.message.contains(c.says) == true, "\(c.json): \(got.first?.message ?? "no error")")
        }
    }

    func testEveryErrorInAFileIsListedInPathOrder() {
        let got = errors(#"{"idle":{"style":"x"},"bar":{"height":99,"style":"x"},"newtab":{"verse":"no"}}"#)
        XCTAssertEqual(got.map(\.path), ["bar.height", "bar.style", "idle.style", "newtab.verse"])
    }

    func testNotJSONIsAnErrorAtTheRoot() {
        guard case .invalid(let e, tree: nil) = SurfacesFile.parse(Data("{\"bar\": ".utf8)) else { return XCTFail() }
        XCTAssertEqual(e.issues.first?.path, "$")
        XCTAssertTrue(e.issues.first?.message.hasPrefix("not valid JSON") == true)
    }

    func testAFileOverTheLimitIsRefused() throws {
        let big = "{\"x\":\"" + String(repeating: "a", count: SurfacesFile.maxBytes) + "\"}"
        try big.write(toFile: file, atomically: true, encoding: .utf8)
        XCTAssertEqual(SurfacesFile.load(path: file), .rejected("over \(SurfacesFile.maxBytes) bytes"))
    }

    // MARK: Forward compatibility

    func testUnknownKeysAreKeptThroughEveryWriteAndOnlyWarnedAbout() throws {
        let newer = #"{"version":3,"bar":{"height":30,"blur":12},"journal":{"prompt":"x"},"desktop":{"scene":"olive"}}"#
        try newer.write(toFile: file, atomically: true, encoding: .utf8)
        guard case .document(let d) = SurfacesFile.load(path: file) else { return XCTFail("a newer file reads") }
        XCTAssertEqual(d.surfaces.bar.height, 30)
        XCTAssertEqual(d.surfaces.desktop.scene, .olive)
        XCTAssertEqual(d.warnings.map(\.path), ["bar.blur", "journal", "version"])

        let set = try SurfacesOps.set("newtab.verse", .bool(false), file: file).get()
        XCTAssertEqual(set.object?["warnings"]?.array?.count, 3, "set says what it kept and didn't know")
        _ = try SurfacesOps.reset("desktop.scene", file: file).get()
        guard case .document(let after) = SurfacesFile.load(path: file) else { return XCTFail() }
        XCTAssertEqual(after.tree.at(["bar", "blur"]), .number(12))
        XCTAssertEqual(after.tree.at(["journal", "prompt"]), .string("x"))
        XCTAssertEqual(after.tree.at(["version"]), .number(3), "an older build never lowers the format")
        XCTAssertNil(after.tree.at(["desktop"]))
        // get and reset reach a key this build doesn't know; set doesn't, so a typo can't land.
        XCTAssertEqual(try SurfacesOps.get("journal.prompt", file: file).get().object?["value"], .string("x"))
        _ = try SurfacesOps.reset("journal", file: file).get()
        guard case .document(let gone) = SurfacesFile.load(path: file) else { return XCTFail() }
        XCTAssertNil(gone.tree.at(["journal"]))
    }

    // MARK: Edits
    func testPreviewAndApplyKeepFutureFieldsAndValidateTheFinalCombination() throws {
        let edits: [(String, SurfaceValue)] = [("bar.height", .number(30)), ("bar.style", .string("glass"))]
        let preview = try SurfacesOps.apply(edits, file: file, preview: true).get()
        XCTAssertEqual(preview.at(["preview"]), .bool(true))
        XCTAssertEqual(preview.at(["changes", "bar.height"]), .number(30))
        XCTAssertFalse(FileManager.default.fileExists(atPath: file))
        let before = #"{"bar":{"future":{"a":1},"height":24},"idle":{"enabled":true}}"#
        try before.write(toFile: file, atomically: true, encoding: .utf8)
        _ = try SurfacesOps.apply(edits, file: file, preview: true).get()
        XCTAssertEqual(try String(contentsOfFile: file, encoding: .utf8), before)
        _ = try SurfacesOps.apply(edits, file: file).get()
        guard case .document(let d) = SurfacesFile.load(path: file) else { return XCTFail() }
        XCTAssertEqual(d.tree.at(["bar", "future", "a"]), .number(1))
        XCTAssertTrue(d.surfaces.idle.enabled)
        XCTAssertEqual(d.surfaces.bar.height, 30)
        XCTAssertEqual(d.surfaces.bar.style, .glass)
        _ = try SurfacesOps.apply([("tiling.keys.float", .string("ctrl+opt+X")), ("tiling.keys.flip", .string("ctrl+opt+Y"))], file: file).get()
        guard case .failure(let conflict) = SurfacesOps.set("tiling.keys.flip", .string("ctrl+opt+X"), file: file) else { return XCTFail() }
        XCTAssertEqual(conflict.code, "invalid_value")
        XCTAssertTrue(conflict.issues.contains { ["tiling.keys.flip", "tiling.keys.float"].contains($0.path) })
        for (a, b) in [("ctrl+opt+Y", "ctrl+opt+X"), ("ctrl+opt+X", "ctrl+opt+Y")] {
            _ = try SurfacesOps.apply([("tiling.keys.float", .string(a)), ("tiling.keys.flip", .string(b))], file: file).get()
            XCTAssertEqual(try SurfacesOps.get("tiling.keys.float", file: file).get().at(["value"]), .string(a))
            XCTAssertEqual(try SurfacesOps.get("tiling.keys.flip", file: file).get().at(["value"]), .string(b))
        }
    }

    func testQueuedTilingChangeCannotLoseAnInterveningAgentEdit() throws {
        _ = try SurfacesOps.set("tiling.on", .array([.string("1")]), file: file).get()
        guard case .document(let d) = SurfacesFile.load(path: file) else { return XCTFail() }
        let was = TilingOptions(d.surfaces.tiling, agentWorkspace: nil)
        let next = was.toggled(2)
        let changed = SurfaceValue.array([.string("1"), .string("3")])
        _ = try SurfacesOps.apply([("tiling.on", changed)], file: file).get()
        guard case .failure(let f) = SurfacesOps.applyTiling(from: was, to: next, file: file) else { return XCTFail() }
        XCTAssertEqual(f.code, "busy")
        XCTAssertEqual(try SurfacesOps.get("tiling.on", file: file).get().at(["value"]), changed)
    }

    func testQueuedShortcutTransferPreservesAnInterveningChange() throws {
        let key = "tiling.keys.float"
        _ = try SurfacesOps.set(key, .string("ctrl+opt+X"), file: file).get()
        guard case .document(let d) = SurfacesFile.load(path: file) else { return XCTFail() }
        let was = d.surfaces.tiling
        _ = try SurfacesOps.apply([(key, .string("ctrl+opt+Y"))], file: file).get()
        guard case .failure(let f) = SurfacesOps.setKey("flip", "ctrl+opt+X", from: was, file: file) else { return XCTFail() }
        XCTAssertEqual(f.code, "busy")
        XCTAssertEqual(try SurfacesOps.get(key, file: file).get().at(["value"]), .string("ctrl+opt+Y"))
        XCTAssertEqual(try SurfacesOps.get("tiling.keys.flip", file: file).get().at(["set"]), .bool(false))
        try #"{"bar":{"height":99}}"#.write(toFile: file, atomically: true, encoding: .utf8)
        guard case .failure(let bad) = SurfacesOps.setKey("flip", "ctrl+opt+X", from: was, file: file) else { return XCTFail() }
        XCTAssertEqual(bad.code, "invalid_value")
        XCTAssertEqual(bad.issues.first?.path, "bar.height")
    }

    func testInvalidBatchDoesNotCreateASettingsFolder() {
        let parent = dir.appendingPathComponent("missing")
        let path = parent.appendingPathComponent("surfaces.json").path
        XCTAssertThrowsError(try SurfacesOps.apply([("bar.style", .string("glass")), ("bar.height", .number(99))], file: path).get())
        XCTAssertFalse(FileManager.default.fileExists(atPath: parent.path))
    }

    func testBadBatchNeverLeavesAPartialEdit() throws {
        let valid = ("bar.style", SurfaceValue.string("glass"))
        let bad: [(String, SurfaceValue)] = [("bar.height", .number(99)), ("bar.hieght", .number(30)), valid,
            ("bar", .object([:])), ("menu.hidden", .array([.string("dock")])), ("version", .number(2)), ("", .null)]
        for item in bad {
            for preview in [true, false] {
                XCTAssertThrowsError(try SurfacesOps.apply([valid, item], file: file, preview: preview).get())
            }
            XCTAssertFalse(FileManager.default.fileExists(atPath: file))
        }
        let original = #"{"bar":{"height":24}}"#
        try original.write(toFile: file, atomically: true, encoding: .utf8)
        for item in bad {
            for preview in [true, false] {
                XCTAssertThrowsError(try SurfacesOps.apply([valid, item], file: file, preview: preview).get())
            }
            XCTAssertEqual(try String(contentsOfFile: file, encoding: .utf8), original)
        }
    }

    func testASecondWriterCannotOverwriteAnEditInProgress() throws {
        _ = try SurfacesOps.withWriter(file) {
            for r in [SurfacesOps.apply([("bar.height", .number(30))], file: file),
                      SurfacesOps.set("bar.style", .string("glass"), file: file), SurfacesOps.reset(nil, file: file)] {
                guard case .failure(let f) = r, f.code == "busy" else { XCTFail("expected busy, got \(r)"); continue }
            }
            return .success(.null)
        }.get()
        XCTAssertFalse(FileManager.default.fileExists(atPath: file))
        _ = try SurfacesOps.apply([("bar.height", .number(30))], file: file).get()
    }


    func testASetThatFailsWritesNothingAndSaysWhy() throws {
        _ = SurfacesOps.set("bar.height", .number(30), file: file)
        let before = try Data(contentsOf: URL(fileURLWithPath: file))
        guard case .failure(let f) = SurfacesOps.set("bar.height", .number(99), file: file) else { return XCTFail() }
        XCTAssertEqual(f.code, "invalid_value")
        XCTAssertEqual(f.message, "bar.height: must be from 22 to 40, not 99")
        XCTAssertEqual(f.issues, [SurfacesIssue("bar.height", "must be from 22 to 40, not 99")])
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: file)), before)
        let names = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        XCTAssertEqual(names, ["surfaces.json"], "no temp file is left behind")
    }

    func testAnUnknownPathIsRefusedWithTheNearestOne() {
        guard case .failure(let f) = SurfacesOps.set("bar.heigth", .number(30), file: file) else { return XCTFail() }
        XCTAssertEqual(f.code, "unknown_path")
        XCTAssertEqual(f.suggestion, "did you mean bar.height?")
        XCTAssertEqual(f.issues.first?.path, "bar.heigth")
        XCTAssertFalse(FileManager.default.fileExists(atPath: file))
        guard case .failure(let g) = SurfacesOps.get("idle.styles.x", file: file) else { return XCTFail() }
        XCTAssertEqual(g.code, "unknown_path")
        guard case .failure(let bad) = SurfacesOps.set("bar..height", .number(30), file: file) else { return XCTFail() }
        XCTAssertEqual(bad.code, "invalid_args")
        XCTAssertEqual(bad.exit, 2)
    }

    func testAGroupTakesAnObjectAndIsCheckedWhole() {
        guard case .failure(let f) = SurfacesOps.set("bar", .number(1), file: file) else { return XCTFail() }
        XCTAssertEqual(f.code, "invalid_value")
        guard case .failure(let g) = SurfacesOps.set("bar", tree(#"{"height":12}"#), file: file) else { return XCTFail() }
        XCTAssertEqual(g.issues.first?.path, "bar.height")
        XCTAssertNoThrow(try SurfacesOps.set("bar", tree(#"{"height":24,"style":"hairline"}"#), file: file).get())
    }

    func testASetOnAFileWithOtherErrorsNamesThemAndWritesNothing() throws {
        try #"{"version":1,"idle":{"startAfterMinutes":0}}"#.write(toFile: file, atomically: true, encoding: .utf8)
        guard case .failure(let f) = SurfacesOps.set("bar.height", .number(30), file: file) else { return XCTFail() }
        XCTAssertEqual(f.code, "invalid_value")
        XCTAssertTrue(f.message.contains("the file has other errors"), f.message)
        XCTAssertEqual(f.issues.map(\.path), ["idle.startAfterMinutes"])
        // Fixing the error is a set of its own path.
        XCTAssertNoThrow(try SurfacesOps.set("idle.startAfterMinutes", .number(15), file: file).get())
    }

    func testTheEnvelopeIsTheOneTheThemeCommandUses() {
        let f = SurfacesFailure("invalid_value", "bar.height: bad", suggestion: "run schema", issues: [SurfacesIssue("bar.height", "bad")])
        XCTAssertEqual(f.envelope, .object([
            "ok": .bool(false),
            "error": .object(["code": .string("invalid_value"), "message": .string("bar.height: bad"), "suggestion": .string("run schema"),
                              "retry": .string("never"),
                              "data": .object(["errors": .array([.object(["path": .string("bar.height"), "message": .string("bad")])])])]),
        ]))
        XCTAssertEqual(SurfacesOps.ok(.number(1)), .object(["ok": .bool(true), "data": .number(1)]))
        XCTAssertEqual(SurfacesFailure.usage("x").envelope.at(["error", "suggestion"]), .string("Run `polycarp-spaces surfaces help` for the usage."),
                       "a suggestion is always there, as in the theme envelope")
    }

    // MARK: A broken file

    func testABrokenFileCantBeEditedByAccidentAndResetStartsOver() throws {
        try "{ not json".write(toFile: file, atomically: true, encoding: .utf8)
        for r in [SurfacesOps.set("bar.height", .number(30), file: file), SurfacesOps.reset("bar.height", file: file), SurfacesOps.get(nil, file: file)] {
            guard case .failure(let f) = r else { return XCTFail("a file that isn't JSON is never edited") }
            XCTAssertEqual(f.code, "invalid_file")
        }
        XCTAssertEqual(try String(contentsOfFile: file, encoding: .utf8), "{ not json")
        guard case .failure(let v) = SurfacesOps.validate(file) else { return XCTFail() }
        XCTAssertEqual(v.code, "invalid_surfaces")
        XCTAssertEqual(v.issues.first?.path, "$")
        XCTAssertNoThrow(try SurfacesOps.reset(nil, file: file).get())
        XCTAssertEqual(SurfacesFile.load(path: file), .document(.init(tree: .object(["version": .number(1)]), surfaces: .defaults, warnings: [])))
    }

    func testTheWatcherKeepsTheLastGoodConfigThroughABrokenFileAndSaysWhyOnce() throws {
        let queue = DispatchQueue(label: "surfaces-test")
        let seen = Seen()
        let lines = Seen.Lines()
        let w = SurfacesWatcher(path: file, queue: queue, log: lines.add, schedule: { _, _, _, _ in {} }, watch: { _, _, _ in {} },
                                deliver: seen.add)
        _ = SurfacesOps.set("bar.height", .number(32), file: file)
        w.start()
        queue.sync {}
        XCTAssertEqual(seen.all.last?.bar.height, 32)
        for broken in ["{ half", #"{"bar":{"height":"tall"}}"#, "{ half again"] {
            try broken.write(toFile: file, atomically: false, encoding: .utf8)
            w.tickNow()
            XCTAssertEqual(seen.all.count, 1, "a broken file never takes effect")
        }
        XCTAssertTrue(lines.all.contains { $0.contains("ignored") && $0.contains("$: not valid JSON") && $0.contains("keeping the last good config") }, "\(lines.all)")
        XCTAssertTrue(lines.all.contains { $0.contains("bar.height: must be a whole number") }, "\(lines.all)")
        let logged = lines.all.count
        w.tickNow()
        XCTAssertEqual(lines.all.count, logged, "the same problem is logged once")
        _ = try SurfacesOps.reset(nil, file: file).get()
        w.tickNow()
        XCTAssertEqual(seen.all.count, 2)
        XCTAssertEqual(seen.all.last, .defaults, "a fixed file lands")
        try FileManager.default.removeItem(atPath: file)
        w.tickNow()
        XCTAssertEqual(seen.all.count, 2, "removing a file that was all defaults changes nothing")
        w.stop()
    }

    func testAnInvalidFileAtLaunchMeansTheDefaults() throws {
        try #"{"bar":{"height":5}}"#.write(toFile: file, atomically: true, encoding: .utf8)
        let lines = Seen.Lines()
        let w = SurfacesWatcher(path: file, log: lines.add, schedule: { _, _, _, _ in {} }, watch: { _, _, _ in {} }, deliver: { _ in })
        XCTAssertEqual(w.start(firstLookWithin: 1), .defaults)
        XCTAssertEqual(lines.all.count, 1)
        w.stop()
    }

    // MARK: Live reload

    /// The watcher as the app builds it (`SurfacesStore.start`): each `surfaces set` reaches the notification on the main
    /// queue within 150 ms, and the watcher never reads on the main thread.
    func testTwentySetsEachReachTheNotificationWithinOneHundredFiftyMilliseconds() throws {
        let center = NotificationCenter()
        let store = SurfacesStore(center: center)
        store.start(path: file, firstLookWithin: 0.15)
        defer { store.stop() }
        XCTAssertEqual(store.current, .defaults)
        var took: [Double] = []
        for i in 0..<20 {
            let height = 22 + i % 19
            let arrived = expectation(description: "set \(i + 1)")
            var onMain = false
            let token = center.addObserver(forName: SurfacesStore.didChange, object: nil, queue: nil) { note in
                guard (note.userInfo?[SurfacesStore.key] as? Surfaces)?.bar.height == height else { return }
                onMain = Thread.isMainThread
                arrived.fulfill()
            }
            let t0 = Date()
            XCTAssertNoThrow(try SurfacesOps.set("bar.height", .number(Double(height)), file: file).get())
            wait(for: [arrived], timeout: 1.5)
            took.append(Date().timeIntervalSince(t0) * 1000)
            center.removeObserver(token)
            XCTAssertTrue(onMain, "the notification comes on the main queue")
            XCTAssertEqual(store.current.bar.height, height, "current already holds it when the notification comes")
        }
        let sorted = took.sorted()
        print(String(format: "surfaces reload: 20 sets, median %.1f ms, max %.1f ms", sorted[10], sorted[19]))
        XCTAssertLessThan(sorted[19], 150, "every set lands within 150 ms: \(took.map { Int($0) })")
    }

    func testTheWatcherDeliversOffTheMainThread() throws {
        let arrived = expectation(description: "delivered")
        let w = SurfacesWatcher(path: file) { _ in
            XCTAssertFalse(Thread.isMainThread)
            arrived.fulfill()
        }
        w.start()
        wait(for: [arrived], timeout: 1)
        w.stop()
    }

    // MARK: Schema and docs

    func testTheSchemaHasEveryFieldWithItsDefaultAndRules() {
        let s = Surfaces.schema
        XCTAssertEqual(s.at(["$schema"]), .string("https://json-schema.org/draft/2020-12/schema"))
        XCTAssertEqual(s.at(["additionalProperties"]), .bool(true), "a newer file must still pass")
        for f in SurfaceField.all {
            let at = f.keys.flatMap { ["properties", $0] }
            XCTAssertEqual(s.at(at + ["default"]), f.defaultValue, f.path)
            XCTAssertNotNil(s.at(at + ["description"])?.string, f.path)
        }
        for g in SurfaceField.groups {
            XCTAssertEqual(s.at(g.path.split(separator: ".").flatMap { ["properties", String($0)] } + ["type"]), .string("object"), g.path)
        }
        XCTAssertEqual(s.at(["properties", "bar", "properties", "height", "minimum"]), .number(22))
        XCTAssertEqual(s.at(["properties", "bar", "properties", "height", "maximum"]), .number(40))
        XCTAssertEqual(s.at(["properties", "bar", "properties", "style", "enum"]), .array([.string("islands"), .string("solid"), .string("glass"), .string("hairline")]))
        // The text is JSON a schema tool can read.
        XCTAssertEqual(tree(s.json()), s)
    }

    /// docs/surfaces.md lists every field with its default, so an agent reading it never meets a field the docs lack.
    func testTheDocsListEveryFieldAndItsDefault() throws {
        let doc = try String(contentsOf: SourceText.root.appendingPathComponent("docs/surfaces.md"), encoding: .utf8)
        for f in SurfaceField.all where f.path != "version" {
            XCTAssertTrue(doc.contains("| `\(f.path)` |"), "docs/surfaces.md has no row for \(f.path)")
            // A table cell writes "|" as "\\|".
            let shown = "`\(f.defaultValue.json(pretty: false))`"
            XCTAssertTrue(doc.contains(shown) || doc.contains(shown.replacingOccurrences(of: "|", with: "\\|")), "docs/surfaces.md lacks \(f.path)'s default \(f.defaultValue.json(pretty: false))")
        }
        XCTAssertFalse(doc.contains("\u{2014}") || doc.contains("\u{2013}"), "no em or en dashes")
    }

    /// Review of #587: a file that set one place under the old defaults (`center: ["hour"]`, the docs' own example)
    /// must still read. A place the file sets takes its modules from the places left at their default.
    func testAPlaceTheFileSetsTakesItsModulesFromTheDefaults() throws {
        func bar(_ json: String) throws -> Surfaces.Bar {
            guard case .success(let c) = Surfaces.check(tree(json)) else { XCTFail("\(json) must read"); return Surfaces.defaults.bar }
            return c.surfaces.bar
        }
        let a = try bar(#"{"bar":{"modules":{"center":["hour"]}}}"#)
        XCTAssertEqual(a.center, [.hour])
        XCTAssertEqual(a.right, [.agents, .status, .split, .notifications, .clock], "a middle set without the clock keeps it at the right (review of #602)")
        let c = try bar(#"{"bar":{"modules":{"center":["date","clock"]}}}"#)
        XCTAssertEqual(c.right, [.agents, .status, .split, .notifications], "a middle that holds the clock keeps it there")
        let d = try bar(#"{"bar":{"modules":{"center":["hour"],"right":["status"]}}}"#)
        XCTAssertEqual(d.right, [.status], "a right the file sets is left as written")
        let b = try bar(#"{"bar":{"modules":{"right":["mark","clock"]}}}"#)
        XCTAssertEqual(b.left, [.workspaces, .split, .appMenus])
        XCTAssertEqual(b.right, [.mark, .clock])
        XCTAssertEqual(b.center, [], "clock left the default middle")
        // A saved list from before the Omarchy defaults is the user's: it keeps its hour and its places.
        let old = try bar(#"{"bar":{"modules":{"left":["mark","workspaces","app-menus"],"center":["date"],"right":["status","hour","clock"]}}}"#)
        XCTAssertEqual(old.center, [.date])
        XCTAssertEqual(old.right, [.status, .hour, .clock])
    }

    /// 2026-11-22: workspace purposes, the daily focus and the alarm are gone. A file a build with them wrote still reads,
    /// warned about, as if those values and keys were left out; nothing in it is an error, so the rest still applies.
    func testAFileWrittenWithPurposesStillReads() throws {
        let json = #"{"bar":{"enabled":true,"hideSystemMenuBar":true,"modules":{"left":["mark","workspaces","app-menus","purpose"],"center":["one-thing"],"right":["status","clock"]}},"dock":{"tileLabel":"purpose"},"newtab":{"chips":true},"alarm":{"wake":true,"wakeAt":"06:30"}}"#
        guard case .success(let c) = Surfaces.check(tree(json)) else { return XCTFail("a file from a build with purposes must read") }
        XCTAssertTrue(c.surfaces.bar.enabled, "the rest of the file still applies")
        XCTAssertEqual(c.surfaces.bar.left, [.mark, .workspaces, .appMenus])
        XCTAssertEqual(c.surfaces.bar.center, [])
        XCTAssertEqual(c.surfaces.bar.right, [.status, .clock])
        XCTAssertEqual(Set(c.warnings.map(\.path)), ["alarm", "bar.hideSystemMenuBar", "bar.modules.center", "bar.modules.left", "dock", "newtab.chips"])
        // A new write of a retired value is refused like any unknown one.
        guard case .failure = SurfacesOps.set("bar.modules.left", tree(#"["mark","purpose"]"#), file: file) else { return XCTFail("purpose is no module now") }
        guard case .failure = SurfacesOps.set("dock.tileLabel", .string("purpose"), file: file) else { return XCTFail("purpose is no tile label now") }
    }

    /// 2026-11-23: the Workspace Dock is gone. A file a build with it wrote still reads with no error: its `dock` group
    /// and the status menu's `dock` row are warned about and left out, and the rest applies. A new write of either is refused.
    func testAFileWrittenWithTheDockStillReads() throws {
        let json = #"{"version":1,"bar":{"height":30},"dock":{"tileLabel":"icons","restTile":false},"menu":{"order":["dock","quit","settings"],"hidden":["dock","update"]}}"#
        try json.write(toFile: file, atomically: true, encoding: .utf8)
        guard case .document(let d) = SurfacesFile.load(path: file) else { return XCTFail("a file from a build with the dock must read") }
        XCTAssertEqual(d.surfaces.bar.height, 30, "the rest of the file still applies")
        XCTAssertEqual(d.surfaces.menu.order, [.quit, .settings])
        XCTAssertEqual(d.surfaces.menu.hidden, [.update])
        XCTAssertFalse(d.surfaces.menu.rows.map(\.rawValue).contains("dock"))
        XCTAssertEqual(Set(d.warnings.map(\.path)), ["dock", "menu.hidden", "menu.order"])
        XCTAssertTrue(d.warnings.allSatisfy { $0.message.contains("went with the Workspace Dock (removed 2026-11-23)") }, "\(d.warnings)")
        guard case .failure(let f) = SurfacesOps.set("dock.restTile", .bool(true), file: file) else { return XCTFail("the dock group is gone") }
        XCTAssertTrue(f.message.contains("Workspace Dock"), f.message)
        guard case .failure = SurfacesOps.set("menu.hidden", tree(#"["dock"]"#), file: file) else { return XCTFail("dock is no menu row now") }
        // Another set still works on the old file, and keeps it readable.
        XCTAssertNoThrow(try SurfacesOps.set("bar.height", .number(32), file: file).get())
        // `get` gives what is in force, so it can be set back.
        let order = try XCTUnwrap(SurfacesOps.get("menu.order", file: file).get().object?["value"])
        XCTAssertEqual(order, tree(#"["quit","settings"]"#))
        XCTAssertNoThrow(try SurfacesOps.set("menu.order", order, file: file).get())
        XCTAssertNil(try SurfacesOps.get(nil, file: file).get().at(["value", "dock"]))
    }

    /// The day forms of the clock are taken and read back; the 12h and 24h forms still read as they did.
    func testEveryClockFormatReadsBack() throws {
        for f in Surfaces.ClockFormat.allCases {
            XCTAssertNoThrow(try SurfacesOps.set("bar.clockFormat", .string(f.rawValue), file: file).get(), f.rawValue)
            guard case .document(let d) = SurfacesFile.load(path: file) else { return XCTFail("the file reads back") }
            XCTAssertEqual(d.surfaces.bar.clockFormat, f)
        }
        XCTAssertEqual(Surfaces.schema.at(["properties", "bar", "properties", "clockFormat", "enum"]),
                       .array(["12h", "24h", "day-12h", "day-24h"].map(SurfaceValue.string)))
    }
}

private final class Seen: @unchecked Sendable {
    private let lock = NSLock()
    private var list: [Surfaces] = []
    func add(_ s: Surfaces) { lock.lock(); list.append(s); lock.unlock() }
    var all: [Surfaces] { lock.lock(); defer { lock.unlock() }; return list }

    final class Lines: @unchecked Sendable {
        private let lock = NSLock()
        private var list: [String] = []
        func add(_ s: String) { lock.lock(); list.append(s); lock.unlock() }
        var all: [String] { lock.lock(); defer { lock.unlock() }; return list }
    }
}
