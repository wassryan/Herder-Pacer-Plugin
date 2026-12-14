import Foundation
import PacerCore

extension IslandModel {
    func hostApplication(for activity: SessionActivity) -> HostApplication? {
        hostTracking.application(for: activity, activities: activities, inbox: completionInbox, remoteSourceIDs: Set(claudeRemoteTargets.map(\.id)))
    }
    func claudeHost(for activity: SessionActivity) -> HostApplication? { hostApplication(for: activity) }
    func recordHostApplications(_ found: [String: HostApplication], provider: AgentProvider) {
        if hostTracking.record(found, provider: provider) { publishHostApplications() }
    }
    func trackHostApplications(for provider: AgentProvider, now: Date = Date()) {
        let decision = hostTracking.prepare(provider: provider, references: activityState.knownActivities(for: provider), activities: activities, inbox: completionInbox,
            remoteSourceIDs: Set(claudeRemoteTargets.map(\.id)), version: UInt64(sourceGeneration(for: provider)), now: now,
            active: !stopped && !sleeping, demo: demo)
        publishHostApplications(layout: false)
        let retryKey = ApplicationWorkRegistry.Key(.hostRetry, provider: provider)
        switch decision {
        case .idle: break
        case .cancelRetry: ownedWork.cancel(retryKey)
        case .retry(let retry):
            let owner = ownedWork.begin(retryKey, version: retry.version)
            let task = Task { [weak self] in
                defer { if let self { self.ownedWork.finish(owner) } }
                do { try await Task.sleep(nanoseconds: UInt64(max(0, retry.delay) * 1_000_000_000)) } catch { return }
                guard let self, self.hostTracking.finishRetry(retry, version: UInt64(self.sourceGeneration(for: provider)),
                    active: !self.stopped && !self.sleeping, cancelled: Task.isCancelled) else { return }
                self.ownedWork.finish(owner); self.trackHostApplications(for: provider)
            }
            ownedWork.attach(task, to: owner)
        case .scan(let scan):
            ownedWork.cancel(retryKey)
            let sourceHome = provider == .codex ? home : claudeHome, resolve = hostApplicationResolver
            let owner = ownedWork.begin(.init(.hostScan, provider: provider), version: scan.version)
            let task = Task { [weak self] in
                let found = await resolve(provider, scan.sessions, sourceHome)
                guard let self else { return }
                defer { self.ownedWork.finish(owner) }
                let result = self.hostTracking.complete(scan, found: found, version: UInt64(self.sourceGeneration(for: provider)),
                    active: !self.stopped && !self.sleeping, cancelled: Task.isCancelled)
                if result.owned { self.ownedWork.finish(owner) }
                guard result.accepted else { return }
                self.publishHostApplications(); self.trackHostApplications(for: provider)
            }
            ownedWork.attach(task, to: owner)
        }
    }
    func cancelHostTracking(for provider: AgentProvider? = nil, clearApplications: Bool = false) {
        hostTracking.cancel(provider: provider, clearApplications: clearApplications)
        ownedWork.cancel(provider: provider, kinds: [.hostScan, .hostRetry])
        publishHostApplications(layout: false)
    }
}
