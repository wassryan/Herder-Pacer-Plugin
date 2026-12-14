import Foundation
import PacerCore
import PacerMacSupport

@MainActor
struct ClaudeQuotaReadDependencies {
    var passive: @MainActor (ClaudeQuotaClient) async -> QuotaSnapshot? = { await $0.readStatusLineOnly() }
    var webSession: @MainActor () async -> ClaudeWebSession? = { await ClaudeWebSessionStore.session() }
    var compatibility: @MainActor (ClaudeQuotaClient) async throws -> QuotaSnapshot = { try await $0.readQuota() }
    var web: @MainActor (ClaudeWebQuotaClient) async throws -> QuotaSnapshot = { try await $0.readQuota() }
    var organizations: @MainActor (ClaudeWebQuotaClient) async -> [ClaudeWebOrganization] = { await $0.organizations() }
}

extension IslandModel {
    func canRefreshQuota(_ provider: AgentProvider, lastAttempt: Date?, failures: Int, force: Bool) -> Bool {
        guard lifecycle.acceptsObservedWork, isModuleEnabled(provider), !demo,
              ownedWork.task(.init(.quota, provider: provider)) == nil else { return false }
        return ProviderQuotaRefreshPolicy.isDue(lastAttempt: lastAttempt, expanded: visiblyExpanded,
            failures: failures, now: Date(), force: force)
    }
}

/// 连接可跨多次刷新复用。重连时即使目录没变，也要拒绝旧连接的回调。
@MainActor
final class MacQuotaQueries {
    private let historyStore: QuotaHistoryStore
    private let claudeHistoryStore: QuotaHistoryStore
    private let reads: ClaudeQuotaReadDependencies
    private var codexQuotaCoordinator: CodexQuotaCoordinator?
    private var codexQuotaState: CodexQuotaState?
    private var codexQuotaOwnerID = UUID()
    private var codexQuotaStarting = false
    private var claudeQuotaCoordinator: ClaudeQuotaCoordinator?
    private var claudeQuotaState: ClaudeQuotaState?
    private var claudeQuotaOwnerID = UUID()
    private var claudeQuotaStarting = false

    var lastCodexAttempt: Date? { codexQuotaState?.lastAttempt }

    init(directory: URL, reads: ClaudeQuotaReadDependencies) {
        historyStore = QuotaHistoryStore(directory: directory)
        claudeHistoryStore = QuotaHistoryStore(directory: directory.appendingPathComponent("Claude", isDirectory: true))
        self.reads = reads
    }

    private func makeCodexServices() -> CodexQuotaServices {
        return CodexQuotaServices(makeClient: { home, custom in
            let report = await Task.detached(priority: .utility) { CodexExecutableResolver.discover(customPath: custom) }.value
            try Task.checkCancellation()
            guard let selected = report.selected else {
                throw CodexClientError.executableNotFound(report.issue ?? L10n.text("cli.missing_short"))
            }
            return MacCodexQuotaConnection(client: CodexClient(executable: selected.url, home: home), selection: selected)
        }, history: historyStore)
    }

    func refreshCodex(in model: IslandModel, force: Bool) -> Bool {
        guard model.canRefreshQuota(.codex, lastAttempt: codexQuotaState?.lastAttempt,
                    failures: codexQuotaState?.failureCount ?? 0, force: force) else { return false }
        let owner = codexQuotaOwnerID
        if codexQuotaCoordinator == nil {
            codexQuotaCoordinator = CodexQuotaCoordinator(services: makeCodexServices(), seed: codexQuotaState) { [weak self, weak model] state in
                await self?.receiveCodex(state, owner: owner, model: model)
            }
        }
        guard let coordinator = codexQuotaCoordinator else { return false }
        let home = model.home, customPath = model.defaults.string(forKey: "codexExecutable") ?? ""
        codexQuotaStarting = true
        model.launchOwnedWork(.init(.quota, provider: .codex)) { [weak model, self] ticket in
            guard let model, model.lifecycle.owns(ticket) else { return }
            await coordinator.configure(home: home, customPath: customPath, enabled: true, context: ticket.version)
            guard model.lifecycle.owns(ticket) else { return }
            await coordinator.refreshIfDue(expanded: model.visiblyExpanded, force: force)
            guard model.lifecycle.owns(ticket) else { return }
            codexQuotaStarting = false
            receiveCodex(await coordinator.currentState(), owner: owner, model: model)
            await coordinator.waitForRefresh()
        }
        return true
    }

    private func receiveCodex(_ state: CodexQuotaState, owner: UUID, model: IslandModel?) {
        guard let model, owner == codexQuotaOwnerID, state.context == model.lifecycle.version(.codex),
              model.lifecycle.acceptsObservedWork, model.isModuleEnabled(.codex) else { return }
        let successful = state.successCount > (codexQuotaState?.successCount ?? 0)
        codexQuotaState = state
        model.publishCodexQuota(state, refreshing: state.refreshing || codexQuotaStarting, successful: successful)
    }

    func detachCodex(preservingCadence: Bool) -> CodexQuotaCoordinator? {
        let previous = codexQuotaCoordinator
        previous?.invalidateSource()
        codexQuotaCoordinator = nil
        codexQuotaOwnerID = UUID()
        codexQuotaStarting = false
        if !preservingCadence { codexQuotaState = nil }
        return previous
    }

    private func makeClaudeServices() -> ClaudeQuotaServices {
        return ClaudeQuotaServices(makeClient: { @MainActor [reads] home, organization, _ in
            let legacy = ClaudeQuotaClient(home: home)
            let compatibility = MacClaudeQuotaConnection(read: { @MainActor in try await reads.compatibility(legacy) },
                scope: { await legacy.currentAccountScope() }, source: { await legacy.currentSource() },
                retry: { await legacy.nextRetryAt() }, choices: { [] }, close: { await legacy.shutdown() })
            return PrioritizedClaudeQuotaConnection(services: .init(
                passive: { @MainActor in await reads.passive(legacy) },
                webAvailable: { @MainActor in await reads.webSession() != nil },
                makeWeb: { @MainActor in
                    let web = ClaudeWebQuotaClient(cookieProvider: { await ClaudeWebSessionStore.session() }, home: home,
                        selectedOrganizationProvider: { organization.isEmpty ? nil : organization })
                    return MacClaudeQuotaConnection(read: { @MainActor in try await reads.web(web) },
                        scope: { await web.currentAccountScope() }, source: { await web.currentSource() },
                        retry: { await web.nextRetryAt() }, choices: { @MainActor in await reads.organizations(web) },
                        close: { await web.shutdown() })
                }, compatibility: compatibility))
        }, history: claudeHistoryStore)
    }

    func refreshClaude(in model: IslandModel, force: Bool) -> Bool {
        guard model.ownedWork.task(.init(.quotaRestart, provider: .claude)) == nil,
              model.canRefreshQuota(.claude, lastAttempt: claudeQuotaState?.lastAttempt,
                    failures: claudeQuotaState?.failureCount ?? 0, force: force) else { return false }
        let owner = claudeQuotaOwnerID
        if claudeQuotaCoordinator == nil {
            claudeQuotaCoordinator = ClaudeQuotaCoordinator(services: makeClaudeServices(), seed: claudeQuotaState, webAvailable: true) { [weak self, weak model] state in
                await self?.receiveClaude(state, owner: owner, model: model)
            }
        }
        guard let coordinator = claudeQuotaCoordinator else { return false }
        let home = model.claudeHome, organization = model.defaults.string(forKey: "claudeWebOrganizationID") ?? ""
        claudeQuotaStarting = true
        model.launchOwnedWork(.init(.quota, provider: .claude)) { [weak model, self] ticket in
            guard let model, model.lifecycle.owns(ticket) else { return }
            await coordinator.configure(home: home, organization: organization, enabled: true, context: ticket.version)
            guard model.lifecycle.owns(ticket) else { return }
            await coordinator.refreshIfDue(expanded: model.visiblyExpanded, force: force)
            guard model.lifecycle.owns(ticket) else { return }
            claudeQuotaStarting = false
            receiveClaude(await coordinator.currentState(), owner: owner, model: model)
            await coordinator.waitForRefresh()
        }
        return true
    }

    private func receiveClaude(_ state: ClaudeQuotaState, owner: UUID, model: IslandModel?) {
        guard let model, owner == claudeQuotaOwnerID, state.context == model.lifecycle.version(.claude),
              model.lifecycle.acceptsObservedWork, model.isModuleEnabled(.claude) else { return }
        let successful = state.successCount > (claudeQuotaState?.successCount ?? 0)
        claudeQuotaState = state
        model.publishClaudeQuota(state, refreshing: state.refreshing || claudeQuotaStarting, successful: successful)
    }

    func detachClaude(preservingCadence: Bool) -> ClaudeQuotaCoordinator? {
        let previous = claudeQuotaCoordinator
        previous?.invalidateSource()
        claudeQuotaCoordinator = nil
        claudeQuotaOwnerID = UUID()
        claudeQuotaStarting = false
        if !preservingCadence { claudeQuotaState = nil }
        return previous
    }
}
