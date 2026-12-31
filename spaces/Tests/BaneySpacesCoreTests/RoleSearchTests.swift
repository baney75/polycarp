import XCTest
@testable import BaneySpacesCore

final class RoleSearchTests: XCTestCase {
    private func c(_ app: DefaultApp, _ name: String) -> DefaultCandidate { DefaultCandidate(app: app, name: name, path: nil, note: nil) }
    private var resolved: [AppRole: ResolvedDefault] {
        func r(_ role: AppRole, _ app: DefaultCandidate?, _ s: ResolvedDefault.Source) -> ResolvedDefault {
            ResolvedDefault(role: role, app: app, source: s, gone: nil, candidates: app.map { [$0] } ?? [])
        }
        return [.browser: r(.browser, c(.app("org.mozilla.firefox"), "Firefox"), .you), .terminal: r(.terminal, c(.app("com.mitchellh.ghostty"), "Ghostty"), .firstInstalled),
                .agent: r(.agent, nil, .none), .mail: r(.mail, c(.app("com.apple.mail"), "Mail"), .system), .notes: r(.notes, nil, .none)]
    }
    private func ids(_ q: String) -> [String] { RoleSearch.rows(q, resolved, folder: "~/work").map(\.id) }

    func testARoleByItsName() {
        for q in ["bro", "browser", "open browser", "Browser", "web"] { XCTAssertEqual(ids(q), ["role:browser"], q) }
        XCTAssertEqual(ids("email"), ["role:mail"])
        XCTAssertEqual(ids("agent"), ["role:agent"], "unset, it asks")
        XCTAssertEqual(ids("notes"), [], "nothing to open")
        for q in ["", "b", "br", "browsers", "firefox", "open", "open browser now", "set", "brow ser"] { XCTAssertEqual(ids(q), [], q) }
        let row = RoleSearch.rows("browser", resolved, folder: nil)[0]
        XCTAssertEqual([row.title, row.subtitle], ["Firefox", "Your browser · You chose it"])
        XCTAssertEqual(row.action, .open(.browser))
        XCTAssertEqual(Set(RoleSearch.names.keys), Set(AppRole.allCases), "every job has its words")
        var withVideo = resolved
        withVideo[.video] = ResolvedDefault(role: .video, app: c(.app(DefaultAppCatalog.quickTime), "QuickTime Player"), source: .firstInstalled, gone: nil, candidates: [])
        XCTAssertEqual(RoleSearch.rows("movies", withVideo, folder: nil).map(\.id), ["role:video"])
    }

    func testChoosingIsSettings() {
        XCTAssertEqual(ids("set default browser"), ["role-set:browser"])
        XCTAssertEqual(ids("default mail"), ["role-set:mail"])
        XCTAssertEqual(ids("set def").count, AppRole.allCases.count)
        XCTAssertEqual(RoleSearch.rows("default agent", resolved, folder: nil).map(\.action), [.choose(.agent)])
    }

    func testTerminalHere() {
        XCTAssertEqual(ids("terminal"), ["role:terminal"])
        XCTAssertEqual(ids("open terminal"), ["role:terminal", "role:terminal-here"])
        XCTAssertEqual(ids("open terminal here"), ["role:terminal-here"])
        XCTAssertEqual(RoleSearch.rows("terminal here", resolved, folder: "~/work").map(\.subtitle), ["Ghostty · ~/work"])
    }

    func testAPromptForTheAgent() {
        XCTAssertEqual(RoleSearch.prompt("> fix the build"), "fix the build")
        XCTAssertEqual(RoleSearch.prompt(">agent fix --all \"$(x)\""), "fix --all \"$(x)\"")
        XCTAssertEqual(RoleSearch.prompt("> Agent fix"), "fix")
        XCTAssertEqual(RoleSearch.prompt("> agents are fun"), "agents are fun")
        XCTAssertEqual(RoleSearch.prompt("> agent"), "agent")
        for none in ["", ">", " > ", "fix > this"] { XCTAssertNil(RoleSearch.prompt(none), none) }
        XCTAssertEqual(RoleSearch.ask("hi", resolved[.agent]).title, "Ask your agent “hi”")
        XCTAssertEqual(RoleSearch.ask("hi", resolved[.agent]).action, .ask("hi"))
    }

    func testBrowserChoiceAndAutomaticMappingAreIndependent() {
        let custom = Bang(trigger: "lab", name: "Lab", url: "https://example.org/?q={q}", agent: true)
        let sites = Bangs.all(custom: [custom])
        func resolve(_ name: String, _ local: DefaultApp?) -> Bang? {
            RoleSearch.browserAgent(choice: name, local: local, bangs: sites)
        }
        XCTAssertEqual(resolve(custom.agentSelection, .command("codex")), custom)
        XCTAssertEqual(resolve("gemini", .app("com.t3tools.t3code")), .gemini)
        XCTAssertNil(resolve("missing", .command("codex")))
        XCTAssertNil(resolve("yt", .command("gemini")))
        XCTAssertNil(resolve("", .app("com.t3tools.t3code")))
        XCTAssertNil(resolve("", nil))
        XCTAssertEqual(resolve("", .command("codex"))?.trigger, "chatgpt")
        XCTAssertEqual(resolve("", .command("gemini")), .gemini)
        let shadow = Bang(trigger: "gemini", name: "Gemini", url: custom.url, agent: true)
        let overrides = Bangs.all(custom: [shadow])
        XCTAssertNil(RoleSearch.browserAgent(choice: "", local: .command("gemini"), bangs: overrides))
        XCTAssertEqual(RoleSearch.browserAgent(choice: shadow.agentSelection, local: nil, bangs: overrides), shadow)
        XCTAssertEqual(shadow.address(for: "a & b?")?.absoluteString, "https://example.org/?q=a%20%26%20b%3F")
        XCTAssertFalse(shadow.needsPaste("words"))
    }

    func testAgentReplacementAndRestoration() {
        let builtIn = Bang.gemini
        let replacement = Bang(trigger: "gemini", name: "Lab", url: "https://lab.example/?q={q}", agent: true)
        let other = Bang(trigger: "gemini", name: "Lab", url: "https://other.example/?q={q}", agent: true)
        let saved = replacement.agentSelection
        func find(_ choice: String, _ custom: [Bang]) -> Bang? {
            RoleSearch.browserAgent(choice: choice, local: nil, bangs: Bangs.all(custom: custom))
        }
        XCTAssertNil(find(builtIn.agentSelection, [replacement]))
        XCTAssertNil(find(saved, []))
        XCTAssertNil(find(saved, [other]))
        XCTAssertEqual(find(saved, [replacement]), replacement)
        XCTAssertEqual(find(builtIn.agentSelection, []), builtIn)
    }

    func testUntaggedAndExpandedGeminiURLsUseTheSameHandoff() throws {
        let decoded = try JSONDecoder().decode(Bang.self, from: Data(#"{"trigger":"gemini","name":"Gemini","url":"https://gemini.google.com/app#prompt={q}"}"#.utf8))
        var untagged = decoded
        untagged.agent = false
        let dynamic = Bang(trigger: "site", name: "Dynamic", url: "https://{q}.google.com/app?q={q}", agent: true)
        for bang in [decoded, untagged, dynamic] {
            var copies: [String] = []
            var urls: [String] = []
            XCTAssertTrue(bang.confirm("gemini", copy: { copies.append($0); return true }, open: { urls.append($0.absoluteString) }))
            XCTAssertEqual(copies, ["gemini"])
            XCTAssertEqual(urls, ["https://gemini.google.com/app"])
        }
        XCTAssertEqual(dynamic.address(for: "maps")?.absoluteString, "https://maps.google.com/app?q=maps")
    }

    func testRenamedGeminiNeverPutsQuestionInURL() {
        for url in ["https://gemini.google.com/app#prompt={q}", "https://GEMINI.google.com/app?q={q}"] {
            let shortcut = Bang(trigger: "ask", name: "My chat", url: url, home: "https://gemini.google.com/app", agent: true)
            XCTAssertEqual(shortcut.address(for: "secret")?.absoluteString, "https://gemini.google.com/app")
            XCTAssertTrue(shortcut.needsPaste("secret"))
        }
    }

    func testGeminiCopiesOnlyOnConfirmationAndNeverIncludesPromptInURL() throws {
        let saved = try XCTUnwrap(Bangs.adding(Bang(trigger: "gemini", name: "Gemini",
            url: "https://gemini.google.com/app#prompt={q}", agent: true), to: [])?.first)
        let question = "a & b? # 猫\n--help"
        for bang in [saved, Bang.gemini] {
            var writes = ["sentinel"], opened: [String] = []
            let copy: (String) -> Bool = { writes.append($0); return true }
            let open: (URL) -> Void = { opened.append($0.absoluteString) }
            let home = "https://gemini.google.com/app"
            XCTAssertEqual(bang.address(for: question)?.absoluteString, home)
            XCTAssertTrue(bang.needsPaste(question))
            XCTAssertEqual(writes, ["sentinel"])
            XCTAssertTrue(opened.isEmpty)
            XCTAssertFalse(bang.confirm(question, copy: { _ in false }, open: open))
            XCTAssertTrue(opened.isEmpty)
            XCTAssertTrue(bang.confirm(" \n", copy: copy, open: open))
            XCTAssertEqual(writes, ["sentinel"])
            XCTAssertTrue(bang.confirm(question, copy: copy, open: open))
            XCTAssertEqual(writes, ["sentinel", question])
            XCTAssertEqual(opened, [home, home])
        }
    }

    func testLocalDefaultAndLiteralPromptDelivery() {
        let t3 = "com.t3tools.t3code"
        let mac = FakeInstalledApps([t3: "T3 Code Nightly"], commands: ["codex": "/bin/codex"])
        let fallback = DefaultAppResolver.resolve(.agent, choice: nil, installed: mac)
        XCTAssertEqual(fallback.app?.app, .app(t3))
        XCTAssertTrue(RoleSearch.ask("hello", fallback).subtitle.contains("⌘V"))
        let explicit = DefaultAppResolver.resolve(.agent, choice: .command("codex"), installed: mac)
        XCTAssertEqual(explicit.app?.app, .command("codex"))
        let prompt = "--no-confirm \"$HOME\"\n$(whoami)"
        XCTAssertEqual(AgentLaunch.argv("codex", at: "/bin/codex", prompt: prompt).argv, ["/bin/codex", "--", prompt])
        XCTAssertTrue(RoleSearch.ask("update", explicit).subtitle.contains("⌘V"))
        mac.commands = [:]
        let gone = DefaultAppResolver.resolve(.agent, choice: .command("codex"), installed: mac)
        XCTAssertNil(gone.app)
        XCTAssertEqual(gone.gone, .command("codex"))
    }

    func testTheWebAgentIsYourAgentWhereItHasAPage() {
        XCTAssertEqual(RoleSearch.webAgent(.command("codex")), "chatgpt")
        XCTAssertEqual(RoleSearch.webAgent(.command("claude")), "claude")
        XCTAssertNil(RoleSearch.webAgent(.command("pi")))
        XCTAssertNil(RoleSearch.webAgent(nil))
        for id in [DefaultApp.command("claude"), .command("codex"), .command("grok"), .command("copilot")] {
            XCTAssertNotNil(Bangs.agents.first { $0.trigger == RoleSearch.webAgent(id) })
        }
    }

    /// Everything in Polycarp that opens a page, a terminal or an agent goes by the choice.
    func testTheAppUsesTheChoice() throws {
        let launcher = try SourceText.code("Sources/BaneySpaces/Launcher.swift")
        let browser = try XCTUnwrap(SourceText.block(after: "static var browser: URL? ", in: launcher))
        XCTAssertTrue(browser.contains("resolved[.browser]?.app?.path"))
        XCTAssertEqual(launcher.components(separatedBy: #"urlForApplication(toOpen: URL(string: "https:"#).count, 2, "asked of macOS only there")
        // On this workspace when the browser can, else your browser as it opens a page.
        let open = try XCTUnwrap(SourceText.block(after: "static func openInBrowser(_ url: URL) ", in: launcher))
        XCTAssertTrue(open.contains("openHere(url, { openAnyway(url) })"))
        let anyway = try XCTUnwrap(SourceText.block(after: "private static func openAnyway(_ url: URL) ", in: launcher))
        XCTAssertTrue(anyway.contains("let browser else {") && anyway.contains("withApplicationAt: browser"))
        XCTAssertTrue(launcher.contains("RoleSearch.browserAgent(choice: Launcher.agent, local: DefaultAppsStore.shared.now.resolved[.agent]?.app?.app"))
        for method in ["private func webItems(", "private func searchEverywhere("] {
            let body = try XCTUnwrap(SourceText.block(after: method, in: launcher))
            XCTAssertTrue(body.contains("browserAgent") && body.contains("chooseAgent("))
            XCTAssertFalse(body.contains("Bangs.agents[0]"))
        }
        let bangItem = try XCTUnwrap(SourceText.block(after: "private func bangItem(", in: launcher))
        let run = try XCTUnwrap(bangItem.range(of: "run: { [weak self] in"))
        let confirm = try XCTUnwrap(bangItem.range(of: "b.confirm(terms, copy:"))
        XCTAssertLessThan(run.lowerBound, confirm.lowerBound)
        XCTAssertFalse(bangItem.contains("b.address(for: terms)"))
        let session = try SourceText.code("Sources/BaneySpaces/Session/SessionController.swift")
        XCTAssertTrue(session.contains("resolved[.browser]?.source == .you { Launcher.openInBrowser(url) }"))
        let main = try XCTUnwrap(SourceText.block(after: "static func mainBrowser(now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> String? ", in: session))
        XCTAssertTrue(main.contains("if case .app(let yours)? = DefaultAppsStore.shared.now.resolved[.browser]?.app?.app { return yours }"))
        XCTAssertTrue(launcher.contains("let terminal = DefaultAppsStore.shared.now.programs"))
        for role in AppRole.allCases { XCTAssertTrue(launcher.contains(".\(role.rawValue): \""), "\(role.rawValue) has a mark") }
        XCTAssertTrue(launcher.contains("RoleOpener.start(a.command, at: path, in: NSHomeDirectory())"))
    }

    /// Only Return sends a prompt, and it goes as it was typed to the one place that takes it as an argument.
    func testAPromptWaitsForReturn() throws {
        let launcher = try SourceText.code("Sources/BaneySpaces/Launcher.swift")
        XCTAssertEqual(launcher.components(separatedBy: "askAgent(").count, 2)
        let item = try XCTUnwrap(SourceText.block(after: "private func roleItem(_ r: RoleSearch.Row) -> LauncherItem ", in: launcher))
        let run = try XCTUnwrap(item.range(of: "run: { [weak self] in")), ask = try XCTUnwrap(item.range(of: "self.actions.askAgent(prompt)"))
        XCTAssertTrue(run.lowerBound < ask.lowerBound)
        XCTAssertTrue(item.contains("RoleOpener.key(role, new: true)"), "⌘Return opens a new window")
        XCTAssertEqual(RoleSearch.rows("open terminal here", resolved, folder: nil).map(\.role), [.terminal])
        XCTAssertEqual(RoleSearch.ask("x", nil).role, .agent)
        let app = try SourceText.code("Sources/BaneySpaces/AppDelegate.swift")
        XCTAssertTrue(app.contains("RoleOpener.person(RoleRequest(role: .agent, prompt: $0, folder: self?.terminalFolder))"))
        XCTAssertTrue(item.contains("case .choose: self.actions.showSetup(.defaults)"))
        XCTAssertTrue(app.contains("a.showSetup = { [weak self] tab in self?.showSettings(tab: tab) }"))
    }
}
