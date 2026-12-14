import Foundation
import PacerCore
import PacerMacSupport

struct ClaudeRemoteHosts {
    fileprivate struct Request {
        let task: Task<ClaudeHookInstaller.Status, Error>
        let quiet: Bool
    }
    fileprivate var requests: [String: Request] = [:]
    fileprivate var status: [String: ClaudeHookInstaller.Status] = [:]
    fileprivate var failures: [String: String] = [:]
    fileprivate var failedAt: [String: (at: Date, digest: String?)] = [:]
    fileprivate var checkedAt: [String: Date] = [:]

    fileprivate mutating func remove(_ id: String) {
        requests.removeValue(forKey: id)?.task.cancel()
        status[id] = nil
        failures[id] = nil
        failedAt[id] = nil
        checkedAt[id] = nil
    }

    mutating func cancelRequests() {
        for request in requests.values { request.task.cancel() }
        requests.removeAll()
    }
}

extension IslandModel {
    // 已配置的主机在后台复查，期间仍显示为连接正常。
    var configuringClaudeHosts: Set<String> { Set(claudeHosts.requests.filter { !$0.value.quiet }.keys) }
    var recheckingClaudeHosts: Set<String> { Set(claudeHosts.requests.filter { $0.value.quiet }.keys) }
    var claudeRemoteSetupStatus: [String: ClaudeHookInstaller.Status] { claudeHosts.status }
    var claudeRemoteSetupFailures: [String: String] { claudeHosts.failures }

    private static let claudeAdapterDigests: (off: String, on: String)? = {
        guard let off = try? ClaudeRemoteSetup.adapterDigest(), let on = try? ClaudeRemoteSetup.adapterDigest(progressRing: true) else { return nil }
        return (off, on)
    }()
    /// The digest includes the progress ring, so switching it sets connected hosts up again.
    private var claudeAdapterDigest: String? { Self.claudeAdapterDigests.map { showsClaudeProgressRing ? $0.on : $0.off } }
    var codexDelegationEnabledForSSH: Bool {
        defaults.bool(forKey: CodexDelegationPreferences.enabledKey) && isModuleEnabled(.codex) && isModuleEnabled(.claude)
    }
    private func sshDelegation(_ target: RemoteActivityTarget) -> ClaudeRemoteSetup.Delegation? {
        guard codexDelegationEnabledForSSH else { return nil }
        let preferences = CodexDelegationPreferences(defaults: defaults)
        let remote = codexRemoteTargets.first { $0.id == target.id || $0.sameMachineIDs.contains(target.id) }
        return .init(settings: preferences.settings(codex: nil), remoteCodexHome: remote?.home)
    }
    private func claudeSetupDigest(_ target: RemoteActivityTarget) -> String? {
        claudeAdapterDigest.map { sshDelegation(target)?.digest(adapter: $0) ?? $0 }
    }
    /// Hosts whose current setup kept Pacer's request telemetry off, by alias.
    func claudeRemoteTelemetryConflicts() -> [String: ClaudeTelemetryConflict] {
        ClaudeRemoteAutoSetup.telemetryConflicts(defaults: defaults)
    }
    /// True once this host carries the hooks shipped with this build.
    func claudeRemoteConfigured(_ target: RemoteActivityTarget) -> Bool {
        claudeSetupDigest(target).map { ClaudeRemoteAutoSetup.configuredDigests(defaults: defaults)[target.alias] == $0 } ?? false
    }

    func configureClaudeRemote(targetID: String, automatic: Bool = false) async -> String? {
        guard isModuleEnabled(.claude), monitorsSSH, lifecycle.acceptsObservedWork, !Task.isCancelled,
              let target = claudeRemoteTargets.first(where: { $0.id == targetID }),
              claudeHosts.requests[targetID] == nil else { return nil }
        let quiet = automatic && claudeRemoteConfigured(target)
        let progressRing = showsClaudeProgressRing, delegation = sshDelegation(target)
        let digest = claudeAdapterDigest.map { delegation?.digest(adapter: $0) ?? $0 }
        let task = Task { [claudeRemoteSetup] in
            try await claudeRemoteSetup.install(target: target, requireHome: true, progressRing: progressRing,
                                                automatic: automatic, delegation: delegation)
        }
        claudeHosts.requests[targetID] = .init(task: task, quiet: quiet)
        var outdated = false
        defer {
            // 切换目录或移除主机会撤销旧任务，旧回调不能清理新任务。
            if claudeHosts.requests[targetID]?.task == task {
                claudeHosts.requests[targetID] = nil
                if outdated { scheduleClaudeRemoteSetup() }
            }
        }
        let result = await withTaskCancellationHandler {
            await task.result
        } onCancel: { task.cancel() }
        guard !Task.isCancelled, claudeHosts.requests[targetID]?.task == task, monitorsSSH else { return nil }
        outdated = digest != claudeSetupDigest(target)
        switch result {
        case .success(let status):
            claudeHosts.failures[targetID] = nil
            claudeHosts.failedAt[targetID] = nil
            claudeHosts.checkedAt[targetID] = Date()
            if let digest {
                ClaudeRemoteAutoSetup.recordConfigured(alias: target.alias, digest: digest,
                    conflict: status.telemetryConflictReason, defaults: defaults)
            }
            guard !outdated else { claudeHosts.status[targetID] = nil; return nil }
            claudeHosts.status[targetID] = status
            await claudeMonitor.refresh(remoteTargetID: targetID)
            guard claudeHosts.requests[targetID]?.task == task else { return nil }
            outdated = digest != claudeSetupDigest(target)
            if !outdated { scheduleCodexRemoteProgress() }
            return nil
        case .failure(let error):
            guard error as? ClaudeRemoteSetup.Failure != .cancelled else { return nil }
            if outdated { claudeHosts.checkedAt[targetID] = nil; return nil }
            claudeHosts.failedAt[targetID] = (Date(), digest)
            if quiet { return nil }
            let message = L10n.text(error as? ClaudeRemoteSetup.Failure == .missingHome ? "provider.remote_source_missing" : "provider.remote_configure_failed")
            claudeHosts.failures[targetID] = message
            return message
        }
    }

    func removeClaudeHost(_ id: String) {
        cancelOwnedWork(.init(.setup, provider: .claude, identifier: "auto:" + id))
        claudeHosts.remove(id)
    }

    func scheduleClaudeRemoteSetup() {
        guard isModuleEnabled(.claude), monitorsSSH,
              !demo, lifecycle.acceptsObservedWork, let digest = claudeAdapterDigest else { return }
        let targetDigests = Dictionary(uniqueKeysWithValues: claudeRemoteTargets.map { ($0.id, claudeSetupDigest($0) ?? digest) })
        let blocked = Set(claudeRemoteSetupStatus.filter { $0.value.delegation.blocked }.keys)
        let pending = ClaudeRemoteAutoSetup.pending(targets: claudeRemoteTargets, statuses: providerStreamStatuses(.claude),
            configured: ClaudeRemoteAutoSetup.configuredDigests(defaults: defaults), digest: digest,
            failures: claudeHosts.failedAt.filter { $0.value.digest == targetDigests[$0.key] }.mapValues(\.at),
            inFlight: Set(claudeHosts.requests.keys), now: Date(),
            checkedAt: claudeHosts.checkedAt, conflicts: ClaudeRemoteAutoSetup.telemetryConflicts(defaults: defaults),
            targetDigests: targetDigests, blocked: blocked)
        for target in pending {
            launchOwnedWork(.init(.setup, provider: .claude, identifier: "auto:" + target.id)) { [weak self] _ in
                _ = await self?.configureClaudeRemote(targetID: target.id, automatic: true)
            }
        }
    }
}
