import Foundation
import PacerCore

extension IslandModel {
    var ownedWork: ApplicationWorkRegistry { get { lifecycle.work } set { lifecycle.work = newValue } }
    func launchOwnedWork(_ key: ApplicationWorkRegistry.Key, operation: @escaping @MainActor (ApplicationWorkRegistry.Ticket) async -> Void) {
        let version = key.provider.map(lifecycle.version) ?? lifecycle.revision
        let ticket = ownedWork.begin(key, version: version)
        let task = Task { @MainActor [weak self] in
            defer { self?.ownedWork.finish(ticket) }
            await operation(ticket)
        }
        ownedWork.attach(task, to: ticket)
    }
    func cancelOwnedWork(_ key: ApplicationWorkRegistry.Key) { ownedWork.cancel(key) }

    func sourceGeneration(for provider: AgentProvider) -> Int { Int(lifecycle.version(provider)) }
}
