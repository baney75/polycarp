import XCTest
@testable import BaneySpacesCore

final class AgentReportingTests: XCTestCase {
    func testAgentsPaneUsesSessionEvidence() throws {
        let view = try SourceText.code("Sources/BaneySpaces/Setup.swift")
        let app = try SourceText.code("Sources/BaneySpaces/AppDelegate.swift")
        XCTAssertFalse(view.contains("Claude Code and Grok report to Polycarp"))
        XCTAssertTrue(view.contains("model.reportingAgents"))
        XCTAssertTrue(app.contains("engine.sessions.reportingAgents("))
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
