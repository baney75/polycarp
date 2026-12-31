import BaneySpacesCore
import Darwin
import Foundation

// `baneyspaces`: the command line side of BaneySpaces' the session engine, for you, for agents and for hooks.
// Foundation only, no AppKit, so a hook costs a few milliseconds. Talks to the running app over
// its socket. Also installed as `ghostdeck`, the name of the Ghostdeck app BaneySpaces replaced.

let me = (CommandLine.arguments.first as NSString?)?.lastPathComponent ?? Product.commandName

let usage = """
usage: \(me) <command>

  ls [--json]                 everything the session engine wraps: terminals, agents, browser tabs
  focus <id | words>          bring it forward (an ID from ls, or a fuzzy search)
  open <url>                  open in your default browser
  open <role> [--new] [--in DIR] [--prompt TEXT]
                              the app for a job (agent, terminal, mail, ...; see defaults): goes to its window,
                              or opens it; --new always opens a window. DIR for agent, terminal, editor and files,
                              TEXT for the agent
  search [--open] [--json] [--] <text>
                              one search, as the launcher and the new tab page do it: open tabs and
                              windows that match, bang completions, then the web (search.engine); one
                              JSON line per result, best first; --open performs the top one
  play <file>                 show a song, video or photo in Polycarp's player (its folder is the playlist)
  send <id | words> <text>    type text into a Ghostty terminal, as if pasted
  term [shell|claude|codex] [--cmd "<command>"] [--host <tailnet device>] [--quick]
                              a terminal in Polycarp's own window (Ghostty's engine); --host opens a shell
                              on that device over Tailscale, --quick the drop-down quick terminal
  notify [message]            flag the terminal this runs in as needing you
  state                       the session engine's live state as JSON
  agent status|on [N]|off     the agent workspace: a workspace of its own for agent apps, out of your way
  agent windows [--json]      the windows on the agent workspace (docs/agent-workspace-api.md)
  agent move <window number>  send a window Polycarp places to the agent workspace
  agent probe [--rounds N] [--seconds S] [--json]
                              time tiling on the agent workspace, off screen, with windows of its own (1 to 10
                              rounds, 3; at most S seconds, 1 to 300, 180); exit 1 on a miss, 2 on a refusal
  phone ls|ui|shot|tap|swipe|type|key|shell|mirror   phones for agents (phone help)
  contacts find <query> [--json] [--full]
                              people in Contacts: names and the kinds of handles (--full adds numbers)
  contacts call|facetime|message|email <query> [--text TEXT]
                              open the Phone app, FaceTime, Messages with a draft, or Mail for one person;
                              Polycarp never sends a message: the owner presses Send (docs/contacts.md)
  set <setting> <value>       appearance.theme omarchy|baneyspaces|minimal or appearance.palette auto|<name>;
                              applies at once, no restart
  get [setting]               read one setting, or both
  surfaces get|set|apply|reset|schema|validate [--json]
                              the one file every surface reads: bar, desktop, menu,
                              new tab, idle screen (surfaces help, docs/surfaces.md)
  paper set <what> [--on desktop,newtab,idle|all] | get | reset [--on ...] [--json]
                              what lies behind the desktop, the new tab and the idle screen: a picture,
                              an https URL, #RRGGBB or a scene (paper help, docs/surfaces.md)
  filters ls | set '<json rule>' | rm <id> | reset [--json]
                              feed filters for Polycarp's browser extension (filters help, docs/guide.md)
  edits ls | set '<json edit>' | on <id> | off <id> | rm <id> | reset [--json]
                              what the extension changes on the pages of sites you name
                              (edits help, docs/edits.md)
  style path|show|check [file]|example|set '<sel>' <prop> <value>|unset '<sel>' [prop]|reset [--json]
                              style.css: restyle the bar, the panels and the tiling outline past the theme
                              (style help, docs/style.md)
  defaults [get|candidates|set|reset] [--json]
                              which app does each job: agent, browser, terminal and more
                              (defaults help, docs/default-apps.md)
  tile status|on|off|<command> [--json]
                              windows side by side on a workspace (tile help, docs/tiling.md)
  keys [--json]               every Polycarp shortcut, grouped, with your modifier (docs/keys.md)
  update --check|--now        ask Polycarp for a newer release (exit 100 when one is out), or install it
  --version                   this command's version and the commit it was built from
  remote on|off|status|token  let your other machines (tailnet only) look at this one
  --on HOST <command>         run ls or agent status on another machine
  hook claude|grok            for agent hooks: reads the hook JSON on stdin
  event --state S [--agent A] [--session ID] [--cwd DIR] [--message M] [--started] [--at SECS]
                              report any agent's state (working, waiting, idle, end);
                              --started with working: a prompt was just submitted;
                              --at SECS: when it happened (unix seconds, default now;
                              how long a prompt counts is timed from when the app gets it)
  hooks install|uninstall|status   Claude Code and Grok hooks
  skill install               the agent skill into ~/.claude/skills/polycarp-spaces
  doctor                      what's working and what isn't
  newtab-host                 the new tab page's native messaging host: one framed request on stdin,
                              one framed reply on stdout (docs/newtab.md)
"""

func fail(_ msg: String, code: Int32 = 1) -> Never {
    FileHandle.standardError.write((msg + "\n").data(using: .utf8)!)
    exit(code)
}

func out(_ s: String) { print(s) }

/// The controlling terminal of this process ("/dev/ttys004"), or "".
func controllingTTY() -> String {
    var info = kinfo_proc()
    var size = MemoryLayout<kinfo_proc>.stride
    var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
    guard sysctl(&mib, 4, &info, &size, nil, 0) == 0 else { return "" }
    let dev = info.kp_eproc.e_tdev
    guard dev != -1, dev != 0, let name = devname(dev, S_IFCHR) else { return "" }
    return "/dev/" + String(cString: name)
}

/// The app this runs under: macOS sets it for every process an app starts (Ghostty, Grok Bot…).
var launchingApp: String { ProcessInfo.processInfo.environment["__CFBundleIdentifier"] ?? "" }

/// `--on HOST`: send the command to BaneySpaces on another machine on your tailnet.
var remoteHost: String?

/// The token for `host`: $BANEYSPACES_TOKEN, or ~/.config/baneyspaces/remotes.json ({"host": "token"}).
func remoteToken(_ host: String) -> String? {
    if let t = ProcessInfo.processInfo.environment["BANEYSPACES_TOKEN"], !t.isEmpty { return t }
    let url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/baneyspaces/remotes.json")
    guard let d = FileManager.default.contents(atPath: url.path),
          let map = (try? JSONSerialization.jsonObject(with: d)) as? [String: String] else { return nil }
    return map[host]
}

func call(_ r: Wire.Request, timeout: Double = 2) -> Wire.Reply {
    if let host = remoteHost {
        guard let token = remoteToken(host) else {
            fail("no token for \(host): run `polycarp-spaces remote token` there, then put it in ~/.config/baneyspaces/remotes.json as {\"\(host)\": \"…\"} or in $BANEYSPACES_TOKEN")
        }
        var r = r
        r.token = token
        guard let reply = Wire.callRemote(host: host, r, timeout: max(timeout, 5)) else { fail("\(host) didn't answer: is Polycarp running there with `polycarp-spaces remote on`?") }
        if !reply.ok { fail(reply.error ?? "failed") }
        return reply
    }
    guard let reply = Wire.call(r, timeout: timeout) else { fail("Polycarp isn't running, or hasn't finished starting (it needs Accessibility).") }
    if !reply.ok { fail(reply.error ?? "failed") }
    return reply
}

func flag(_ name: String, in args: [String]) -> String? {
    guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
    return args[i + 1]
}

/// Whether a flag without a value is there, never taking another flag's value for it.
func hasSwitch(_ name: String, in args: [String], valued: Set<String>) -> Bool {
    var i = 0
    while i < args.count {
        if valued.contains(args[i]) { i += 2; continue }
        if args[i] == name { return true }
        i += 1
    }
    return false
}

// The new tab page's native messaging host (docs/newtab.md): Chrome starts this with the page's origin as the first
// argument. One framed request on stdin, one framed reply on stdout, nothing else written there, then exit.
if NewTabHost.startedByBrowser(CommandLine.arguments) {
    exit(NewTabHost.serve(input: STDIN_FILENO, output: STDOUT_FILENO, source: .live()) ? 0 : 1)
}

// A quit left this behind to restart the Dock once that's safe. See `DockRestartHelper`.
if CommandLine.arguments.count == 3, CommandLine.arguments[1] == DockRestartHelper.argument {
    DockRestartHelper.run(names: Set(CommandLine.arguments[2].split(separator: ",").map(String.init)))
}

var argv = Array(CommandLine.arguments.dropFirst())
// Only in front of the command: a later `--on` belongs to the command, not to us.
if argv.first == "--on", argv.count > 1 {
    remoteHost = argv[1]
    argv.removeFirst(2)
}
let args = argv
guard let cmd = args.first else { out(usage); exit(0) }
let rest = Array(args.dropFirst())

switch cmd {
case "ls", "list":
    let items = call(Wire.Request(op: .list)).items ?? []
    if rest.contains("--json") {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        out(String(data: try! enc.encode(items), encoding: .utf8)!)
    } else {
        for i in items {
            let mark = i.focused ? "*" : " "
            let state = i.activity == .shell ? "" : "[\(i.activity)] "
            let detail = i.detail.isEmpty ? "" : "  — \(i.detail)"
            let ws = i.workspace > 0 ? "  (workspace \(i.workspace))" : ""
            out("\(mark) \(i.id)\t\(i.appName)\t\(state)\(i.label)\(detail)\(ws)")
        }
    }

case "focus", "go":
    guard !rest.isEmpty else { fail("usage: \(me) focus <id | words>", code: 2) }
    let r = call(Wire.Request(op: .focus, target: rest.joined(separator: " ")))
    if let label = r.info?["label"] { out("→ \(label)") }

case "search":
    SearchCommand.run(rest, remote: remoteHost != nil)

case "open":
    guard let url = rest.first else { fail("usage: \(me) open <url | role>", code: 2) }
    if let parsed = RoleRequest.parse(rest, cwd: FileManager.default.currentDirectoryPath) {
        guard remoteHost == nil else { fail("apps are opened on this machine only", code: 2) }
        switch parsed {
        case .failure(let f): fail([f.message, f.suggestion].compactMap { $0 }.joined(separator: "\n"), code: f.exit)
        case .success(let request):
            var isDir: ObjCBool = false
            if let d = request.folder, !FileManager.default.fileExists(atPath: d, isDirectory: &isDir) || !isDir.boolValue { fail("no such folder: \(d)") }
            let reply = call(request.wire(caller: launchingApp.isEmpty ? "cli" : launchingApp))
            let app = reply.info?["app"] ?? ""
            print([app, reply.info?["did"] ?? ""].filter { !$0.isEmpty }.joined(separator: ": "))
        }
        break
    }
    _ = call(Wire.Request(op: .open, target: url))

case "play":
    // The built-in player (spec/player.md). The path is checked here, so the app never waits on the disk for it.
    guard remoteHost == nil else { fail("play opens files on this machine only", code: 2) }
    guard rest.count == 1 else { fail("usage: \(me) play <file>", code: 2) }
    let cwd = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
    let file = URL(fileURLWithPath: (rest[0] as NSString).expandingTildeInPath, relativeTo: cwd).standardizedFileURL
    var isDir: ObjCBool = false
    guard FileManager.default.fileExists(atPath: file.path, isDirectory: &isDir), !isDir.boolValue else { fail("no such file: \(file.path)") }
    guard PlayerMedia.kind(of: file.path) != nil else { fail("the player opens \(PlayerMedia.extensionList) files", code: 2) }
    let sent = Wire.send(Wire.Request(op: .play, target: file.path, caller: launchingApp.isEmpty ? "cli" : launchingApp), timeout: 2)
    if let reply = sent.reply {
        if !reply.ok { fail(reply.error ?? "the player didn't open it") }
        break
    }
    if sent.connected { fail("Polycarp took the request but didn't answer; it may still open the file") }
    // Not running, or a build without the player: let macOS hand the file to Polycarp, which starts it if need be.
    let open = Process()
    open.executableURL = URL(fileURLWithPath: "/usr/bin/open")
    open.arguments = ["-b", Product.bundleID, file.path]
    do { try open.run(); open.waitUntilExit() } catch { fail("couldn't start Polycarp: \(error.localizedDescription)") }
    if open.terminationStatus != 0 { fail("Polycarp isn't installed or couldn't open \(file.lastPathComponent)") }

case "send":
    guard rest.count >= 2 else { fail("usage: \(me) send <id | words> <text>", code: 2) }
    _ = call(Wire.Request(op: .send, target: rest[0], text: rest.dropFirst().joined(separator: " ")))

case "term", "terminal":
    // Polycarp's built-in terminal. Local only: another machine never opens a shell here (`Remote.allows`).
    guard remoteHost == nil else { fail("term opens a terminal on this Mac; use --host <device> for a shell on another one", code: 2) }
    switch TerminalLaunch.parse(rest) {
    case .failure(let e): fail(e.description, code: 2)
    case .success(let launch):
        // The first `term` of a run starts libghostty and loads your Ghostty config on Polycarp's main thread, so it
        // gets longer than the usual 2 s. A late reply was still delivered: say so, so nobody opens a second one.
        let (reply, connected) = Wire.send(launch.request, timeout: 10)
        guard let reply else {
            fail(connected ? "Polycarp got the request but didn't answer within 10 s; the terminal may still open, so look before running this again."
                           : "Polycarp isn't running, or hasn't finished starting (it needs Accessibility).")
        }
        if !reply.ok { fail(reply.error ?? "failed") }
        if let note = reply.info?["note"] { print(note) }
    }

case "notify":
    let tty = controllingTTY()
    let ev = AgentEvent(agent: "notify", session: tty.isEmpty ? UUID().uuidString : tty,
                        cwd: FileManager.default.currentDirectoryPath, tty: tty, app: launchingApp, state: .waiting,
                        message: rest.joined(separator: " "), at: Date().timeIntervalSince1970)
    _ = call(Wire.Request(op: .notify, text: rest.joined(separator: " "), event: ev))

case "state":
    guard let d = FileManager.default.contents(atPath: Wire.statePath) else { fail("no state yet: is Polycarp running?") }
    out(String(data: d, encoding: .utf8) ?? "")

case "set", "get":
    if cmd == "set" && rest.count != 2 {
        fail("usage: \(me) set <setting> <value>\n  " + SettingKey.allCases.map(\.usage).joined(separator: "\n  "), code: 2)
    }
    if cmd == "get" && rest.count > 1 { fail("usage: \(me) get [setting]", code: 2) }
    // Who is asking, for trace.log: an agent says its name in $BANEYSPACES_AGENT, otherwise the app that ran this.
    let caller = ProcessInfo.processInfo.environment["BANEYSPACES_AGENT"].flatMap { $0.isEmpty ? nil : $0 }
        ?? (launchingApp.isEmpty ? "cli" : launchingApp)
    let reply = call(Wire.Request(op: .setting, target: rest.first, text: cmd == "set" ? rest[1] : nil, caller: caller))
    let info = reply.info ?? [:]
    if rest.count == 1 && cmd == "get" { out(info[SettingKey(name: rest[0])?.rawValue ?? ""] ?? "") }
    else { for k in info.keys.sorted() { out("\(k) \(info[k] ?? "")") } }
case "remote":
    // Local only: whether other machines on your tailnet can send work here.
    guard remoteHost == nil else { fail("remote is set on each machine itself", code: 2) }
    let sub = rest.first ?? "status"
    guard ["on", "off", "status", "token"].contains(sub) else { fail("usage: \(me) remote on|off|status|token", code: 2) }
    let r = call(Wire.Request(op: .remote, text: sub))
    let info = r.info ?? [:]
    if sub == "token" { out(info["token"] ?? ""); break }
    out("remote: \(info["remote"] ?? "?")" + (info["listening"].map { " (\($0))" } ?? ""))

case "sandbox":
    // The throwaway macOS VM was removed from Polycarp (2026-11-21): one line, nothing runs.
    fail(AgentWorkspace.sandboxRemoved, code: 2)

case "phone", "phones":
    PhoneCommand.run(rest)

case "surfaces":
    SurfacesCommand.run(rest, remote: remoteHost != nil)
case "paper":
    PaperCommand.run(rest, remote: remoteHost != nil)
case "filters", "filter":
    FiltersCommand.run(rest, remote: remoteHost != nil)
case "edits", "edit":
    EditsCommand.run(rest, remote: remoteHost != nil)
case "style":
    StyleCommand.run(rest, remote: remoteHost != nil)
case "defaults":
    DefaultsCommand.run(rest, remote: remoteHost != nil)
case TerminalJob.verb where remoteHost == nil:
    RunJobCommand.run(rest)

case "tile":
    TileCommand.run(rest, remote: remoteHost != nil)
case "keys":
    KeysCommand.run(rest, remote: remoteHost != nil)
case "contacts", "contact":
    // Asked of the running app, which holds the Contacts permission and the index the launcher uses. Local only.
    guard remoteHost == nil else { fail("contacts are read on this Mac only", code: 2) }
    switch ContactsCommand.request(rest) {
    case .failure(let problem): fail(problem.message, code: 2)
    case .success(var request):
        request.caller = ProcessInfo.processInfo.environment["BANEYSPACES_AGENT"].flatMap { $0.isEmpty ? nil : $0 }
            ?? (launchingApp.isEmpty ? "cli" : launchingApp)
        let reply = call(request)
        if request.text == "find" {
            let people = reply.contacts ?? []
            if rest.contains("--json") {
                let enc = JSONEncoder()
                enc.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
                out(String(data: try! enc.encode(people), encoding: .utf8)!)
            } else {
                out(people.isEmpty ? "no one in Contacts matches" : people.map(\.line).joined(separator: "\n"))
            }
        } else {
            let info = reply.info ?? [:]
            if rest.contains("--json") {
                let enc = JSONEncoder()
                enc.outputFormatting = [.prettyPrinted, .sortedKeys]
                out(String(data: try! enc.encode(info), encoding: .utf8)!)
            } else {
                let value = info["value"].map { " \($0)" } ?? ""
                out("opened \(info["verb"] ?? "?") for \(info["name"] ?? "?") (\(info["handle"] ?? "?")\(value))")
                if let note = info["note"] { out(note) }
            }
        }
    }

case "agent":
    // The agent workspace: agents work there while you work here.
    let sub = rest.first ?? "status"
    if sub == "probe" { probeCommand(Array(rest.dropFirst())) }
    let r = call(Wire.Request(op: .agent, text: sub, args: Array(rest.dropFirst()).filter { $0 != "--json" }))
    let info = r.info ?? [:]
    if sub == "windows" {
        // The API's reply as it came (docs/agent-workspace-api.md), or one window a line.
        guard let wins = AgentAPI.decodeWindows(r) else { fail("the agent workspace API answered without a window list") }
        if rest.contains("--json") {
            let enc = JSONEncoder()
            enc.outputFormatting = [.prettyPrinted, .sortedKeys]
            out(String(data: try! enc.encode(wins), encoding: .utf8)!)
        } else {
            out(wins.isEmpty ? "no windows on agent workspace \(info["workspace"] ?? "?")" : wins.map { "\($0.id)\t\($0.app)\t\($0.title)" }.joined(separator: "\n"))
        }
    } else if sub == "move" {
        out("window \(info["window"] ?? "?") is on agent workspace \(info["workspace"] ?? "?")")
    } else if rest.contains("--json") {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        struct Out: Encodable { let info: [String: String]; let items: [Item] }
        out(String(data: try! enc.encode(Out(info: info, items: r.items ?? [])), encoding: .utf8)!)
    } else if sub == "status" || sub == "on" {
        guard let ws = info["workspace"], ws != "off" else { out("agent workspace: off (polycarp-spaces agent on [N])"); break }
        out("agent workspace: \(ws) (you're on \(info["current"] ?? "?"))")
        let wins = info.filter { $0.key.hasPrefix("window.") }.sorted { $0.key < $1.key }.map(\.value)
        out(wins.isEmpty ? "  no windows there yet" : wins.map { "  " + $0 }.joined(separator: "\n"))
    } else {
        out(info.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value)" }.joined(separator: "\n"))
    }

case "hook":
    // Never slow an agent down or fail its turn: short timeout, no output, always exit 0.
    let data = FileHandle.standardInput.readDataToEndOfFile()
    let agent = rest.first ?? "claude"
    if ["claude", "grok"].contains(agent),
       let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
       let ev = AgentEvent.hook(json, agent: agent, tty: controllingTTY(), app: launchingApp, at: Date().timeIntervalSince1970) {
        _ = Wire.call(Wire.Request(op: .event, event: ev), timeout: 0.3)
    }
    exit(0)

case "event":
    guard let s = flag("--state", in: rest), let state = AgentEvent.State(rawValue: s) else {
        fail("usage: \(me) event --state working|waiting|idle|end [--agent A] [--session ID] [--cwd DIR] [--message M] [--started] [--at SECS]", code: 2)
    }
    let started = hasSwitch("--started", in: rest, valued: ["--state", "--agent", "--session", "--cwd", "--message", "--at"])
    if started && state != .working { fail("--started goes with --state working: it says a prompt was just submitted", code: 2) }
    var at = Date().timeIntervalSince1970
    if hasSwitch("--at", in: rest, valued: ["--state", "--agent", "--session", "--cwd", "--message"]) {
        guard let v = flag("--at", in: rest), let t = Double(v) else { fail("--at takes unix seconds, like 1761864000", code: 2) }
        if let why = AgentEvent.stampProblem(at: t, started: started, now: Date().timeIntervalSince1970) { fail(why, code: 2) }
        at = t
    }
    let tty = controllingTTY()
    let ev = AgentEvent(agent: flag("--agent", in: rest) ?? "agent",
                        session: flag("--session", in: rest) ?? (tty.isEmpty ? "default" : tty),
                        cwd: flag("--cwd", in: rest) ?? FileManager.default.currentDirectoryPath,
                        tty: tty, app: launchingApp, state: state, message: flag("--message", in: rest) ?? "",
                        at: at, started: started)
    _ = Wire.call(Wire.Request(op: .event, event: ev), timeout: 0.5)

case "hooks":
    switch rest.first {
    case "install": out(Hooks.install())
    case "uninstall": out(Hooks.uninstall())
    case "status", nil: out(Hooks.status())
    default: fail("usage: \(me) hooks install|uninstall|status", code: 2)
    }

case "update":
    // The app's own updater: the same check and the same signed installer as Settings > Updates.
    guard remoteHost == nil else { fail("update runs on each machine itself", code: 2) }
    let usage = "usage: \(me) update --check|--now"
    if rest == ["--help"] { out(usage); exit(0) }
    guard rest.count == 1, let what = rest.first, ["--check", "--now"].contains(what) else { fail(usage, code: 2) }
    func ask(_ text: String) -> UpdateReport {
        guard let reply = Wire.call(Wire.Request(op: .update, text: text), timeout: 5) else { fail("Polycarp isn't running, so it can't check for updates. Open it and try again.") }
        guard let report = UpdateReport(info: reply.info) else { fail(reply.error ?? "this Polycarp is too old to be asked for updates; use Settings > Updates") }
        if !reply.ok, let error = reply.error, text == "now" { fail(error) }
        return report
    }
    // Ask for a fresh check, then wait for it to finish: `checks` goes up when it has.
    let before = ask("check")
    var report = before
    let giveUp = Date().addingTimeInterval(60)
    while report.checks == before.checks, report.state != .installing, Date() < giveUp {
        usleep(500_000)
        report = ask("status")
    }
    if report.checks == before.checks, report.state != .installing { fail("Polycarp did not finish checking for updates within a minute. Try again, or use Settings > Updates.") }
    if what == "--now", report.state == .available { report = ask("now") }
    out(report.line)
    exit(what == "--now" && report.state == .installing ? 0 : report.exitCode)

case "--version", "version":
    // Read from the app this command sits in, never by asking the running app: the file on disk is what is installed.
    out(InstalledBuild.line(executable: Bundle.main.executablePath ?? CommandLine.arguments[0], name: Product.commandName))

case "skill":
    guard rest.first == "install" else { fail("usage: \(me) skill install", code: 2) }
    out(Skill.install())

case "doctor":
    let reply = Wire.call(Wire.Request(op: .ping), timeout: 1)
    out("app:    " + (reply?.ok == true ? "running (\(reply?.info?["version"] ?? "?"))" : "not running"))
    for (k, v) in (reply?.info ?? [:]).sorted(by: { $0.key < $1.key }) where k != "version" { out("  \(k): \(v)") }
    out("hooks:  " + Hooks.status())
    out("skill:  " + (FileManager.default.fileExists(atPath: Skill.dest.path) ? "installed at \(Skill.dest.path)" : "not installed (\(me) skill install)"))

case NewTabHost.command:
    // The same host Chrome starts, by name, for trying it by hand: printf a framed request into it.
    exit(NewTabHost.serve(input: STDIN_FILENO, output: STDOUT_FILENO, source: .live()) ? 0 : 1)

case "-h", "--help", "help": out(usage)
default: fail(usage, code: 2)
}
