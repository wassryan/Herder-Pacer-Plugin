import Foundation
import PacerCore
import PacerMacSupport

/// Codex 进度工具按主机重试，关闭时只清理由这台 Mac 安装过的工具。
struct CodexRemoteProgress {
    fileprivate var requests: [String: UUID] = [:]
    fileprivate var failedAt: [String: Date] = [:]
    fileprivate var checkedAt: [String: Date] = [:]
}

extension IslandModel {
    private static let codexRemoteProgressDigests: (off: String, on: String)? = {
        guard let off = try? CodexRemoteProgressSetup.digest(enabled: false),
              let on = try? CodexRemoteProgressSetup.digest(enabled: true) else { return nil }
        return (off, on)
    }()
    private var codexRemoteProgressRing: Bool { showsCodexProgressRing && isModuleEnabled(.codex) }

    /// Hosts that need a run now. Off visits only hosts with a recorded setup.
    static func codexRemoteProgressPending(targets: [RemoteActivityTarget], statuses: [String: RuntimeStreamStatus],
                                           configured: [String: String], ring: Bool, digest: String, failures: [String: Date],
                                           inFlight: Set<String>, checkedAt: [String: Date], now: Date) -> [RemoteActivityTarget] {
        ClaudeRemoteAutoSetup.pending(targets: targets.filter { ring || configured[$0.alias] != nil }, statuses: statuses,
            configured: configured, digest: digest, failures: failures, inFlight: inFlight, now: now, checkedAt: checkedAt)
    }

    private func reporterSchedule(configured: [String: String]) -> CodexRemoteProgressSetup.Schedule {
        .init(codex: codexRemoteTargets, statuses: streamStatuses, claude: claudeRemoteTargets,
              claudeStatuses: providerStreamStatuses(.claude), delegation: claudeRemoteSetupStatus.mapValues(\.delegation),
              configured: configured)
    }

    func scheduleCodexRemoteProgress() {
        guard monitorsSSH, !demo, lifecycle.acceptsObservedWork, let digests = Self.codexRemoteProgressDigests else { return }
        let configured = CodexRemoteProgressSetup.configuredDigests(defaults: defaults)
        let schedule = reporterSchedule(configured: configured)
        let inFlight = Set(remoteProgress.requests.keys)
        let now = Date()
        for target in schedule.targets where isModuleEnabled(.codex) || target.usesDelegationCodexHome || target.additionalDelegationReporter != nil {
            let enabled = codexRemoteProgressRing && !schedule.disabled.contains(target.id)
            let desired = CodexRemoteProgressSetup.digest(adapter: enabled ? digests.on : digests.off, target: target)
            guard !Self.codexRemoteProgressPending(targets: [target], statuses: schedule.statuses,
                configured: configured, ring: enabled, digest: desired, failures: remoteProgress.failedAt,
                inFlight: inFlight, checkedAt: remoteProgress.checkedAt, now: now).isEmpty else { continue }
            let key = ApplicationWorkRegistry.Key(.setup, provider: .codex, identifier: "remote-progress:" + target.id)
            launchOwnedWork(key) { [weak self] _ in
                _ = await self?.configureCodexRemoteProgress(target: target, enabled: enabled)
            }
        }
    }

    /// One run on `target` with the current ring. Success records the digest,
    /// so the host stays quiet until an update or the ring changes it. A
    /// host whose own `pacer_progress` entry was kept counts as checked too.
    @discardableResult
    func configureCodexRemoteProgress(target: RemoteActivityTarget, enabled: Bool? = nil) async -> CodexRemoteProgressSetup.Status? {
        guard (isModuleEnabled(.codex) || target.usesDelegationCodexHome || target.additionalDelegationReporter != nil), monitorsSSH, lifecycle.acceptsObservedWork, !Task.isCancelled,
              !sshMonitoring.offIDs.contains(target.id), remoteProgress.requests[target.id] == nil, let digests = Self.codexRemoteProgressDigests else { return nil }
        // One read of the switch, so the recorded digest always describes the request sent.
        let ring = enabled ?? codexRemoteProgressRing
        let digest = CodexRemoteProgressSetup.digest(adapter: ring ? digests.on : digests.off, target: target)
        let requestID = UUID()
        remoteProgress.requests[target.id] = requestID
        var outdated = false
        defer {
            if remoteProgress.requests[target.id] == requestID {
                remoteProgress.requests[target.id] = nil
                if outdated { scheduleCodexRemoteProgress() }
            }
        }
        do {
            let status = try await CodexRemoteProgressSetup.install(target: target, enabled: ring, transport: claudeRemoteSetup)
            guard !Task.isCancelled, remoteProgress.requests[target.id] == requestID,
                  monitorsSSH, lifecycle.acceptsObservedWork else { return nil }
            CodexRemoteProgressSetup.recordConfigured(alias: target.alias, digest: digest, defaults: defaults)
            remoteProgress.checkedAt[target.id] = Date(); remoteProgress.failedAt.removeValue(forKey: target.id)
            let current = reporterSchedule(configured: CodexRemoteProgressSetup.configuredDigests(defaults: defaults))
            outdated = ring != (codexRemoteProgressRing && !current.disabled.contains(target.id)) || !current.targets.contains(target)
            return status
        } catch {
            guard !Task.isCancelled, remoteProgress.requests[target.id] == requestID,
                  error as? ClaudeRemoteSetup.Failure != .cancelled else { return nil }
            remoteProgress.failedAt[target.id] = Date()
            return nil
        }
    }

    func cancelCodexRemoteProgress(targetID: String) {
        cancelOwnedWork(.init(.setup, provider: .codex, identifier: "remote-progress:" + targetID))
        remoteProgress.requests[targetID] = nil
        remoteProgress.failedAt[targetID] = nil
        remoteProgress.checkedAt[targetID] = nil
    }

    func cancelCodexRemoteProgress(clearHistory: Bool = false) {
        for targetID in remoteProgress.requests.keys {
            cancelOwnedWork(.init(.setup, provider: .codex, identifier: "remote-progress:" + targetID))
        }
        remoteProgress.requests.removeAll()
        if clearHistory { remoteProgress.failedAt.removeAll(); remoteProgress.checkedAt.removeAll() }
    }
}
