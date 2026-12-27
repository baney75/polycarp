import CoreGraphics
import Foundation
#if canImport(CPolycarpBlood)
import CPolycarpBlood
import Security
#endif

/// A snapshot belongs to the caller. A rejected batch is decoded again from that same snapshot.
public enum WindowRecords {
    public typealias Visit = (UInt32, Int32?, Bool, CGRect?) -> Void

    /// Commit the collected desktop only on true. A missing system response is not an empty desktop.
    public static func read(_ list: CFArray?, desktop: Bool, visit: Visit) -> Bool {
        guard let list else { return false }
        #if canImport(CPolycarpBlood)
        if native(list, desktop: desktop, visit: visit) { return true }
        #endif
        #if VERIFY_BLOOD_READER
        // Only the standalone comparison executable defines this flag.
        CheckRecords.fallbacks += 1
        #endif
        return compatible(list, desktop: desktop, visit: visit)
    }

    static func compatible(_ list: CFArray, desktop: Bool, visit: Visit) -> Bool {
        func integer(_ w: NSDictionary, _ key: CFString) -> Int64? {
            guard let n = w.object(forKey: key) as? NSNumber, CFGetTypeID(n) == CFNumberGetTypeID() else { return nil }
            return Int64(exactly: n)
        }
        func coordinate(_ bounds: NSDictionary, _ key: String) -> Double? {
            guard let n = bounds[key] as? NSNumber, CFGetTypeID(n) == CFNumberGetTypeID(),
                  n.doubleValue.isFinite else { return nil }
            return n.doubleValue
        }
        var rows = [(UInt32, Int32?, Bool, CGRect?)]()
        rows.reserveCapacity(CFArrayGetCount(list))
        var ids = Set<UInt32>(minimumCapacity: CFArrayGetCount(list))
        for object in list as NSArray {
            guard let w = object as? NSDictionary,
                  let number = integer(w, kCGWindowNumber), let id = UInt32(exactly: number), id > 0,
                  ids.insert(id).inserted, let layer = integer(w, kCGWindowLayer) else { return false }
            if desktop && layer != 0 { rows.append((id, nil, false, nil)); continue }
            guard let owner = integer(w, kCGWindowOwnerPID), let pid = Int32(exactly: owner), pid >= 0,
                  let bounds = w.object(forKey: kCGWindowBounds) as? NSDictionary,
                  let x = coordinate(bounds, "X"), let y = coordinate(bounds, "Y"),
                  let width = coordinate(bounds, "Width"), let height = coordinate(bounds, "Height"),
                  width >= 0, height >= 0 else { return false }
            let frame = CGRect(x: x, y: y, width: width, height: height)
            let shown = w.object(forKey: kCGWindowIsOnscreen)
            if let shown, CFGetTypeID(shown as CFTypeRef) != CFBooleanGetTypeID() { return false }
            rows.append((id, pid, (shown as? Bool) == true, frame))
        }
        for (id, pid, shown, frame) in rows { visit(id, pid, shown, frame) }
        return true
    }

    public static func snapshot(_ info: CFArray?, apps: Set<pid_t>) -> Snapshot {
        var alive = Set<UInt32>(), appWindows = Set<UInt32>(), owners = Set<pid_t>(), offscreen: [UInt32: pid_t] = [:], onScreen: [UInt32: pid_t] = [:]
        var outsiders = Set<pid_t>()
        var bounds: [UInt32: CGRect] = [:]
        let me = getpid()
        let complete = read(info, desktop: true) { id, owner, shown, frame in
            alive.insert(id)
            guard let pid = owner else { return }
            guard apps.contains(pid) else {
                if shown, pid != me { outsiders.insert(pid) }
                return
            }
            appWindows.insert(id)
            owners.insert(pid)
            if let frame { bounds[id] = frame }
            if shown { onScreen[id] = pid } else { offscreen[id] = pid }
        }
        return (alive, appWindows, owners, offscreen, onScreen, outsiders, bounds, complete)
    }

    public typealias Snapshot = (alive: Set<UInt32>, appWindows: Set<UInt32>, owners: Set<pid_t>, offscreen: [UInt32: pid_t],
                          onScreen: [UInt32: pid_t], outsiders: Set<pid_t>, bounds: [UInt32: CGRect], complete: Bool)

    public static func describe<T>(_ list: CFArray?, _ take: (pid_t, Bool, CGRect) -> T) -> [UInt32: T]? {
        var result: [UInt32: T] = [:]
        let complete = read(list, desktop: false) { id, pid, shown, frame in
            if let pid, let frame { result[id] = take(pid, shown, frame) }
        }
        return complete ? result : nil
    }

    #if canImport(CPolycarpBlood)
    struct Library {
        typealias Decode = @convention(c) (UInt64, UnsafePointer<polycarp_Keys>, Bool, UnsafeMutablePointer<polycarp_Row>?, Int) -> Int64
        let decode: Decode
        let trap: @convention(c) () -> Int32

        private static func canonical(_ path: String) -> String? {
            guard let absolute = realpath(path, nil) else { return nil }
            defer { free(absolute) }
            return String(validatingUTF8: absolute)
        }

        // Validate the signed image from this build before dyld can run any initializers.
        private static func verified(_ image: String) -> Bool {
            var code: SecStaticCode?, requirement: SecRequirement?
            let rule = "identifier \"com.baney.polycarp.blood\" and cdhash H\"\(POLYCARP_BLOOD_CDHASH)\""
            guard SecStaticCodeCreateWithPath(URL(fileURLWithPath: image) as CFURL, [], &code) == errSecSuccess, let code,
                  SecRequirementCreateWithString(rule as CFString, [], &requirement) == errSecSuccess, let requirement else { return false }
            return SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSStrictValidate), requirement) == errSecSuccess
        }

        // Keep the handle open for the process lifetime, including Blood's thread exit hooks.
        static let bundled: Library? = {
            guard #available(macOS 15, *), Bundle.main.bundleURL.pathExtension == "app",
                  let root = canonical(Bundle.main.bundleURL.path),
                  let folder = Bundle.main.privateFrameworksURL,
                  let image = canonical(folder.appendingPathComponent("libPolycarpBlood.dylib").path),
                  image == root + "/Contents/Frameworks/libPolycarpBlood.dylib",
                  verified(image),
                  let handle = dlopen(image, RTLD_NOW | RTLD_LOCAL | RTLD_FIRST),
                  let decode = dlsym(handle, "polycarp_windows"),
                  let trap = dlsym(handle, "blood_last_trap_code") else { return nil }
            return Library(decode: unsafeBitCast(decode, to: Decode.self),
                           trap: unsafeBitCast(trap, to: (@convention(c) () -> Int32).self))
        }()
    }

    static func address(_ object: AnyObject) -> UInt64 {
        UInt64(UInt(bitPattern: Unmanaged.passUnretained(object).toOpaque()))
    }

    // Keep the coordinate strings alive as long as the borrowed pointers in keys.
    private static let x = "X" as CFString, y = "Y" as CFString
    private static let width = "Width" as CFString, height = "Height" as CFString
    static let keys = polycarp_Keys(number: address(kCGWindowNumber), pid: address(kCGWindowOwnerPID),
        layer: address(kCGWindowLayer), visible: address(kCGWindowIsOnscreen), bounds: address(kCGWindowBounds),
        x: address(x), y: address(y), width: address(width), height: address(height))

    static func native(_ list: CFArray, desktop: Bool, visit: Visit) -> Bool {
        guard let library = Library.bundled else { return false }
        let n = CFArrayGetCount(list)
        guard n > 0 else { return true }
        return withUnsafeTemporaryAllocation(of: polycarp_Row.self, capacity: n) { rows in
            var names = keys
            let count = withExtendedLifetime(list) {
                library.decode(address(list), &names, desktop, rows.baseAddress, n)
            }
            guard library.trap() == 0, count == n else { return false }
            var ids = Set<UInt32>(minimumCapacity: n)
            for r in rows where !ids.insert(UInt32(r.id)).inserted { return false }
            for r in rows {
                let frame = r.has_bounds == 0 ? nil :
                    CGRect(x: r.frame.x, y: r.frame.y, width: r.frame.width, height: r.frame.height)
                visit(UInt32(r.id), r.pid < 0 ? nil : Int32(r.pid), r.visible == 1, frame)
            }
            return true
        }
    }
    #endif
}
