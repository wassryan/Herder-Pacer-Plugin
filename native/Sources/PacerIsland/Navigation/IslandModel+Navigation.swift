import Foundation
import PacerCore

extension IslandModel {
    private func conversationTarget(for activity: SessionActivity) -> SessionActivity? {
        ActivityNavigationTarget.resolve(activity, activities: activities, inbox: completionInbox,
            remoteSourceIDs: Set(claudeRemoteTargets.map(\.id)))
    }

    func canOpen(_ activity: SessionActivity) -> Bool {
        guard !activity.isIgnoredCodexSession, let target = conversationTarget(for: activity) else { return false }
        return ConversationRouter.resolve(target, in: self) != nil
    }

    private func acceptsNavigation(_ destination: ConversationRouter.Destination, target: SessionActivity) -> Bool {
        guard !stopped, !sleeping else { return false }
        // 终端的连接可能在异步跳转期间被替换，即使服务模块一直开着。
        if case .herdr(let route) = destination { return herdrRoute(for: target) == route }
        return isModuleEnabled(target.provider) || demo
    }

    func open(_ activity: SessionActivity) {
        let override = onOpenActivity
        guard !demo || override != nil, !activity.isIgnoredCodexSession,
              let target = conversationTarget(for: activity),
              let destination = ConversationRouter.resolve(target, in: self),
              let operation = navigation.begin(activity: activity, target: target, version: UInt64(sourceGeneration(for: activity.provider)),
                activities: activities, inbox: completionInbox, active: acceptsNavigation(destination, target: target),
                scope: navigationScope(for: activity), requests: pendingInputRequests) else { return }
        clearNavigationError()
        launchOwnedWork(.init(.navigation, provider: activity.provider, identifier: operation.id.uuidString)) { [weak self] _ in
            guard let self else { return }
            defer { self.navigation.abandon(operation) }
            guard self.navigation.owns(operation), operation.isCurrent(version: UInt64(self.sourceGeneration(for: activity.provider)),
                active: self.acceptsNavigation(destination, target: target), inbox: self.completionInbox,
                scope: self.navigationScope(for: activity)) else { return }
            let outcome: ActivityOpenOutcome
            if let override { outcome = await override(target) }
            else { outcome = await ConversationRouter.open(destination, target: target, in: self) }
            var values = self.activities, inbox = self.completionInbox
            guard let result = self.navigation.complete(operation, outcome: outcome, version: UInt64(self.sourceGeneration(for: activity.provider)),
                active: self.acceptsNavigation(destination, target: target), activities: &values, inbox: &inbox,
                remoteSourceIDs: Set(self.claudeRemoteTargets.map(\.id)), scope: self.navigationScope(for: activity),
                now: self.navigationClock(), errorDuration: self.navigationErrorDuration, requests: self.pendingInputRequests),
                result.accepted else { return }
            self.completionInbox = inbox
            if !result.removed.isEmpty { self.activities = values }
            self.refreshAlertSummary()
            if result.failure != nil { self.publishNavigationFailure() }
            self.onLayoutChange?()
        }
    }

    func clearNavigationError() {
        navigation.clearFailure(); cancelOwnedWork(.init(.navigationError))
        navigationError = nil
    }
    func showNavigationError(_ message: String) {
        guard !stopped else { return }
        navigation.showFailure(message, now: navigationClock(), duration: navigationErrorDuration)
        publishNavigationFailure()
    }
    private func publishNavigationFailure() {
        guard let failure = navigation.failure else { return }
        navigationError = failure.message; setExpanded(true)
        let delay = max(0.001, failure.deadline - navigationClock() + 0.001)
        launchOwnedWork(.init(.navigationError)) { [weak self] _ in
            do { try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000)) } catch { return }
            guard let self, self.navigation.expireFailure(failure.id, now: self.navigationClock()) else { return }
            self.navigationError = nil; self.onLayoutChange?()
        }
    }
}
