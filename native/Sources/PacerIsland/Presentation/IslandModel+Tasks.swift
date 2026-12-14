import SwiftUI
import PacerCore

extension IslandModel {
    var taskGroups: [ActivityTaskGroup] { activityState.taskGroups() }
    func taskGroup(for activity: SessionActivity) -> ActivityTaskGroup? { taskGroups.first { $0.primary.id == activity.canonicalized().id } }
    var overview: ActivityOverview { activityState.overview(at: now) }
    var running: [SessionActivity] { overview.running }
    var waiting: [SessionActivity] { overview.waiting }
    var taskPresentation: ActivityTaskPresentation {
        activityState.presentation(at: now, options: taskPresentationOptions(for: activities))
    }
    var visibleActivities: [SessionActivity] { taskPresentation.visibleActivities }
    var completedRetention: TimeInterval {
        let minutes = defaults.object(forKey: "completedRetentionMinutes") as? Int ?? 30
        return Double([0, 5, 15, 30, 60, 240].contains(minutes) ? minutes : 30) * 60
    }
    var pendingCompletions: [SessionActivity] { taskPresentation.pendingCompletions }
    var pendingInputRequests: [PendingAttentionRequest] { attentionRequests }
    var headerStatus: String { compactTaskContext.headerStatusText(language: L10n.language) }
    var headerDisplayStatus: String { compactTaskContext.statusText(language: L10n.language) }
    func headerActivity(singleTask: ActivityBadgeSingleTask? = nil) -> HeaderActivity {
        taskPresentation.header(singleTask: singleTask ?? ActivityBadgeSingleTask(defaults: defaults), symbol: StatusSymbols.symbol)
    }
    var taskAccent: Color { Color(red: 0.56, green: 0.84, blue: 0.79) }
    func attentionKind(for activity: SessionActivity) -> PendingAttentionRequest.Kind? {
        taskPresentation.attentionKind(for: activity)
    }
    var headerRateText: String? { rate == nil ? nil : compactComponent(.tps).text }
    func isUnreadCompletion(_ activity: SessionActivity) -> Bool { taskGroup(for: activity)?.isRunning != true && completionInbox.isUnread(activity) }
    private var readableCompletions: [SessionActivity] { taskPresentation.readableCompletions }
    var canMarkAllRead: Bool { !readableCompletions.isEmpty }
    func markAllRead() {
        guard activityState.markAllRead(at: now) else { return }
        applyActivityUpdate(activityState.update())
        onLayoutChange?()
    }
    func openCompletionOrPin() {
        if let request = pendingInputRequests.first, canOpen(request.activity) { open(request.activity) }
        else if let activity = pendingCompletions.first, canOpen(activity) { open(activity) }
        else { togglePin() }
    }
    var rate: Double? { overview.displayedRate }
    var rateIsFresh: Bool { overview.rateIsFresh }
}
