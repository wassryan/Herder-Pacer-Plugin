import Foundation
import PacerCore
import PacerMacSupport

@MainActor
final class ClaudeHookSetup {
    struct Result {
        let setup: ClaudeHookInstaller.EnsureResult
        let conflict: ClaudeTelemetryConflict
    }

    // 安装和卸载都写同一份配置。按用户切换模块的顺序排队，避免旧安装覆盖卸载。
    private var pending: Task<Void, Never>?

    func uninstall(home: URL) -> Task<Void, Never> {
        let removal = Task.detached(priority: .utility) { [pending] in
            await pending?.value
            try? ClaudeHookInstaller.uninstall(home: home)
        }
        pending = removal
        return removal
    }

    private func install(home: URL) async -> ClaudeHookInstaller.EnsureResult {
        let setup = Task.detached(priority: .utility) { [pending] in
            await pending?.value
            return ClaudeHookInstaller.ensureInstalled(home: home)
        }
        pending = Task { _ = await setup.value }
        return await setup.value
    }

    func ensure(home: URL, isCurrent: () -> Bool, applySwitches: (Bool) -> Bool) async -> Result? {
        guard isCurrent() else { return nil }
        _ = applySwitches(false)
        var setup = await install(home: home)
        guard isCurrent() else { return nil }
        // 首次安装会创建开关目录。只有实际写入新开关时才需要重新核对配置。
        if (setup == .current || setup == .installed) && applySwitches(true) {
            let updated = await install(home: home)
            guard isCurrent() else { return nil }
            if updated != .current { setup = updated }
        }
        var conflict = ClaudeTelemetryConflict.none
        if setup == .current || setup == .installed {
            conflict = await Task.detached(priority: .utility) { ClaudeHookInstaller.details(home: home).telemetryConflictReason }.value
            guard isCurrent() else { return nil }
        }
        return Result(setup: setup, conflict: conflict)
    }
}
