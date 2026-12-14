import Foundation
import PacerCore
import PacerMacSupport

/// 只安排读取和文件监听。任务合并及完成提醒仍由共享状态处理。
@MainActor
final class CodexActivityScheduler {
    let reader = LocalActivityReader(writerProbe: MacRolloutWriters.probe)
    let realtime = RealtimeActivityMonitor()
    private let watcher: ActivityLogWatcher
    private(set) var watchedLogURLs: [URL] = []
    private(set) var runningExpiry: Date?
    private(set) var lastRemoteDiscovery = Date.distantPast

    private enum Read { case metrics, discovery }
    private var pending: Read?

    init(onLogChange: @escaping @Sendable (Bool) -> Void) {
        watcher = ActivityLogWatcher(changed: onLogChange)
    }

    func updateWatches(interval: TimeInterval, flushPending: Bool = false) {
        watcher.update(watchedLogURLs, interval: interval, flushPending: flushPending)
    }

    func stopWatches() {
        watcher.stop()
        watchedLogURLs = []
    }

    func cancelPendingReads() {
        pending = nil
        runningExpiry = nil
    }

    func takeExpiredRead(at now: Date) -> Bool {
        guard let deadline = runningExpiry, deadline <= now else { return false }
        runningExpiry = nil
        return true
    }

    static func localSubagentStates(_ values: [SessionActivity]) -> [String: SessionActivity.SubagentEvidence] {
        var result: [String: SessionActivity.SubagentEvidence] = [:]
        for value in values where value.sourceHostID == nil {
            for (id, evidence) in value.subagentStates {
                if result[id] == nil || result[id]!.observedAt < evidence.observedAt { result[id] = evidence }
            }
        }
        return result
    }

    func readLocal(in model: IslandModel, metricsOnly: Bool) {
        guard model.isModuleEnabled(.codex), model.lifecycle.acceptsObservedWork, !model.demo else { return }
        let key = ApplicationWorkRegistry.Key(.activity, provider: .codex)
        // 多次文件事件只追加一次读取。需要发现新会话时，后来的指标更新不能降级它。
        if model.ownedWork.task(key) != nil {
            if !metricsOnly || pending == nil { pending = metricsOnly ? .metrics : .discovery }
            return
        }

        let home = model.home
        let agentStates = Self.localSubagentStates(model.activityState.remoteActivities)
        model.launchOwnedWork(key) { [weak model, self] ticket in
            guard model?.lifecycle.owns(ticket) == true else { return }
            let result = await reader.read(home: home, phaseAwareRate: true, metricsOnly: metricsOnly, subagentStates: agentStates)
            let expiry = await reader.nextRunningExpiry
            guard let model, !Task.isCancelled, model.lifecycle.owns(ticket) else { return }
            // 仅刷新指标时也可能读到新日志，监听范围以实际结果为准。
            if !metricsOnly || Set(result.watchURLs) != Set(watchedLogURLs) {
                watchedLogURLs = result.watchURLs
                updateWatches(interval: model.activityRefreshPolicy.interval)
            }
            runningExpiry = expiry
            model.receiveLocalUpdate(result.activities, requests: result.requests, excludedIDs: result.excludedIDs)
            model.scheduleRateExpiry()
            guard model.ownedWork.finish(ticket), let next = pending else { return }
            pending = nil
            readLocal(in: model, metricsOnly: next == .metrics)
        }
    }

    func discoverRemote(in model: IslandModel) {
        let key = ApplicationWorkRegistry.Key(.remote, provider: .codex)
        guard model.ownedWork.task(key) == nil, model.lifecycle.acceptsObservedWork, !model.demo else { return }
        lastRemoteDiscovery = Date()
        let home = model.home
        model.launchOwnedWork(key) { [weak model, realtime] ticket in
            guard let model, model.lifecycle.owns(ticket) else { return }
            await realtime.startAsync(home: home, includeSSH: model.monitorsSSH, sshMonitoring: model.sshMonitoring,
                refreshPolicy: model.activityRefreshPolicy) { [weak model] snapshot in
                // 监听持续时间长于启动任务。按源版本校验，并按到达顺序投递，避免丢失结束事件。
                DispatchQueue.main.async {
                    guard let model, model.lifecycle.acceptsObservedWork,
                          model.lifecycle.version(.codex) == ticket.version else { return }
                    model.receiveRemoteSnapshot(snapshot)
                }
            }
            guard model.lifecycle.owns(ticket) else { return }
            await realtime.updateRefreshPolicy(model.activityRefreshPolicy, flushPending: model.visiblyExpanded)
            guard model.lifecycle.owns(ticket) else { return }
            model.syncDurable()
        }
    }
}
