import Foundation
import PacerCore
import PacerMacSupport

/// 启动和保存设置共用模块选择规则。测试注入的安装信息优先于演示数据。
struct ModuleSettings {
    let installation: ProviderInstallationDetection
    private let modules: ProviderModules
    var claudeDisabled: Bool { modules.claudeMode == .disabled }

    @MainActor
    init(defaults: UserDefaults, installation: ProviderInstallationDetection?, demoArguments: [String]?) {
        modules = .load(from: defaults)
        if let installation {
            self.installation = installation
        } else if let demoArguments {
            let extra = HarnessRegistry.localHarnesses.map(\.descriptor.id).filter { demoArguments.contains("--demo-" + $0.rawValue) }
            self.installation = .init(codexInstalled: true, claudeInstalled: true, deepseekInstalled: true, additional: Set(extra))
        } else {
            let homes = defaults.dictionary(forKey: IslandModel.harnessHomesKey) as? [String: String] ?? [:]
            self.installation = .detect(harnessHomes: homes)
        }
    }

    func enabledProviders(supported: [AgentProvider]) -> [AgentProvider] {
        let enabled = modules.enabledProviders(detection: installation, supported: supported)
        return supported.filter(enabled.contains)
    }
}

extension IslandModel {
    var home: URL { sourceHome(key: "codexHome", environment: "CODEX_HOME", folder: ".codex") }
    var claudeHome: URL { sourceHome(key: "claudeHome", environment: "CLAUDE_CONFIG_DIR", folder: ".claude") }

    private func sourceHome(key: String, environment: String, folder: String) -> URL {
        let configured = defaults.string(forKey: key) ?? ""
        let path = configured.isEmpty ? (ProcessInfo.processInfo.environment[environment] ?? NSHomeDirectory() + "/" + folder) : configured
        return URL(fileURLWithPath: (path as NSString).expandingTildeInPath).standardizedFileURL
    }

    var monitorsSSH: Bool { defaults.object(forKey: "monitorSSH") == nil || defaults.bool(forKey: "monitorSSH") }
    /// Dot tasks are opt-in; see `migrateDurableSwitch`.
    nonisolated static let monitorsDurableKey = "monitorDurable"
    var monitorsDurable: Bool { defaults.bool(forKey: Self.monitorsDurableKey) }
    /// An upgraded profile decides once: Dot stays on where its tasks already reported progress.
    static func migrateDurableSwitch(in defaults: UserDefaults, home: URL, files: any PlatformFileSystem = MacFileSystem()) {
        guard defaults.object(forKey: monitorsDurableKey) == nil else { return }
        defaults.set(DurableUsageEvidence.hasReceipts(home: home, files: files), forKey: monitorsDurableKey)
    }
    nonisolated static let showsClaudeCloudProjectsKey = "showClaudeCloudProjects"
    var showsClaudeCloudProjects: Bool { defaults.bool(forKey: Self.showsClaudeCloudProjectsKey) }
    static let showsEmbeddedClaudeSessionsKey = "showEmbeddedClaudeSessions"
    static let showsEmbeddedCodexSessionsKey = "showEmbeddedCodexSessions"
    /// Sessions that another app runs through an agent SDK (a Zotero plugin,
    /// for example). Terminal, editor and Desktop sessions always show.
    func showsEmbeddedSessions(for provider: AgentProvider) -> Bool {
        // Only Codex and Claude run inside other apps' SDKs.
        guard provider == .codex || provider == .claude else { return true }
        let key = provider == .codex ? Self.showsEmbeddedCodexSessionsKey : Self.showsEmbeddedClaudeSessionsKey
        return defaults.object(forKey: key) == nil || defaults.bool(forKey: key)
    }

    private var currentCodexSourceSignature: String {
        home.path + "|" + (defaults.string(forKey: "codexExecutable") ?? "") + "|" + String(monitorsDurable)
    }
    // Claude 的 SSH 发现会读取 Codex 目录，关闭远程监测后两者可以独立重启。
    private var currentClaudeSourceSignature: String {
        claudeHome.path + "|" + String(monitorsSSH) + (monitorsSSH
            ? "|" + home.path : "")
    }
    var lifecycleConfiguration: ApplicationLifecycleCoordinator.Configuration {
        var sources: [AgentProvider: String] = [.codex: currentCodexSourceSignature,
            .claude: currentClaudeSourceSignature, .deepseek: currentDeepSeekSourceSignature]
        for definition in localHarnesses.definitions where isModuleEnabled(definition.descriptor.id) {
            sources[definition.descriptor.id] = localHarnessHome(definition).path
        }
        return .init(enabled: Set(enabledProviders), sources: sources, hasDemoSnapshot: hasDemoSnapshot)
    }
    /// The data folder chosen in Settings, then the environment, then the default.
    func localHarnessHome(_ definition: LocalHarnessDefinition) -> URL {
        let chosen = (defaults.dictionary(forKey: Self.harnessHomesKey) as? [String: String])?[definition.descriptor.id.rawValue]
            .map { ($0 as NSString).expandingTildeInPath }.flatMap { $0.isEmpty ? nil : $0 }
        return definition.resolveHome(override: chosen ?? ProcessInfo.processInfo.environment[definition.homeEnvironmentKey]) { $0.hasPrefix("/") }
    }
    func localHarnessHome(_ provider: AgentProvider) -> URL? { localHarnesses.definition(for: provider).map(localHarnessHome) }
}
