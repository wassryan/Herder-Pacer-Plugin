import Foundation
import PacerCore
import PacerMacSupport
import XCTest

final class HerdrLocalCodexRouteTests: XCTestCase {
    private let rollout = URL(fileURLWithPath: "/synthetic/rollout-session.jsonl")
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    func testSameNamesAndDirectoriesStillRouteByTheSessionWriterInItsOwnTerminal() throws {
        let first = agent("first"), second = agent("second"), remote = agent("remote", machine: "host")
        let result = try HerdrLocalCodexRoute.agent(rollout: rollout, agents: [first, second, remote],
            terminalPIDs: [first.terminal: 100, second.terminal: 200, remote.terminal: 300], processes: [110, 210, 310],
            currentProcess: 999, files: { $0 == 210 || $0 == 310 ? [self.rollout] : [] },
            started: { _ in self.start }, parent: { [110: 100, 210: 200, 310: 300][$0] })
        XCTAssertEqual(result, second)
        XCTAssertEqual(result?.status, .blocked)
    }

    func testExitedReusedAndUnrelatedProcessesDoNotCreateARoute() throws {
        let value = agent("local")
        for condition in ["reused-writer", "reused-terminal", "cycle", "unrelated", "no-writer"] {
            var inspected = false
            let result = try HerdrLocalCodexRoute.agent(rollout: rollout, agents: [value],
                terminalPIDs: [value.terminal: 100], processes: [110], currentProcess: 999,
                files: { _ in inspected = true; return condition == "no-writer" ? [] : [self.rollout] },
                started: { pid in
                    if inspected && ((condition == "reused-writer" && pid == 110) || (condition == "reused-terminal" && pid == 100)) {
                        return self.start.addingTimeInterval(1)
                    }
                    return self.start
                }, parent: { pid in condition == "cycle" ? pid : condition == "unrelated" ? nil : 100 })
            XCTAssertNil(result)
        }
    }

    func testAmbiguousSessionWritersNeverChooseAnArbitraryTerminal() {
        let first = agent("first"), second = agent("second")
        XCTAssertThrowsError(try HerdrLocalCodexRoute.agent(rollout: rollout, agents: [first, second],
            terminalPIDs: [first.terminal: 100, second.terminal: 200], processes: [110, 210], currentProcess: 999,
            files: { _ in [self.rollout] }, started: { _ in self.start }, parent: { [110: 100, 210: 200][$0] })) {
            XCTAssertEqual($0 as? HerdrAppError, .focusFailed)
        }
    }

    private func agent(_ id: String, machine: String? = nil) -> HerdrAgent {
        .init(id: id, terminal: id + "/t1", app: "codex", name: "Same title", machine: machine,
            space: "Same workspace", tab: "1", status: .blocked)
    }
}
