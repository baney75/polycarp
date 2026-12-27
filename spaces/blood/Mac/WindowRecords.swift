import CoreGraphics
import Foundation
#if canImport(CPolycarpBlood)
import CPolycarpBlood
#endif

/// A snapshot belongs to the caller. A rejected batch is decoded again from that same snapshot.
public enum WindowRecords {
    public typealias Visit = (UInt32, Int32?, Bool, CGRect?) -> Void

    /// Commit the collected desktop only on true. A missing system response is not an empty desktop.
    @discardableResult
    public static func read(_ list: CFArray?, desktop: Bool, visit: Visit) -> Bool {
        guard let list else { return false }
        #if canImport(CPolycarpBlood)
        if native(list, desktop: desktop, visit: visit) { return true }
        #endif
        return compatible(list, desktop: desktop, visit: visit)
    }

    @discardableResult
    static func compatible(_ list: CFArray, desktop: Bool, visit: Visit) -> Bool {
        var complete = true
        for object in list as NSArray {
            guard let w = object as? NSDictionary,
                  let number = w.object(forKey: kCGWindowNumber) as? NSNumber,
                  let id = UInt32(exactly: number), id > 0 else { complete = false; continue }
            if desktop {
                guard let layer = w.object(forKey: kCGWindowLayer) as? NSNumber else { complete = false; continue }
                if layer.intValue != 0 { visit(id, nil, false, nil); continue }
            }
            let pid = (w.object(forKey: kCGWindowOwnerPID) as? NSNumber).flatMap(Int32.init(exactly:))
            if desktop, (pid ?? -1) < 0 { complete = false; continue }
            let shown = (w.object(forKey: kCGWindowIsOnscreen) as? NSNumber)?.boolValue == true
            let frame = (w.object(forKey: kCGWindowBounds) as? NSDictionary).flatMap { CGRect(dictionaryRepresentation: $0) }
            visit(id, pid, shown, frame)
        }
        return complete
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

        // Keep the handle open for the process lifetime, including Blood's thread exit hooks.
        static let bundled: Library? = {
            guard #available(macOS 15, *), Bundle.main.bundleURL.pathExtension == "app",
                  let root = canonical(Bundle.main.bundleURL.path),
                  let folder = Bundle.main.privateFrameworksURL,
                  let image = canonical(folder.appendingPathComponent("libPolycarpBlood.dylib").path),
                  image == root + "/Contents/Frameworks/libPolycarpBlood.dylib",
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

    // The five CFStrings are constants owned by CoreGraphics for the life of the process.
    static let keys = polycarp_Keys(number: address(kCGWindowNumber), pid: address(kCGWindowOwnerPID),
        layer: address(kCGWindowLayer), visible: address(kCGWindowIsOnscreen), bounds: address(kCGWindowBounds))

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
