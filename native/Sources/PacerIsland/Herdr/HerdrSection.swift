import SwiftUI
import PacerCore
import PacerMacSupport

struct HerdrRowPresentation {
    let title: String
    let location: String?

    init(_ agent: HerdrAgent, hideProjects: Bool) {
        // 断连时仍展示上次快照，标题和位置都可能包含项目名。
        title = hideProjects ? L10n.text("activity.hidden_name") : agent.displayTitle
        location = hideProjects ? nil : "\(agent.machine ?? L10n.text("herdr.local")) · \(agent.space) · \(agent.tab) · \(agent.terminal)"
    }
}

struct HerdrSection: View {
    @ObservedObject var model: IslandModel
    @ObservedObject var monitor: HerdrMonitor

    var body: some View {
        if monitor.discovered {
            Hairline().padding(.horizontal, IslandMetrics.rowInset).padding(.vertical, 10)
            VStack(alignment: .leading, spacing: 6) {
                IslandSectionHeader(title: "Herdr", detail: monitor.connected ? "\(monitor.agents.count)" : L10n.text("herdr.disconnected")) {
                    EmptyView()
                }
                if !monitor.connected {
                    Text(L10n.text("herdr.offline"))
                        .font(.system(size: 11)).foregroundStyle(PacerPalette.attention)
                        .fixedSize(horizontal: false, vertical: true)
                } else if monitor.agents.isEmpty {
                    Text(L10n.text("herdr.empty")).font(.system(size: 12)).foregroundStyle(PacerPalette.secondary)
                }
                if let error = model.herdrNavigationError {
                    Text(error).font(.system(size: 11)).foregroundStyle(PacerPalette.attention)
                        .fixedSize(horizontal: false, vertical: true)
                }
                ForEach(monitor.agents) { agent in
                    let row = HerdrRowPresentation(agent, hideProjects: model.hideProjects)
                    Button { model.openHerdrAgent(agent) } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 8) {
                                Circle().fill(tint(agent.status)).frame(width: 6, height: 6)
                                Text(agent.app ?? "Agent").font(.system(size: 12, weight: .semibold))
                                Text(row.title).font(.system(size: 12)).lineLimit(1)
                                Spacer(minLength: 4)
                                Text(monitor.connected ? L10n.text("herdr.status.\(agent.status.rawValue)") : L10n.text("herdr.stale"))
                                    .font(.system(size: 11)).foregroundStyle(monitor.connected ? tint(agent.status) : PacerPalette.secondary)
                                if model.openingHerdrAgentIDs.contains(agent.id) {
                                    ProgressView().controlSize(.mini)
                                } else {
                                    Image(systemName: "arrow.up.right.square").font(.system(size: 10)).foregroundStyle(PacerPalette.secondary)
                                }
                            }
                            if let location = row.location {
                                Text(location).font(.system(size: 10)).foregroundStyle(PacerPalette.secondary).lineLimit(1)
                            }
                        }
                        .opacity(monitor.connected ? 1 : 0.5)
                        .padding(.vertical, 4)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(!monitor.canOpen(agent) || model.openingHerdrAgentIDs.contains(agent.id))
                    .help(L10n.text("herdr.open_help") + "\n" + L10n.text("herdr.status_help"))
                }
            }
            .padding(.horizontal, IslandMetrics.rowInset)
        }
    }

    private func tint(_ status: HerdrAgent.Status) -> Color {
        guard monitor.connected else { return PacerPalette.secondary }
        switch status {
        case .working: return .blue
        case .blocked: return PacerPalette.attention
        case .done: return .green
        case .idle, .unknown: return PacerPalette.secondary
        }
    }
}
