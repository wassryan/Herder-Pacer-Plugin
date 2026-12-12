import Foundation
import Darwin
import PacerCore

/// 本地会话按正在写入的文件和终端进程匹配，不使用标题或工作目录猜测。
package enum HerdrLocalCodexRoute {
    package static func agent(rollout: URL, agents: [HerdrAgent], terminalPIDs: [String: pid_t],
                              processes: [pid_t], currentProcess: pid_t = getpid(),
                              files: (pid_t) -> [URL] = CodexRolloutOwners.openFiles,
                              started: (pid_t) -> Date? = ProcessOwnership.processStartDate,
                              parent: (pid_t) -> pid_t? = ProcessOwnership.parentProcess) throws -> HerdrAgent? {
        var roots: [pid_t: (agent: HerdrAgent, started: Date)] = [:]
        for agent in agents where agent.machine?.isEmpty != false && agent.provider == .codex {
            guard let pid = terminalPIDs[agent.terminal], pid > 1, let date = started(pid) else { continue }
            // 同一进程对应多个面板时无法唯一定位，不能任选一个。
            guard roots[pid] == nil else { throw HerdrAppError.focusFailed }
            roots[pid] = (agent, date)
        }
        guard !roots.isEmpty else { return nil }
        let path = rollout.standardizedFileURL.resolvingSymlinksInPath()
        var matches: [String: HerdrAgent] = [:]
        for pid in processes.prefix(2048) where pid > 1 && pid != currentProcess {
            try Task.checkCancellation()
            guard let date = started(pid),
                  let root = ProcessOwnership.findOwner(of: pid, currentProcess: currentProcess,
                    isApplication: { roots[$0] != nil }, parent: parent),
                  let terminal = roots[root],
                  files(pid).prefix(4096).contains(where: { $0.standardizedFileURL.resolvingSymlinksInPath() == path }),
                  started(pid) == date, started(root) == terminal.started else { continue }
            // 再核对父链，避免扫描期间进程退出或被另一终端接管。
            guard ProcessOwnership.findOwner(of: pid, currentProcess: currentProcess,
                isApplication: { roots[$0] != nil }, parent: parent) == root else { continue }
            matches[terminal.agent.id] = terminal.agent
        }
        guard matches.count <= 1 else { throw HerdrAppError.focusFailed }
        return matches.values.first
    }
}
