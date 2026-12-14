import Foundation
import PacerCore
import PacerMacSupport
import XCTest
@testable import PacerIsland

@MainActor
final class ClaudeHookSetupTests: XCTestCase {
    func testDisableDuringInstallationLeavesHooksRemovedAndSuppressesOldResult() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let hooks = ClaudeHookSetup()
        var removal: Task<Void, Never>?
        var switches: [Bool] = []
        let stale = await hooks.ensure(home: home, isCurrent: { removal == nil }, applySwitches: { confirmed in
            switches.append(confirmed)
            // 在安装第一次让出主线程时禁用模块，避免通过固定延时猜测文件写入时机。
            removal = Task { @MainActor in await hooks.uninstall(home: home).value }
            return false
        })
        XCTAssertNil(stale)
        XCTAssertEqual(switches, [false])
        let pending = try XCTUnwrap(removal)
        await pending.value
        XCTAssertFalse(ClaudeHookInstaller.status(home: home))

        let enabled = await hooks.ensure(home: home, isCurrent: { true }, applySwitches: { _ in false })
        XCTAssertEqual(enabled?.setup, .installed)
        XCTAssertTrue(ClaudeHookInstaller.status(home: home))
    }
}
