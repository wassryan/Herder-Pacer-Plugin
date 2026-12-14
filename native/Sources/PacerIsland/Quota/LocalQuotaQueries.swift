import Foundation
import PacerCore
import PacerMacSupport

@MainActor
final class LocalQuotaQueries {
    private var coordinators: [AgentProvider: any LocalHarnessQuotaCoordinator] = [:]
    private var owners: [AgentProvider: UUID] = [:]
    private var retained: Set<AgentProvider> = []

    func isBound(_ provider: AgentProvider) -> Bool { coordinators[provider] != nil }

    @discardableResult
    func detach(_ provider: AgentProvider, in model: IslandModel) -> (any LocalHarnessQuotaCoordinator)? {
        let previous = coordinators.removeValue(forKey: provider)
        previous?.invalidateSource()
        owners[provider] = nil
        retained.remove(provider)
        model.cancelOwnedWork(.init(.quota, provider: provider))
        return previous
    }

    // 服务切换期间只保留上次读数和历史，旧服务的错误与刷新状态不能跟过去。
    func retain(_ provider: AgentProvider, snapshot: QuotaSnapshot, history: QuotaCycleHistory, in model: IslandModel) {
        var kept = LocalHarnessQuotaState()
        kept.snapshot = snapshot
        kept.history = history
        retained.insert(provider)
        model.displayLocalQuota(provider, state: kept)
    }

    func bind(_ provider: AgentProvider, factory: LocalQuotaFactory?, home: URL, version: UInt64,
              store: QuotaHistoryStore, in model: IslandModel) async {
        guard model.lifecycle.version(provider) == version, model.lifecycle.acceptsObservedWork,
              model.isModuleEnabled(provider) else { return }
        let previous = detach(provider, in: model)
        let owner = UUID()
        owners[provider] = owner
        if let last = model.localQuota[provider], let snapshot = last.snapshot {
            retain(provider, snapshot: snapshot, history: last.history, in: model)
        } else {
            model.clearLocalQuota(provider)
        }
        await previous?.flush()
        guard let factory, owners[provider] == owner, model.lifecycle.version(provider) == version,
              model.lifecycle.acceptsObservedWork, model.isModuleEnabled(provider) else { return }
        coordinators[provider] = factory(home, DeepSeekHistoryCredential(defaults: model.defaults), store) { [weak self, weak model] state, notices in
            await self?.receive(provider, state, notices: notices, owner: owner, model: model)
        }
        refresh(provider, in: model, force: true)
    }

    private func receive(_ provider: AgentProvider, _ state: LocalHarnessQuotaState, notices: [IslandNotice],
                         owner: UUID, model: IslandModel?) {
        guard let model, owner == owners[provider], model.lifecycle.acceptsObservedWork,
              model.isModuleEnabled(provider) else { return }
        var shown = state
        if retained.contains(provider) {
            if state.snapshot == nil, state.error == nil, state.refreshing || state.lastAttempt != nil {
                shown.snapshot = model.localQuota[provider]?.snapshot
                shown.history = model.localQuota[provider]?.history ?? .init()
            } else {
                // 账号切换会同时清空读数和尝试时间，此后不能再显示旧账号的数据。
                retained.remove(provider)
            }
        }
        model.displayLocalQuota(provider, state: shown, notices: notices)
    }

    func refreshAll(in model: IslandModel, force: Bool) {
        for provider in coordinators.keys { refresh(provider, in: model, force: force) }
    }

    func refresh(_ provider: AgentProvider, in model: IslandModel, force: Bool) {
        let state = model.localQuota[provider]
        guard let coordinator = coordinators[provider],
              model.canRefreshQuota(provider, lastAttempt: state?.lastAttempt, failures: state?.failures ?? 0, force: force) else { return }
        let expanded = model.visiblyExpanded
        model.launchOwnedWork(.init(.quota, provider: provider)) { [weak model] ticket in
            guard model?.lifecycle.owns(ticket) == true else { return }
            await coordinator.refresh(expanded: expanded, force: force)
        }
    }
}
