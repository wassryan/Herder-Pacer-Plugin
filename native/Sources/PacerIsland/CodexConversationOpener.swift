import Foundation
import PacerCore
import PacerMacSupport

enum CodexConversationOpener {
    /// Herdr 本地 CLI 可能仍标记为官方客户端，需在两种本地跳转路径中优先检查。
    @MainActor static func openInHerdr(_ activity: SessionActivity, home: URL,
        lookup: @escaping @Sendable (String, URL) throws -> HerdrAgent? = { try HerdrAppClient.localCodexAgent(session: $0, home: $1) },
        open: @MainActor (HerdrAgent) async -> ActivityOpenOutcome = { await HerdrConversationOpener.openAgent($0) }) async throws -> ActivityOpenOutcome? {
        guard activity.provider == .codex, activity.sourceHostID == nil, !activity.isIgnoredCodexSession,
              let session = activity.threadID, UUID(uuidString: session) != nil else { return nil }
        let operation = Task.detached(priority: .userInitiated) { try lookup(session, home) }
        let agent = try await withTaskCancellationHandler(operation: { try await operation.value }, onCancel: { operation.cancel() })
        try Task.checkCancellation()
        guard let agent else { return nil }
        return await open(agent)
    }

    /// Only the caller handling an explicit card click invokes this path.
    /// An unknown third-party host never falls back to a codex:// URL.
    @MainActor static func open(_ activity: SessionActivity, home: URL, recordedHost: HostApplication?,
        herdrLookup: @escaping @Sendable (String, URL) throws -> HerdrAgent? = {
            try HerdrAppClient.localCodexAgent(session: $0, home: $1)
        }, openHerdr: @MainActor (HerdrAgent) async -> ActivityOpenOutcome = { await HerdrConversationOpener.openAgent($0) }) async -> ActivityOpenOutcome {
        guard activity.provider == .codex, activity.sourceHostID == nil, activity.launchedByEmbeddingApp,
              let session = activity.threadID, UUID(uuidString: session) != nil else { return .failed(L10n.text("activity.open_failed")) }
        var lookupFailed = false
        do {
            // 已找到 Herdr 终端后，失败也不回退到可能过期的缓存宿主。
            if let result = try await openInHerdr(activity, home: home, lookup: herdrLookup, open: openHerdr) { return result }
        } catch { lookupFailed = true }
        guard !Task.isCancelled else { return .failed(L10n.text("activity.open_failed")) }
        let current = await Task.detached(priority: .userInitiated) {
            HostApplication.resolve(sessions: [session], provider: .codex, home: home)[session]
        }.value
        if lookupFailed, current == nil { return .failed(L10n.text("activity.open_failed")) }
        guard let host = current ?? recordedHost else { return .failed(L10n.text("activity.codex_host_missing")) }
        return await HostApplication.activate(host, provider: .codex)
    }
}
