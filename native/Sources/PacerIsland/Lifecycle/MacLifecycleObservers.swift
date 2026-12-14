import AppKit
import PacerCore
import PacerMacSupport

/// 应用状态和本地客户端的监听共用生命周期，退出时按注册来源解绑。
@MainActor
final class MacLifecycleObservers {
    private var workspace: [NSObjectProtocol] = []
    private var distributed: [NSObjectProtocol] = []
    private var harnessApps: [NSObjectProtocol] = []
    private var networkChanges: MacNetworkChanges?

    func watchHarnessApps(in model: IslandModel) {
        guard harnessApps.isEmpty else { return }
        let center = NSWorkspace.shared.notificationCenter
        harnessApps = [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification].map {
            center.addObserver(forName: $0, object: nil, queue: .main) { [weak model] _ in
                MainActor.assumeIsolated { model?.refreshLocalHarnessApps() }
            }
        }
    }

    func start(in model: IslandModel) {
        let center = NSWorkspace.shared.notificationCenter
        workspace.append(center.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak model] _ in
            Task { @MainActor in await model?.prepareForSleep() }
        })
        workspace.append(center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak model] _ in
            Task { @MainActor in await model?.resumeAfterSleep() }
        })
        workspace.append(center.addObserver(forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main) { [weak model] note in
            let bundle = (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier
            Task { @MainActor in model?.codexApplicationDidLaunch(bundle) }
        })

        for (name, blocker, blocked) in [(NSWorkspace.screensDidSleepNotification, IslandModel.VisibilityBlocker.displaySleep, true),
                                         (NSWorkspace.screensDidWakeNotification, .displaySleep, false),
                                         (NSWorkspace.sessionDidResignActiveNotification, .inactiveSession, true),
                                         (NSWorkspace.sessionDidBecomeActiveNotification, .inactiveSession, false)] {
            workspace.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak model] _ in
                Task { @MainActor in model?.setVisibilityBlocked(blocker, blocked) }
            })
        }
        for (name, blocked) in [("com.apple.screenIsLocked", true), ("com.apple.screenIsUnlocked", false)] {
            distributed.append(DistributedNotificationCenter.default().addObserver(forName: .init(name), object: nil, queue: .main) { [weak model] _ in
                Task { @MainActor in model?.setVisibilityBlocked(.screenLock, blocked) }
            })
        }
        networkChanges = MacNetworkChanges { [weak model] in
            Task { @MainActor in
                guard let model, !model.stopped else { return }
                await ClaudeSSHDiscovery.shared.invalidateRoutes()
                model.requestSSHReconnect()
            }
        }
    }

    deinit {
        let center = NSWorkspace.shared.notificationCenter
        for observer in workspace + harnessApps { center.removeObserver(observer) }
        for observer in distributed { DistributedNotificationCenter.default().removeObserver(observer) }
    }
}
