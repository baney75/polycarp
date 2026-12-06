import XCTest
@testable import BaneySpacesCore

/// A new icon goes into a signed app without breaking its signature (spec/themes.md, "The icons"). The bundles here are
/// temp copies signed ad hoc with a fixed requirement, so no keychain is touched.
final class AppIconSwapTests: XCTestCase {
    private var folder: URL!
    private let adHoc = AppIconSwap.Signer(identity: "-", keychain: nil)

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("icon-swap-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: folder) }

    /// A small app, signed like Polycarp.app is: an identifier and a requirement that does not change when it is signed again.
    private func signedApp() throws -> URL {
        let fm = FileManager.default, app = folder.appendingPathComponent("Test.app")
        for d in ["Contents/MacOS", "Contents/Resources"] {
            try fm.createDirectory(at: app.appendingPathComponent(d), withIntermediateDirectories: true)
        }
        try fm.copyItem(atPath: "/usr/bin/true", toPath: app.appendingPathComponent("Contents/MacOS/Test").path)
        let info: NSDictionary = ["CFBundleExecutable": "Test", "CFBundleIdentifier": "com.baney.polycarp.icon-test",
                                  "CFBundleIconFile": "Test", "CFBundlePackageType": "APPL"]
        try info.write(to: app.appendingPathComponent("Contents/Info.plist"))
        try Data("old icon".utf8).write(to: app.appendingPathComponent("Contents/Resources/Test.icns"))
        let signed = AppIconSwap.run(["--force", "--sign", "-", "--identifier", "com.baney.polycarp.icon-test",
                                      "-r=designated => identifier \"com.baney.polycarp.icon-test\"", app.path])
        XCTAssertEqual(signed.status, 0, signed.text)
        XCTAssertTrue(AppIconSwap.whole(app))
        return app
    }

    func testTheIconGoesInAndTheSignatureStaysWholeWithTheSameRequirement() throws {
        let app = try signedApp()
        let requirement = try XCTUnwrap(AppIconSwap.requirement(app))
        let icns = try XCTUnwrap(ThemeIcon.icns(ThemeIcon.brand))
        XCTAssertEqual(AppIconSwap.replace(app: app, icns: icns, signer: adHoc), .changed)
        XCTAssertEqual(try Data(contentsOf: app.appendingPathComponent("Contents/Resources/Test.icns")), icns)
        let strict = AppIconSwap.run(["--verify", "--deep", "--strict", app.path])
        XCTAssertEqual(strict.status, 0, strict.text)
        XCTAssertEqual(AppIconSwap.requirement(app), requirement)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), ["Test.app"], "nothing left beside it")
        // The same icon again changes nothing.
        XCTAssertEqual(AppIconSwap.replace(app: app, icns: icns, signer: adHoc), .unchanged)
    }

    func testASigningThatFailsLeavesTheAppAsItWas() throws {
        let app = try signedApp()
        let before = AppIconSwap.cdhash(app)
        let outcome = AppIconSwap.replace(app: app, icns: Data("new".utf8), signer: .init(identity: "No Such Identity", keychain: nil))
        XCTAssertEqual(outcome, .refused("signing the copy failed"))
        XCTAssertEqual(try Data(contentsOf: app.appendingPathComponent("Contents/Resources/Test.icns")), Data("old icon".utf8))
        XCTAssertEqual(AppIconSwap.cdhash(app), before)
        XCTAssertTrue(AppIconSwap.whole(app))
    }

    func testAnAppWhoseSignatureIsBrokenIsLeftAlone() throws {
        let app = try signedApp()
        try Data("changed after signing".utf8).write(to: app.appendingPathComponent("Contents/Resources/Other.txt"))
        XCTAssertEqual(AppIconSwap.replace(app: app, icns: Data("new".utf8), signer: adHoc),
                       .refused("its signature is not whole now, so it is left alone"))
        XCTAssertEqual(try Data(contentsOf: app.appendingPathComponent("Contents/Resources/Test.icns")), Data("old icon".utf8))
    }

    func testAPlainAdHocSignatureIsLeftAloneBecauseItsRequirementWouldChange() throws {
        let app = try signedApp()
        // Signed again with no requirement of its own: the requirement is then the code's hash.
        XCTAssertEqual(AppIconSwap.run(["--force", "--sign", "-", "--identifier", "com.baney.polycarp.icon-test", app.path]).status, 0)
        XCTAssertEqual(AppIconSwap.replace(app: app, icns: Data("new".utf8), signer: adHoc),
                       .refused("its signature has no requirement of its own"))
        XCTAssertEqual(try Data(contentsOf: app.appendingPathComponent("Contents/Resources/Test.icns")), Data("old icon".utf8))
    }

    func testARunningAppBundleIsNeverReplaced() throws {
        let fm = FileManager.default, app = folder.appendingPathComponent("Running.app")
        for d in ["Contents/MacOS", "Contents/Resources"] {
            try fm.createDirectory(at: app.appendingPathComponent(d), withIntermediateDirectories: true)
        }
        let exec = app.appendingPathComponent("Contents/MacOS/Running")
        // Compile a native host-arch helper (copying /bin/sleep carries arm64e/x86_64 slices that can fail or stall under
        // ad-hoc re-signing on CI runners) and signal readiness on stdout before calling replace.
        let cc = Process(), src = Pipe()
        cc.executableURL = URL(fileURLWithPath: "/usr/bin/clang")
        cc.arguments = ["-x", "c", "-", "-o", exec.path]
        cc.standardInput = src
        try cc.run()
        src.fileHandleForWriting.write(Data("#include <unistd.h>\nint main(void){char c='1';(void)write(1,&c,1);for(;;)pause();}\n".utf8))
        src.fileHandleForWriting.closeFile()
        cc.waitUntilExit()
        XCTAssertEqual(cc.terminationStatus, 0, "clang failed to build test helper")
        let info: NSDictionary = ["CFBundleExecutable": "Running", "CFBundleIdentifier": "com.baney.polycarp.icon-running-test",
                                  "CFBundleIconFile": "Running", "CFBundlePackageType": "APPL"]
        try info.write(to: app.appendingPathComponent("Contents/Info.plist"))
        let oldIcon = Data("old icon".utf8)
        try oldIcon.write(to: app.appendingPathComponent("Contents/Resources/Running.icns"))
        let signed = AppIconSwap.run(["--force", "--sign", "-", "--identifier", "com.baney.polycarp.icon-running-test",
                                      "-r=designated => identifier \"com.baney.polycarp.icon-running-test\"", app.path])
        XCTAssertEqual(signed.status, 0, signed.text)
        let before = AppIconSwap.cdhash(app)
        let icns = try XCTUnwrap(ThemeIcon.icns(ThemeIcon.brand))

        let running = Process(), ready = Pipe()
        running.executableURL = exec
        running.standardOutput = ready
        try running.run()
        defer {
            if running.isRunning {
                running.terminate()
                running.waitUntilExit()
            }
        }
        let byte = ready.fileHandleForReading.readData(ofLength: 1)
        XCTAssertEqual(byte, Data("1".utf8), "helper exited early (running=\(running.isRunning))")
        XCTAssertTrue(running.isRunning)

        XCTAssertEqual(AppIconSwap.replace(app: app, icns: icns, signer: adHoc), .refused("the app is running"))
        XCTAssertEqual(try Data(contentsOf: app.appendingPathComponent("Contents/Resources/Running.icns")), oldIcon)
        XCTAssertEqual(AppIconSwap.cdhash(app), before)

        running.terminate()
        running.waitUntilExit()
        XCTAssertEqual(AppIconSwap.replace(app: app, icns: icns, signer: adHoc), .changed)
    }

    func testBundleIsRunningSeesOlderRunningAppsOutsideFirstQuarterOfPidList() {
        // loginwindow starts at boot and sits near the tail of XNU's allproc list.
        let loginwindow = URL(fileURLWithPath: "/System/Library/CoreServices/loginwindow.app")
        XCTAssertTrue(AppIconSwap.bundleIsRunning(loginwindow))
    }

    func testAppLaunchingDuringCopyAndSignIsStillRefusedBeforeSwap() throws {
        let app = try signedApp()
        let before = AppIconSwap.cdhash(app)
        let icns = try XCTUnwrap(ThemeIcon.icns(ThemeIcon.brand))
        var checks = 0
        let outcome = AppIconSwap.replace(app: app, icns: icns, signer: adHoc, isRunning: { _ in
            checks += 1
            return checks > 1
        })
        XCTAssertEqual(checks, 2)
        XCTAssertEqual(outcome, .refused("the app is running"))
        XCTAssertEqual(try Data(contentsOf: app.appendingPathComponent("Contents/Resources/Test.icns")), Data("old icon".utf8))
        XCTAssertEqual(AppIconSwap.cdhash(app), before)
    }

    func testAppIconKeeperNeverReplacesTheRunningAppBundle() throws {
        let code = try SourceText.code("Sources/BaneySpaces/AppIconKeeper.swift")
        XCTAssertFalse(code.contains("AppIconSwap.replace"), "replacing the running bundle unlinks its executable and breaks TCC event taps")
        XCTAssertTrue(code.contains("applicationIconImage"), "Dock icon still updates live")
    }
}
