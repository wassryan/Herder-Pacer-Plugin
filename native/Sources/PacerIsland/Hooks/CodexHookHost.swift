import Foundation
import PacerCore
import PacerMacSupport

struct CodexHookHostDependencies {
    let makePlatform: (MacCodexHookLauncher, @escaping MacCodexHookPlatform.ExecutableSelectionObserver) -> any CodexHookPlatform
    let clock: CodexHookCoordinator.Clock
    let sleeper: CodexHookCoordinator.Sleeper
}

/// UserDefaults is thread-safe. The lock pairs the requested executable with
/// the home the coordinator is about to write, even across a Settings change.
private final class CodexHookManagedHome: @unchecked Sendable {
    private static let key = "codexHookManagedHome"
    private let defaults: UserDefaults
    private let lock = NSLock()
    private var executables: [URL: String] = [:]

    init(defaults: UserDefaults) { self.defaults = defaults }

    var removalTarget: CodexHookTarget? {
        guard let record = defaults.dictionary(forKey: Self.key), let path = record["home"] as? String,
              path.hasPrefix("/") else { return nil }
        return .init(home: URL(fileURLWithPath: path, isDirectory: true), enabled: false,
                     customExecutable: record["executable"] as? String ?? "")
    }

    func expect(_ target: CodexHookTarget) {
        lock.withLock { executables[target.home] = target.customExecutable }
    }

    func preparing(_ home: URL) {
        lock.withLock {
            guard let executable = executables[home] else { return }
            defaults.set(["home": home.path, "executable": executable], forKey: Self.key)
        }
    }

    func confirm(_ target: CodexHookTarget) {
        lock.withLock {
            let current = removalTarget
            if target.enabled {
                if current?.home != target.home || current?.customExecutable != target.customExecutable {
                    defaults.set(["home": target.home.path, "executable": target.customExecutable], forKey: Self.key)
                }
            } else if current != nil {
                defaults.removeObject(forKey: Self.key)
            }
            executables = [target.home: target.customExecutable]
        }
    }
}

@MainActor
final class CodexHookHost {
    private let managedHome: CodexHookManagedHome
    private lazy var platform: any CodexHookPlatform = {
        let record = managedHome
        let launcher = MacCodexHookLauncher { record.preparing($0) }
        let selected: MacCodexHookPlatform.ExecutableSelectionObserver = { [weak self] target, executable in
            // A CLI can disappear briefly while a package manager replaces it.
            guard let executable else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self, target.enabled, self.requestedTarget == target,
                      self.owns(target, generation: self.targetGeneration) else { return }
                self.watchFiles(target, generation: self.targetGeneration, executable: executable)
            }
        }
        return dependencies?.makePlatform(launcher, selected)
            ?? MacCodexHookPlatform(launcher: launcher, didSelectExecutable: selected)
    }()
    private lazy var coordinator: CodexHookCoordinator = {
        if let dependencies = dependencies {
            return .init(platform: platform, clock: dependencies.clock, sleeper: dependencies.sleeper)
        }
        return .init(platform: platform)
    }()
    private var requestedTarget: CodexHookTarget?
    private var targetGeneration: UInt64 = 0
    private var lastRevision: UInt64 = 0
    private var coordinatorBound = false
    private var fileWatch: MacCodexHookFileWatch?
    private var sleepCancellation: Task<Void, Never>?
    private var reconciliations = 0
    private var pendingFileTrigger: CodexHookTrigger?

    private let dependencies: CodexHookHostDependencies?
    private let currentTarget: () -> CodexHookTarget?
    private let publish: (CodexHookStatus, Int, Bool) -> Void
    private var needsApproval = false

    init(defaults: UserDefaults, dependencies: CodexHookHostDependencies?,
         currentTarget: @escaping () -> CodexHookTarget?,
         publish: @escaping (CodexHookStatus, Int, Bool) -> Void) {
        self.managedHome = CodexHookManagedHome(defaults: defaults)
        self.dependencies = dependencies
        self.currentTarget = currentTarget
        self.publish = publish
    }

    private func publishStatus(status: CodexHookStatus, count: Int, updateAvailable: Bool) {
        if case .needsApproval = status { needsApproval = true } else { needsApproval = false }
        publish(status, count, updateAvailable)
    }

    // 先撤销旧监听和回调，再允许休眠或退出流程等待协调器。
    func invalidate() -> CodexHookCoordinator? {
        stopWatch()
        targetGeneration += 1
        return requestedTarget == nil ? nil : coordinator
    }

    func suspend() -> Task<Void, Never>? {
        let cancellation = invalidate().map { coordinator in
            Task { await coordinator.cancelPending() }
        }
        sleepCancellation = cancellation
        return cancellation
    }

    func waitForSuspension() async {
        let generation = targetGeneration
        await sleepCancellation?.value
        if targetGeneration == generation { sleepCancellation = nil }
    }

    func sync(_ trigger: CodexHookTrigger = .targetChanged) {
        guard let target = currentTarget() else { return }
        if trigger == .update, requestedTarget != target { return }
        let changed = requestedTarget != target
        guard trigger != .targetChanged || changed else { return }
        guard target.enabled || coordinatorBound || managedHome.removalTarget != nil else { return }
        if changed {
            requestedTarget = target
            targetGeneration += 1
            stopWatch()
            publishStatus(status: target.enabled ? .checking : .off, count: 0, updateAvailable: false)
        }
        let generation = targetGeneration
        if target.enabled, fileWatch == nil { watchFiles(target, generation: generation) }
        Task(priority: .utility) { [weak self] in
            guard let self, self.owns(target, generation: generation) else { return }
            self.reconciliations += 1
            await self.reconcile(target, trigger: trigger, generation: generation)
            guard self.targetGeneration == generation else { return }
            self.reconciliations -= 1
            if self.reconciliations == 0, let pending = self.pendingFileTrigger {
                self.pendingFileTrigger = nil
                if self.owns(target, generation: generation) { self.sync(pending) }
            }
        }
    }

    private func owns(_ target: CodexHookTarget, generation: UInt64) -> Bool {
        generation == targetGeneration && target == currentTarget()
    }

    private func reconcile(_ target: CodexHookTarget, trigger: CodexHookTrigger, generation: UInt64) async {
        let retryDue: @Sendable () async -> Void = { @MainActor [weak self] in
            guard let self, self.owns(target, generation: generation) else { return }
            self.sync(.scheduledRetry)
        }
        // The coordinator removes the previous binding on live moves. Only a
        // freshly launched host needs to recover a home from the saved record.
        if !coordinatorBound, let old = managedHome.removalTarget,
           !CodexHookPathRule.macOS.matches(old.home.path, target.home) {
            guard let update = await coordinator.reconcile(target: old, trigger: trigger, retryDue: retryDue),
                  owns(target, generation: generation), !coordinatorBound,
                  update.revision > lastRevision else { return }
            lastRevision = update.revision
            guard update.status == .off else {
                publishStatus(status: update.status, count: 0, updateAvailable: false)
                return
            }
            managedHome.confirm(old)
        }
        coordinatorBound = true
        managedHome.expect(target)
        guard let update = await coordinator.reconcile(target: target, trigger: trigger, retryDue: retryDue),
              update.target == target, owns(target, generation: generation),
              update.revision > lastRevision else { return }
        lastRevision = update.revision
        switch update.status {
        case .off, .running, .needsApproval:
            managedHome.confirm(target)
        default: break
        }
        publishStatus(status: update.status, count: update.hookCount, updateAvailable: update.updateAvailable)
    }

    private func watchFiles(_ target: CodexHookTarget, generation: UInt64, executable: URL? = nil) {
        let trustFile = CodexHookTrustWatch.trustFile(home: target.home)
        var inputs = CodexHookTrustWatch.inputs(home: target.home, launcher: CodexHookProgram.launcher(home: target.home))
            + MacCodexHookPlatform.policyFiles
        if let executable {
            inputs.append(executable)
            let resolved = executable.resolvingSymlinksInPath()
            if resolved.path != executable.path { inputs.append(resolved) }
        }
        if let fileWatch {
            fileWatch.replaceInputs(inputs)
            return
        }
        fileWatch = MacCodexHookFileWatch(home: target.home, inputs: inputs) { [weak self] paths in
            guard let self, self.owns(target, generation: generation) else { return }
            let trigger: CodexHookTrigger = paths == [trustFile] && self.needsApproval ? .trustFileChanged : .filesChanged
            // Setup writes some of these inputs. Let the current reconciliation finish before checking again.
            if self.reconciliations == 0 {
                self.sync(trigger)
            } else if self.pendingFileTrigger != .filesChanged {
                self.pendingFileTrigger = trigger
            }
        }
    }

    private func stopWatch() {
        fileWatch = nil
        reconciliations = 0
        pendingFileTrigger = nil
    }
}
