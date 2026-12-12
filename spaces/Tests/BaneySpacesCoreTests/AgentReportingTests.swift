import XCTest
@testable import BaneySpacesCore

final class AgentReportingTests: XCTestCase {
    func testAgentsPaneUsesSessionEvidence() throws {
        let view = try SourceText.code("Sources/BaneySpaces/Setup.swift")
        let app = try SourceText.code("Sources/BaneySpaces/AppDelegate.swift")
        XCTAssertFalse(view.contains("Claude Code and Grok report to Polycarp"))
        XCTAssertTrue(view.contains("model.reportingAgents"))
        let refresh = try XCTUnwrap(SourceText.block(after: "private func reloadReports()", in: view))
        XCTAssertTrue(refresh.contains(#"put(\.reportingAgents, recentReports())"#))
        XCTAssertTrue(refresh.contains(#"if showHookSetup { put(\.hooks, hooksInstalled()) }"#))
        XCTAssertTrue(view.contains("if tab == .agents { reloadReports() }"))
        XCTAssertTrue(app.contains("engine.sessions.reportingAgents("))
    }

    func testDelayedOrFutureUpdateCannotHideAnOpenSession() {
        var sessions = AgentSessions()
        func send(_ at: Double, _ state: AgentEvent.State = .working) {
            sessions.apply(AgentEvent(agent: "codex", session: "one", cwd: "", tty: "", state: state, at: at),
                           receivedAt: 5000)
        }
        send(4995)
        send(4000)
        XCTAssertEqual(sessions.reportingAgents(now: 5000), ["Codex"])
        send(6000)
        XCTAssertEqual(sessions.reportingAgents(now: 5000), ["Codex"])
        XCTAssertEqual(sessions.reportingAgents(now: 6000), [])
        send(5000, .end)
        send(4000)
        XCTAssertEqual(sessions.reportingAgents(now: 5000), [])
    }

    func testReportsExpireAndEndWithoutChangingConfiguration() {
        var sessions = AgentSessions()
        let now = 5000.0
        XCTAssertEqual(sessions.reportingAgents(now: now), [])
        func report(_ name: String, _ id: String, _ age: Double = 0, _ state: AgentEvent.State = .idle) {
            sessions.apply(AgentEvent(agent: name, session: id, cwd: "", tty: "", state: state, at: now - age))
        }
        report("notify", "shell")
        report("grok", "stale", AgentSessions.stale)
        report("gemini", "future", -1)
        XCTAssertEqual(sessions.reportingAgents(now: now), [])
        report("gemini", "future", 0, .end)
        report("codex", "one", 5, .working)
        report("codex", "two", 1, .waiting)
        report("local-studio", "three")
        XCTAssertEqual(sessions.reportingAgents(now: now), ["Codex", "Local Studio"])
        report("codex", "two", 0, .end)
        XCTAssertEqual(sessions.reportingAgents(now: now + AgentSessions.stale - 5), ["Local Studio"])
        report("local-studio", "three", 0, .end)
        XCTAssertEqual(sessions.reportingAgents(now: now), ["Codex"])
        report("private/file\nname", "four")
        XCTAssertEqual(sessions.reportingAgents(now: now), ["Codex", "Other agent"])
    }
}
