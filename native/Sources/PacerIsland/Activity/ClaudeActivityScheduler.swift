import Foundation
import PacerCore
import PacerMacSupport

@MainActor
final class ClaudeActivityScheduler {
    let monitor: ClaudeActivityMonitor
    private(set) var lastDiscovery = Date.distantPast
    private var publicationRevision: UInt64 = 0

    init(monitor: ClaudeActivityMonitor) {
        self.monitor = monitor
    }

    func start(in model: IslandModel) {
        let key = ApplicationWorkRegistry.Key(.activity, provider: .claude)
        guard model.isModuleEnabled(.claude), model.lifecycle.acceptsObservedWork, !model.demo,
              model.ownedWork.task(key) == nil else { return }
        let home = model.claudeHome
        model.launchOwnedWork(key) { [weak model, self] ticket in
            guard let model, model.lifecycle.owns(ticket) else { return }
            await model.ensureClaudeHooks(home: home, generation: Int(ticket.version))
            guard model.lifecycle.owns(ticket) else { return }

            // 本地采集先启动，让 SSH 查询慢的机器也能及时显示本地任务。
            await monitor.start(home: home, remoteTargets: model.claudeRemoteTargets,
                refreshPolicy: model.activityRefreshPolicy) { [weak self, weak model] values, statuses, requests, performance, delegation, revision in
                guard let self, let model else { return }
                let excluded = await self.monitor.excludedLocalActivityIDs()
                await MainActor.run {
                    // 监听比启动任务更长。等待排除列表期间，较新的快照可能已经到达。
                    guard model.lifecycle.acceptsObservedWork, model.lifecycle.version(.claude) == ticket.version,
                          model.isModuleEnabled(.claude), revision > self.publicationRevision else { return }
                    self.publicationRevision = revision
                    model.receiveClaudeUpdate(values, statuses: statuses, requests: requests, performance: performance,
                                              excludedLocalIDs: excluded, delegation: delegation)
                }
            }
            guard model.lifecycle.owns(ticket) else { return }
            model.syncClaudeCloudMonitor()
            discover(in: model)
        }
    }

    func discover(in model: IslandModel, refresh: Bool = false) {
        guard model.isModuleEnabled(.claude), model.lifecycle.acceptsObservedWork, !model.demo else { return }
        let key = ApplicationWorkRegistry.Key(.discovery, provider: .claude)
        // 手动刷新可以替换尚未返回的查询，定时发现沿用当前查询。
        guard refresh || model.ownedWork.task(key) == nil else { return }
        lastDiscovery = Date()
        let home = model.claudeHome, codexHome = model.home, includeSSH = model.monitorsSSH
        model.launchOwnedWork(key) { [weak model, monitor] ticket in
            guard model?.lifecycle.owns(ticket) == true else { return }
            let targets = includeSSH ? await ClaudeSSHDiscovery.shared.discovered(
                codexHome: codexHome, claudeHome: home, userHome: FileManager.default.homeDirectoryForCurrentUser) : []
            guard let model, model.lifecycle.owns(ticket) else { return }
            model.applyClaudeRoutes(targets)
            await monitor.updateRemoteTargets(model.claudeRemoteTargets)
            if refresh, model.lifecycle.owns(ticket) { await monitor.refresh() }
        }
    }
}
