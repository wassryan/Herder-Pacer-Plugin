import AppKit
import Combine
import PacerMacSupport

@MainActor
final class HerdrMonitor: ObservableObject {
    @Published private(set) var agents: [HerdrAgent] = []
    @Published private(set) var connected = false
    @Published private(set) var discovered = false
    private(set) var connectionRevision = 0
    var onUpdate: (([HerdrAgent], Bool) -> Void)?
    private var polling: Task<Void, Never>?
    private var generation = 0
    private let read: @Sendable (String) throws -> [HerdrAgent]
    private let wait: @MainActor () async throws -> Void

    init(read: @escaping @Sendable (String) throws -> [HerdrAgent] = {
        try HerdrAppClient.read(socketPath: $0)
    }, wait: @escaping @MainActor () async throws -> Void = {
        try await Task.sleep(for: .seconds(2))
    }) {
        self.read = read
        self.wait = wait
    }

    private actor ReadChannel {
        static let shared = ReadChannel()

        func read(path: String, using read: @Sendable (String) throws -> [HerdrAgent]) -> Result<[HerdrAgent], Error> {
            Result {
                try Task.checkCancellation()
                return try read(path)
            }
        }
    }

    func start() {
        guard polling == nil else { return }
        generation += 1
        let ticket = generation
        let path = HerdrAppClient.socketPath()
        discovered = discovered || FileManager.default.fileExists(atPath: path)
            || NSWorkspace.shared.urlForApplication(withBundleIdentifier: "dev.herdr.app") != nil
        let read = self.read
        let wait = self.wait
        polling = Task(priority: .utility) { [weak self] in
            while !Task.isCancelled {
                guard self != nil else { return }
                let result = await ReadChannel.shared.read(path: path, using: read)
                guard !Task.isCancelled, self?.generation == ticket else { return }
                self?.receive(result, path: path)
                do { try await wait() } catch { return }
            }
        }
    }

    private func receive(_ result: Result<[HerdrAgent], Error>, path: String) {
        let previousAgents = agents
        let wasConnected = connected
        switch result {
        case .success(let agents):
            if self.agents != agents { self.agents = agents }
            connected = true
            discovered = true
        case .failure:
            connected = false
            if FileManager.default.fileExists(atPath: path) { discovered = true }
        }
        if connected != wasConnected { connectionRevision += 1 }
        if agents != previousAgents || connected != wasConnected { onUpdate?(agents, connected) }
    }

    func canOpen(_ agent: HerdrAgent) -> Bool {
        connected && agents.contains { $0.id == agent.id && $0.terminal == agent.terminal && $0.app == agent.app }
    }

    deinit {
        polling?.cancel()
    }

    func stop() {
        generation += 1
        polling?.cancel()
        polling = nil
        if connected { connectionRevision += 1 }
        connected = false
        onUpdate?(agents, false)
    }
}
