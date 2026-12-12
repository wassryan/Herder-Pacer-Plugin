import Foundation
import PacerCore
import PacerMacSupport
import XCTest
@testable import PacerIsland

@MainActor
final class HerdrLocalCodexOpeningTests: XCTestCase {
    func testOfficialLocalCliAlsoUsesHerdrBeforeDesktopNavigation() async throws {
        var activity = waitingTask()
        activity.setCodexOrigin(.init(embedded: false, ignored: false))
        let agent = localAgent()
        var opened = false
        let result = try await CodexConversationOpener.openInHerdr(activity, home: URL(fileURLWithPath: "/synthetic"),
            lookup: { _, _ in agent }, open: { value in opened = value == agent; return .openedConversation })
        XCTAssertEqual(result, .openedConversation)
        XCTAssertTrue(opened)
    }

    func testWaitingLocalCodexOpensItsHerdrTerminalInsteadOfTheCachedHost() async {
        let activity = waitingTask()
        let agent = localAgent()
        let stale = HostApplication(bundleIdentifier: "test.stale", bundleURL: URL(fileURLWithPath: "/synthetic/Stale.app"), name: "Stale")
        var opened: String?
        let result = await CodexConversationOpener.open(activity, home: URL(fileURLWithPath: "/synthetic"), recordedHost: stale,
            herdrLookup: { _, _ in agent }, openHerdr: { value in opened = value.terminal; return .openedConversation })
        XCTAssertEqual(result, .openedConversation)
        XCTAssertEqual(opened, agent.terminal)
        XCTAssertEqual(activity.phase, .waitingForInput)
    }

    func testMatchedHerdrFocusFailureDoesNotLaunchTheCachedHost() async {
        let agent = localAgent()
        let stale = HostApplication(bundleIdentifier: "test.stale", bundleURL: URL(fileURLWithPath: "/synthetic/Stale.app"), name: "Stale")
        let result = await CodexConversationOpener.open(waitingTask(), home: URL(fileURLWithPath: "/synthetic"), recordedHost: stale,
            herdrLookup: { _, _ in agent }, openHerdr: { _ in .failed("Synthetic focus failure") })
        XCTAssertEqual(result, .failed("Synthetic focus failure"))
    }

    func testUnverifiedHerdrLookupDoesNotUseAStaleHost() async {
        let stale = HostApplication(bundleIdentifier: "test.stale", bundleURL: URL(fileURLWithPath: "/synthetic/Stale.app"), name: "Stale")
        let result = await CodexConversationOpener.open(waitingTask(), home: URL(fileURLWithPath: "/synthetic"), recordedHost: stale,
            herdrLookup: { _, _ in throw HerdrAppError.focusFailed }, openHerdr: { _ in XCTFail("No proven terminal"); return .openedConversation })
        XCTAssertEqual(result, .failed(L10n.text("activity.open_failed")))
    }

    private func waitingTask() -> SessionActivity {
        var value = SessionActivity(id: "019a0000-0000-7000-8000-0000000000c1")
        value.setCodexOrigin(.init(embedded: true, ignored: false))
        value.applyObservedTurn(.waiting(.approval), id: "synthetic-turn", started: Date(), at: Date(), live: true)
        return value
    }

    private func localAgent() -> HerdrAgent {
        .init(id: "local", terminal: "t1", app: "codex", name: "Synthetic", machine: nil,
            space: "Space", tab: "1", status: .blocked)
    }
}
