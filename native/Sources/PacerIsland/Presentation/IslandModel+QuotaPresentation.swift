import Foundation
import PacerCore

typealias QuotaDashboardPeriod = QuotaDashboardPresentation.Period
typealias QuotaDashboardQuota = QuotaDashboardPresentation.Reading

extension QuotaWindowSelection {
    var label: String { L10n.text(self == .fiveHour ? "settings.window_five_hour" : "settings.window_weekly") }
}

typealias FiveHourQuotaAlert = CompactWarningPresentation.FiveHourAlert

extension IslandModel {
    func selectedGroup(_ provider: AgentProvider, _ groups: HarnessQuotaGroups) -> String {
        groups.selection(in: fullQuota(provider), saved: defaults.string(forKey: groups.defaultsKey))
    }
    func setQuotaPreference(_ value: String, key: String) {
        defaults.set(value, forKey: key)
        objectWillChange.send(); onLayoutChange?()
    }
    func providerQuota(_ provider: AgentProvider) -> QuotaSnapshot? {
        let snapshot = fullQuota(provider)
        guard let groups = provider.quotaGroups else { return snapshot }
        return groups.selected(snapshot, saved: defaults.string(forKey: groups.defaultsKey))
    }
    func providerWindow(_ provider: AgentProvider, period: QuotaDashboardPeriod) -> QuotaWindow? {
        QuotaDashboardPresentation.window(provider: provider, snapshot: providerQuota(provider), period: period)
    }
    /// A weekly-only account, such as Codex Pro, has no 5-hour window to choose.
    func providerIsWeeklyOnly(_ provider: AgentProvider) -> Bool {
        QuotaDashboardPresentation.isWeeklyOnly(provider: provider, snapshot: providerQuota(provider))
    }
    func providerCurrentCycle(_ provider: AgentProvider) -> QuotaCycle? {
        providerHistory(provider).currentCycle(for: providerWindow(provider, period: .weekly), at: now)
    }
    func providerSourceText(_ provider: AgentProvider) -> String? {
        switch provider {
        case .codex: providerQuota(provider) == nil ? nil : L10n.text("quota.source_codex")
        case .claude: claudeQuotaSource?.label
        case .deepseek: deepseekBalance.map { L10n.text($0.source == .web ? "deepseek.source.web" : "deepseek.source.api") }
        default: nil
        }
    }
    func providerFreshnessText(_ provider: AgentProvider, period: QuotaDashboardPeriod? = nil) -> String {
        let window = period.map { providerWindow(provider, period: $0) } ?? providerSelectedWindow(provider)
        return QuotaDashboardPresentation.freshness(snapshot: providerQuota(provider), window: window,
            failed: providerQuotaError(provider) != nil, refreshing: providerRefreshing(provider), now: now)
    }
    func dashboardQuota(provider: AgentProvider, period: QuotaDashboardPeriod) -> QuotaDashboardQuota {
        QuotaDashboardPresentation.Reading(provider: provider, period: period, snapshot: providerQuota(provider),
            failed: providerQuotaError(provider) != nil, refreshing: providerRefreshing(provider),
            sourceText: providerSourceText(provider), now: now)
    }
    /// The collapsed window: 5 hours when chosen and reported, otherwise 7 days,
    /// both from the provider's own bucket. A saved 5-hour choice falls back to
    /// 7 days on an account without that window.
    func providerSelectedWindow(_ provider: AgentProvider, selection: String? = nil) -> QuotaWindow? {
        QuotaDashboardPresentation.selectedWindow(provider: provider, snapshot: providerQuota(provider),
            selection: selection ?? defaults.string(forKey: QuotaWindowSelection.defaultsKey(for: provider)))
    }
    /// The collapsed value usually shows a longer window, so the warning watches
    /// each provider's 5h window: below 20% is low and zero is exhausted. Stale,
    /// expired or failed quota never produces a live alert.
    func fiveHourAlert(_ provider: AgentProvider) -> FiveHourQuotaAlert? {
        CompactWarningPresentation.fiveHourAlert(provider: provider, snapshot: fullQuota(provider),
            failed: providerQuotaError(provider) != nil, now: now)
    }
    var selectedWindow: QuotaWindow? { providerSelectedWindow(selectedProvider) }
    var compactMetricLabel: String {
        L10n.text((defaults.string(forKey: "compactMetric").flatMap(CompactBarPresentation.Metric.init(rawValue:)) ?? .remaining).labelKey)
    }
    func compactQuotaValue(_ provider: AgentProvider, metric: String? = nil, selection: String? = nil) -> Double? {
        CompactBarPresentation.quotaValue(provider: provider, snapshot: providerQuota(provider),
            failed: providerQuotaError(provider) != nil,
            metric: (metric ?? defaults.string(forKey: "compactMetric")).flatMap(CompactBarPresentation.Metric.init(rawValue:)) ?? .remaining,
            selection: selection ?? defaults.string(forKey: QuotaWindowSelection.defaultsKey(for: provider)), now: now)
    }
    /// The percentage without its sign, for the docked strip's stacked units.
    func compactQuotaNumber(_ provider: AgentProvider, metric: String? = nil, selection: String? = nil) -> String? {
        compactQuotaValue(provider, metric: metric, selection: selection).map { "\(Int($0.rounded()))" }
    }
    func compactQuotaText(_ provider: AgentProvider, metric: String? = nil, selection: String? = nil) -> String {
        if provider == .deepseek { return deepseekCompactText }
        return compactQuotaNumber(provider, metric: metric, selection: selection).map { $0 + "%" } ?? "—"
    }
    func compactTimeRemainingNumber(_ provider: AgentProvider, selection: String? = nil) -> String? {
        CompactBarPresentation.timeRemainingNumber(provider: provider, snapshot: providerQuota(provider),
            selection: selection ?? defaults.string(forKey: QuotaWindowSelection.defaultsKey(for: provider)), now: now)
    }
    func compactTimeRemainingText(_ provider: AgentProvider, selection: String? = nil) -> String {
        compactTimeRemainingNumber(provider, selection: selection).map { $0 + "%" } ?? "—"
    }
}
