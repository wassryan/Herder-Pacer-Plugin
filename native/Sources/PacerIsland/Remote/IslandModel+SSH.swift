import Foundation
import PacerCore

extension IslandModel {
    /// Read when needed, as before, so a replaced host home is bound before an open can acknowledge it.
    var codexRemoteTargets: [RemoteActivityTarget] { monitorsSSH ? sshMonitoring.monitored(RemoteActivityTarget.configured(home: home)) : [] }

    var hasSSHConnectionIssue: Bool {
        monitorsSSH && (!unavailableSSH.isEmpty || ConnectionSource.hasSSHFailure(in: [streamStatuses, providerStreamStatuses(.claude)]))
    }
    func permitsSSHHost(_ id: String?) -> Bool {
        // The global switch stops the sources; this only drops hosts switched off one by one.
        guard let id, ConnectionSource.isSSHSourceID(id) else { return true }
        return !sshMonitoring.offIDs.contains(id)
    }

    func applyClaudeRoutes(_ targets: [RemoteActivityTarget]) {
        reconcileClaudeRemoteTargets(targets)
        scheduleClaudeRemoteSetup()
        scheduleCodexRemoteProgress()
    }

    func updateSSHMonitoring(retrying: Set<String>) {
        guard monitorsSSH, lifecycle.acceptsObservedWork, !demo else { return }
        launchOwnedWork(.init(.discovery, identifier: "ssh-host-switch")) { [weak self] ticket in
            guard let self, self.lifecycle.owns(ticket) else { return }
            await self.realtimeMonitor.updateSSHMonitoring(self.sshMonitoring, retrying: retrying)
            guard self.lifecycle.owns(ticket), self.monitorsSSH, self.isModuleEnabled(.claude) else { return }
            await self.claudeMonitor.updateRemoteTargets(self.claudeRemoteTargets, retrying: retrying)
        }
    }

    /// A burst of network changes joins one pending retry; sleep cancels it.
    func requestSSHReconnect(at now: Date = Date()) {
        let key = ApplicationWorkRegistry.Key(.discovery, identifier: "ssh-reconnect")
        guard monitorsSSH, !demo, lifecycle.acceptsObservedWork, ownedWork.task(key) == nil else { return }
        let delay = sshReconnect.delay(at: now)
        launchOwnedWork(key) { [weak self] ticket in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard let self, self.lifecycle.owns(ticket) else { return }
            self.sshReconnect.ran(at: Date())
            if self.isModuleEnabled(.codex) { await self.realtimeMonitor.reconnectUnreachableSSH() }
            guard self.lifecycle.owns(ticket) else { return }
            if self.isModuleEnabled(.claude) { await self.claudeMonitor.reconnectUnreachableSSH() }
        }
    }
}
