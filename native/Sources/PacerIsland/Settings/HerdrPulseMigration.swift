import Foundation

enum HerdrPulseMigration {
    // 4.10.0 与 Codex Pacer 共用偏好域。仅复制用户设置，不迁移旧更新源、账号或运行状态。
    private static let keys: Set<String> = [
        "appLanguage", "AppleLanguages", "appTheme", "accentColor", "codexHome", "codexExecutable",
        "claudeHome", "deepseekHome", "harnessHomes", "monitorSSH", "sshHostsOff", "monitorDurable",
        "showEmbeddedClaudeSessions", "showEmbeddedCodexSessions", "showClaudeCloudProjects",
        "codexProgressRing", "claudeProgressRing", "deepseekProgressRing", "disabledHarnessProgress",
        "floatingIsland", "islandDisplayMode", "islandAppearance", "islandPlacement", "islandHideMode",
        "islandPosition", "islandPositionPerDisplay", "islandDisplayPlaces", "islandExpandMode",
        "showInFullscreen", "displayID", "displayUUID", "compactMetric", "compactBarSize",
        "compactComponentOptions", "compactIslandLayout", "compactSingleTask", "expandedPanelLayout",
        "expandedPanelOptions", "expandedQuotaStyle", "quotaWindowID", "claudeQuotaWindowID",
        "selectedQuotaProvider", "completedRetentionMinutes", "systemNotifications", "hideProjects",
        "islandAlertPopups", "showAppButtons", "dockIcon", "runInBackground", "welcomeGuideVersion",
        "whatsNewVersion", "deepseekBalanceSource", "deepseekDailyBudget", "deepseekWeeklyBudget",
        "deepseekLowBalance", "deepseekLowBalanceLine", "deepseekMode", "deepseekPanelStyle",
        "deepseekRingPeriod", "deepseekShowsTurnCost", "deepseekSpeedSource", "deepseekSpikeLimit"
    ]

    static func run(defaults: UserDefaults, directory: URL, legacyDomain: String = "com.codexpacer.app") {
        let marker = "importedHerdrPulse4100"
        guard !defaults.bool(forKey: marker) else { return }
        let previous = defaults.persistentDomain(forName: legacyDomain) ?? [:]
        for (key, value) in previous where keys.contains(key) || key.hasPrefix("providerModule.") {
            if defaults.object(forKey: key) == nil { defaults.set(value, forKey: key) }
        }

        // 获得新应用的实例锁后再复制历史，保留原文件和新应用已有的数据。
        let old = directory.deletingLastPathComponent().appendingPathComponent("CodexPacerIsland")
        let files = FileManager.default
        for name in ["CurrentCycle", "completion-dismissals-v1.json"] {
            let source = old.appendingPathComponent(name)
            let destination = directory.appendingPathComponent(name)
            guard files.fileExists(atPath: source.path), !files.fileExists(atPath: destination.path) else { continue }
            do { try files.copyItem(at: source, to: destination) }
            catch { return }
        }
        defaults.set(true, forKey: marker)
    }
}
