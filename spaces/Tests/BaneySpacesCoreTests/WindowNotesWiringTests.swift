import XCTest

/// spec/tiling-speed.md R-TS6, cases 21 and 22: an app's own note that a window opened or closed starts a scan of that
/// app at once, and tiling hears of it. No pure test can stand in for an app's notes, so this reads the wiring; the
/// probe (`scripts/tile-probe.swift`) times it live.
final class WindowNotesWiringTests: XCTestCase {
    func testAppRegistrationCannotWaitOnTheMainLoopOrAttachAfterRemoval() throws {
        let source = try SourceText.code("Sources/BaneySpaces/FocusWatcher.swift")
        let retry = try XCTUnwrap(SourceText.block(after: "func retry()", in: source))
        let worker = try XCTUnwrap(SourceText.block(after: "Spaces.axQueue.async", in: retry))
        let main = try XCTUnwrap(SourceText.block(after: "DispatchQueue.main.async", in: worker))
        XCTAssertTrue(worker.contains("let observer = register(pid)"))
        XCTAssertFalse(main.contains("register(pid)") || main.contains("AXObserverAddNotification"))
        XCTAssertFalse(retry.contains(".wait(") || retry.contains(".sync {"))
        XCTAssertLessThan(try XCTUnwrap(main.range(of: "guard pending[pid] == ticket")).lowerBound,
                          try XCTUnwrap(main.range(of: "CFRunLoopAddSource")).lowerBound)
        XCTAssertTrue(main.contains("watchWindows(latest)"))
        XCTAssertTrue(source.contains("pending = pending.filter { pids.contains($0.key) }"))
        XCTAssertTrue(try XCTUnwrap(SourceText.block(after: "func removeAll()", in: source)).contains("pending = [:]"))
    }

    func testTheWatcherAsksForTheWindowNotes() throws {
        let code = try SourceText.code("Sources/BaneySpaces/FocusWatcher.swift")
        for note in ["kAXWindowCreatedNotification", "kAXMainWindowChangedNotification", "kAXUIElementDestroyedNotification",
                     "kAXWindowMiniaturizedNotification", "kAXWindowDeminiaturizedNotification"] {
            XCTAssertTrue(code.contains(note), note)
        }
        XCTAssertTrue(code.contains("Spaces.axQueue.async"), "each window's notes are asked for off the main thread")
    }

    func testANoteScansItsAppAtOnceAndReachesTiling() throws {
        let code = try SourceText.code("Sources/BaneySpaces/Spaces.swift")
        let start = try XCTUnwrap(code.range(of: "private func windowNote(")).lowerBound
        let end = try XCTUnwrap(code.range(of: "private func focusMovedWithin(", range: start..<code.endIndex)).lowerBound
        let body = String(code[start..<end])
        XCTAssertTrue(body.contains("refresh(full: false, asking: [pid], then: nil)"))
        XCTAssertTrue(body.contains("onWindowNote(TileCauses.Cause(.new"))
        XCTAssertTrue(body.contains("onWindowNote(TileCauses.Cause(.close"))
        let filter = try XCTUnwrap(body.range(of: "if modal == true || (subrole != nil && subrole != kAXStandardWindowSubrole as String)"))
        let cause = try XCTUnwrap(body.range(of: "onWindowNote(TileCauses.Cause(.new"))
        XCTAssertLessThan(filter.lowerBound, cause.lowerBound, "created notes must filter modal/non-standard windows before emitting .new")
        XCTAssertTrue(body.contains("Spaces.axQueue.async") && body.contains("WindowMoves.bounds(of: [id])?[id]") && body.contains("self.onSettled()"),
                      "created notes inspect attributes off-main and fast-path resolved windows to tiling")
        XCTAssertTrue(body.contains("onChange?()"), "a window the window server dropped reaches tiling without a scan")
        XCTAssertTrue(code.contains("watcher.watchWindows("), "every scanned window is watched")
        XCTAssertTrue(try SourceText.code("Sources/BaneySpaces/AppDelegate.swift").contains("spaces.onWindowNote = { [weak self] cause in self?.tiling.cause(cause) }"))
    }

    func testNewWindowsReachTilingBeforeTheWorkspaceRedraw() throws {
        let code = try SourceText.code("Sources/BaneySpaces/Spaces.swift")
        let note = try XCTUnwrap(SourceText.block(after: "private func windowNote(", in: code))
        let resolved = try XCTUnwrap(SourceText.block(after: "if displayResolved", in: note))
        let saved = try XCTUnwrap(resolved.range(of: "self.persist()"))
        let tile = try XCTUnwrap(resolved.range(of: "self.onSettled()"))
        let redraw = try XCTUnwrap(resolved.range(of: "self.onChange?()"))
        XCTAssertLessThan(saved.lowerBound, tile.lowerBound)
        XCTAssertLessThan(tile.lowerBound, redraw.lowerBound)
    }

    func testAScanTilesEvenWithoutAChangeButNeverMidSwitch() throws {
        let code = try SourceText.code("Sources/BaneySpaces/Spaces.swift")
        let scan = try XCTUnwrap(SourceText.block(after: "private func scanLanded(", in: code))
        let lastWaiter = try XCTUnwrap(scan.range(of: "for run in waiters", options: .backwards))
        let tail = scan[lastWaiter.upperBound...].filter { !$0.isWhitespace }
        XCTAssertTrue(tail.contains("startScan()guard!switchingelse{return}"))
        XCTAssertTrue(tail.contains("letchanged=model!=before||details!=titles"))
        XCTAssertTrue(tail.hasSuffix("ifchanged{persist()}onSettled()ifchanged{onChange?()}}"),
                      "An unchanged scan still looks. Only changed scans persist and redraw.")
    }
}
