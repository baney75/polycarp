import CoreServices
import Darwin
import Foundation

/// Puts a new icon file in a non-running app bundle and keeps its code signature whole (spec/themes.md, "The icons").
/// Finder's own custom icon (`NSWorkspace.setIcon`) adds a resource fork and Finder info, which `codesign --strict`
/// refuses, so the icon goes into the bundle instead: into a copy beside it on the same disk, which is signed again by
/// the same identity with its identifier, entitlements and requirement kept, checked, and only then swapped in at once.
/// Swapping a running bundle unlinks its executable and breaks TCC audit-token validation, so any bundle with a live
/// process is refused. Anything that fails leaves the app as it was. Slow (a copy and a signature): never on the main
/// thread.
public enum AppIconSwap {
    public enum Outcome: Equatable, Sendable {
        case changed
        /// The bundle already holds this icon.
        case unchanged
        /// macOS does not let this app's bundle be replaced where it is (App Management): trying again changes nothing.
        case notPermitted
        case refused(String)
    }

    /// The identity that signs the copy, and the keychain it is in; "-" with no keychain signs ad hoc.
    public struct Signer: Equatable, Sendable {
        public let identity: String
        public let keychain: String?

        public init(identity: String, keychain: String?) {
            self.identity = identity
            self.keychain = keychain
        }
    }

    public static func replace(app: URL, icns: Data, signer: Signer, isRunning: (URL) -> Bool = bundleIsRunning) -> Outcome {
        let fm = FileManager.default
        guard !isRunning(app) else { return .refused("the app is running") }
        guard let info = NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist")),
              var name = info["CFBundleIconFile"] as? String, !name.contains("/")
        else { return .refused("the app names no icon file") }
        if !name.hasSuffix(".icns") { name += ".icns" }
        let icon = "Contents/Resources/\(name)"
        if (try? Data(contentsOf: app.appendingPathComponent(icon))) == icns { return .unchanged }
        guard whole(app) else { return .refused("its signature is not whole now, so it is left alone") }
        guard let requirement = requirement(app), let before = cdhash(app) else { return .refused("its signature can't be read") }
        // Only the code's own hash: a new signature would be a new app to macOS, which then asks for its permissions again.
        guard !requirement.contains("cdhash") else { return .refused("its signature has no requirement of its own") }
        let folder: URL
        do {
            folder = try fm.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: app, create: true)
        } catch { return .refused("no room beside it: \(error.localizedDescription)") }
        defer { try? fm.removeItem(at: folder) }
        let copy = folder.appendingPathComponent(app.lastPathComponent)
        do {
            try fm.copyItem(at: app, to: copy)
            try icns.write(to: copy.appendingPathComponent(icon), options: .atomic)
        } catch { return .refused("the copy failed: \(error.localizedDescription)") }
        var sign = ["--force", "--preserve-metadata=identifier,entitlements,requirements,flags,runtime", "--sign", signer.identity]
        if let keychain = signer.keychain { sign += ["--keychain", keychain] }
        guard run(sign + [copy.path]).status == 0 else { return .refused("signing the copy failed") }
        guard whole(copy) else { return .refused("the signed copy is not whole") }
        guard self.requirement(copy) == requirement else { return .refused("the copy's requirement is not the app's") }
        // An update that went in meanwhile is newer than the copy: keep it.
        guard cdhash(app) == before else { return .refused("the app changed meanwhile") }
        guard !isRunning(app) else { return .refused("the app is running") }
        guard renamex_np(copy.path, app.path, UInt32(RENAME_SWAP)) == 0 else {
            if errno == EPERM || errno == EACCES { return .notPermitted }
            return .refused("the swap failed: \(String(cString: strerror(errno)))")
        }
        // What came out must be the app that was checked: one an update put in at the last moment goes back in.
        guard cdhash(copy) == before else {
            _ = renamex_np(copy.path, app.path, UInt32(RENAME_SWAP))
            return .refused("the app changed meanwhile")
        }
        // Finder, the Dock and Spotlight look again at a bundle whose date moved.
        try? fm.setAttributes([.modificationDate: Date()], ofItemAtPath: app.path)
        LSRegisterURL(app as CFURL, true)
        return .changed
    }

    /// True when the current process or any live process runs from inside `app` (fails closed if PIDs can't be listed).
    public static func bundleIsRunning(_ app: URL) -> Bool {
        let target = app.resolvingSymlinksInPath().standardizedFileURL.path
        let prefix = target.hasSuffix("/") ? target : target + "/"
        if Bundle.main.bundleURL.resolvingSymlinksInPath().standardizedFileURL.path == target { return true }
        if let exe = Bundle.main.executableURL?.resolvingSymlinksInPath().standardizedFileURL.path,
           exe.hasPrefix(prefix) { return true }
        let estimated = proc_listallpids(nil, 0)
        guard estimated > 0 else { return true }
        var pids = [pid_t](repeating: 0, count: Int(estimated) + 64)
        var count = Int(proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.stride)))
        if count >= pids.count {
            pids = [pid_t](repeating: 0, count: count + 256)
            count = Int(proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.stride)))
        }
        guard count > 0, count < pids.count else { return true }
        var buf = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        for pid in pids.prefix(count) where pid > 0 {
            let len = proc_pidpath(pid, &buf, UInt32(buf.count))
            if len > 0 {
                let path = URL(fileURLWithPath: String(cString: buf)).resolvingSymlinksInPath().standardizedFileURL.path
                if path.hasPrefix(prefix) { return true }
            }
        }
        return false
    }

    /// `codesign --verify --deep --strict`.
    public static func whole(_ app: URL) -> Bool {
        run(["--verify", "--deep", "--strict", app.path]).status == 0
    }

    /// The designated requirement, as `codesign -d -r-` prints it; an implied one (ad hoc) starts with "# ".
    public static func requirement(_ app: URL) -> String? {
        let out = run(["-d", "-r-", app.path])
        guard out.status == 0 else { return nil }
        return out.text.split(separator: "\n").first { $0.hasPrefix("designated =>") || $0.hasPrefix("# designated =>") }.map(String.init)
    }

    static func cdhash(_ app: URL) -> String? {
        let out = run(["-d", "-vvv", app.path])
        guard out.status == 0 else { return nil }
        return out.text.split(separator: "\n").first { $0.hasPrefix("CDHash=") }.map(String.init)
    }

    /// codesign with these arguments: its exit status and everything it printed.
    static func run(_ arguments: [String]) -> (status: Int32, text: String) {
        let p = Process(), pipe = Pipe()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        p.arguments = arguments
        p.standardOutput = pipe
        p.standardError = pipe
        do { try p.run() } catch { return (-1, "") }
        let text = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        p.waitUntilExit()
        return (p.terminationStatus, text)
    }
}
