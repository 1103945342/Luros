import LurosCore
import LurosProtocol
import Foundation

/// Team operations authenticate the caller before reading its payload's target.
/// Team roles govern the shared record, never the member's execution permissions.
enum AgentTeamHandler {
    static func identity(_ request: HostRequest, session: String, host: SessionHost) async throws -> (String?, String?) {
        if case let .worker(.agent, caller?) = request.caller {
            guard caller == session, let entry = await AgentSessionTable.shared.entry(caller),
                  let task = await host.registry.record(entry.task.taskID), !task.state.isTerminal else {
                throw LurosError(.denied, "Use your own authenticated session for team operations.")
            }
            return (UUID(uuidString: entry.project.id) == nil ? nil : entry.project.id, caller)
        }
        guard request.caller == .app else { throw LurosError(.denied, "Only the reader or an agent session uses teams.") }
        if let entry = await AgentSessionTable.shared.entry(session) { return (UUID(uuidString: entry.project.id) == nil ? nil : entry.project.id, nil) }
        return (try await host.teams.project(for: session), nil)
    }
    static func handle(_ request: HostRequest, host: SessionHost) async -> HostReply {
        do {
            switch request.operation {
            case .agentTeamRead:
                let read = try request.decode(AgentTeamReadRequest.self)
                let (project, _) = try await identity(request, session: read.sessionID, host: host)
                guard let project else { return (.success(request.requestID, AgentTeamResponse(team: nil)), []) }
                let deadline = ContinuousClock.now.advanced(by: .milliseconds(min(25000, max(0, read.waitMilliseconds))))
                while let revision = read.afterRevision,
                      !(try await host.teams.hasUnreadMessages(project: project, session: read.sessionID, after: read.afterMessageSequence)),
                      try await host.teams.revision(project: project, session: read.sessionID) == revision,
                      ContinuousClock.now < deadline {
                    try await Task.sleep(for: .milliseconds(250))
                }
                var team = try await host.teams.read(project: project, session: read.sessionID)
                let allMessages = team?.messages ?? []
                let page: [AgentTeam.Message]
                if let after = read.afterMessageSequence {
                    page = Array(allMessages.filter { $0.sequence > after }.prefix(64))
                } else if let before = read.beforeMessageSequence {
                    page = Array(allMessages.filter { $0.sequence < before }.suffix(64))
                } else { page = Array(allMessages.suffix(64)) }
                team?.messages = page
                let earlier = page.first.map { first in allMessages.first.map { $0.sequence < first.sequence } ?? false } ?? false
                let more = page.last.map { last in allMessages.last.map { $0.sequence > last.sequence } ?? false } ?? false
                return (.success(request.requestID, AgentTeamResponse(team: team, messagesHaveEarlier: earlier, messagesHaveMore: more, receipts: allMessages.map(AgentTeamReceipt.init))), [])
            case .agentTeamUpdate:
                var update = try request.decode(AgentTeamUpdateRequest.self)
                let (project, sender) = try await identity(request, session: update.sessionID, host: host)
                guard let project, let sender else { throw LurosError(.denied, "Describe task changes to the team leader in the conversation.") }
                let projectRoot = try AgentProjects.resolve(home: host.home, projectID: project, projectName: nil).path
                if let files = update.files { update.files = try files.map { try relativePath($0, inside: projectRoot) } }
                if var outputs = update.outputs {
                    for index in outputs.indices {
                        if let id = outputs[index].artifactID {
                            guard let artifact = await host.artifacts.artifact(id), artifact.projectID == project else {
                                throw LurosError(.denied, "An output artifact must belong to this project.")
                            }
                            let path = BootstrapRootPath.rebased(artifact.path, onto: host.dataFolder.root.path)
                            outputs[index].path = try relativePath(path, inside: host.dataFolder.root.path)
                            outputs[index].root = .data
                        } else {
                            outputs[index].root = .project
                            if let path = outputs[index].path { outputs[index].path = try relativePath(path, inside: projectRoot) }
                        }
                    }
                    update.outputs = outputs
                }
                // Check IDs are actual successful host tasks of this project, not prose.
                for id in update.checks ?? [] {
                    let artifactReceipt = await host.artifacts.belongsToProject(buildID: id, projectID: project)
                    guard let check = await host.registry.record(TaskID(id)), check.state == .succeeded,
                          check.resume?["request"]?["projectID"]?.stringValue == project || artifactReceipt else {
                        throw LurosError(.badRequest, "A check must name a successful host task of this project; list other checks as unverified.")
                    }
                }
                let team = try await host.teams.update(project: project, caller: sender, request: update)
                let failures = await flush(project: project, session: update.sessionID, host: host)
                return (.success(request.requestID, AgentTeamResponse(team: team, deliveryFailures: failures)), [])
            case .agentTeamMessage:
                let message = try request.decode(AgentTeamMessageRequest.self)
                let (project, sender) = try await identity(request, session: message.sessionID, host: host)
                guard let project else { throw LurosError(.notFound, "No team belongs to this conversation.") }
                let team = try await host.teams.post(project: project, session: message.sessionID, sender: sender, request: message)
                if sender == nil { try await host.teams.readerInput(project: project, session: message.sessionID) }
                let failures = await flush(project: project, session: message.sessionID, host: host)
                return (.success(request.requestID, AgentTeamResponse(team: team, deliveryFailures: failures)), [])
            case .agentTeamControl:
                let control = try request.decode(AgentTeamControlRequest.self)
                let (project, sender) = try await identity(request, session: control.sessionID, host: host)
                guard let project, let previous = try await host.teams.read(project: project, session: control.sessionID) else {
                    throw LurosError(.notFound, "No team belongs to this conversation.")
                }
                if let sender {
                    guard sender == previous.leaderSessionID else { throw LurosError(.denied, "Ask the team leader to coordinate execution.") }
                    if control.action == .resume, !(try await host.teams.mayResume(project: project, session: sender)) {
                        throw LurosError(.denied, "A stopped team resumes only after explicit reader input, never because a report arrived.")
                    }
                }
                let team = try await host.teams.control(project: project, session: control.sessionID, action: control.action, member: control.memberSessionID)
                var failures: [String] = []
                if control.action == .stop {
                    let targets = control.memberSessionID.map { [$0] } ?? (team.members.map(\.sessionID) + [team.leaderSessionID])
                    for target in targets {
                        // Abort the leader last. The durable pause already exists;
                        // cancelling this tool's own run must not leave it executing.
                        let stop = HostRequest(request: try WireRequest(AgentAbortRequest(sessionID: target)), descriptors: [], caller: .app, trustedTeamRevision: team.revision)
                        let reply = await AgentHandler.handle(stop, host: host)
                        if case let .failure(error) = reply.0.result, error.code != .notFound { failures.append(target + ": " + error.message) }
                    }
                } else {
                    let targets = control.memberSessionID.map { [$0] } ?? ([team.leaderSessionID] + team.members.filter { !$0.paused }.map(\.sessionID))
                    for target in targets where !(team.retiredSessionIDs ?? []).contains(target) {
                        do {
                            let worker = try await receiver(project: project, session: target, team: team, host: host)
                            let (reply, _) = try await worker.call(WireRequest(AgentQueueRequest(sessionID: target, action: .resume, teamRevision: team.revision)), descriptors: [])
                            _ = try reply.result.get()
                        } catch { failures.append(target + ": " + String(describing: error)) }
                    }
                    failures += await flush(project: project, session: control.sessionID, host: host)
                }
                return (.success(request.requestID, AgentTeamResponse(team: team, deliveryFailures: failures)), [])
            default: return request.fail(LurosError(.badRequest, "Not a team operation."))
            }
        } catch { return request.fail(error) }
    }
    /// Existing components resolve first; missing final components remain relative.
    private static func relativePath(_ path: String, inside root: String) throws -> String {
        guard !CanonicalPath.containsNUL(path), let realRoot = CanonicalPath.resolve(root) else {
            throw LurosError(.badRequest, "Invalid project path.")
        }
        if !path.hasPrefix("/"), !AgentDelegationBrief.validRelativePath(path) { throw LurosError(.badRequest, "Invalid relative path.") }
        var candidate = path.hasPrefix("/") ? path : (realRoot as NSString).appendingPathComponent(path)
        var suffix: [String] = []
        while CanonicalPath.resolve(candidate) == nil {
            let next = (candidate as NSString).deletingLastPathComponent
            guard next != candidate, !next.isEmpty else { throw LurosError(.badRequest, "The path cannot be resolved.") }
            suffix.insert((candidate as NSString).lastPathComponent, at: 0)
            candidate = next
        }
        guard let resolved = CanonicalPath.resolve(candidate), CanonicalPath.isCanonical(resolved, inside: realRoot) else {
            throw LurosError(.denied, "The output path leaves its allowed root.")
        }
        let relative = Array(CanonicalPath.components(resolved).dropFirst(CanonicalPath.components(realRoot).count)).map(String.init) + suffix
        guard !relative.isEmpty else { throw LurosError(.badRequest, "Name a project entry, not its root.") }
        return relative.joined(separator: "/")
    }

    private static func receiver(project: String, session: String, team: AgentTeam, host: SessionHost) async throws -> WorkerProcess {
        let existing = await host.workers.existing(.agent, instance: session)
        if let existing, !existing.channel.isClosed { return existing }
        guard var open = try await host.teams.openRequest(project: project, session: session) else {
            throw LurosError(.unavailable, "Waiting for the conversation to reopen.")
        }
        if let leader = await AgentSessionTable.shared.entry(team.leaderSessionID) { open.approvalMode = leader.mode }
        else if let leader = try await host.teams.openRequest(project: project, session: team.leaderSessionID) { open.approvalMode = leader.approvalMode }
        let reopening = HostRequest(request: try WireRequest(open), descriptors: [], caller: .app)
        let reply = await AgentHandler.handle(reopening, host: host)
        _ = try reply.0.result.get()
        guard let worker = await host.workers.existing(.agent, instance: session), !worker.channel.isClosed else {
            throw LurosError(.unavailable, "Waiting for the conversation to reopen.")
        }
        // Team delivery only reaches an active, unpaused receiver. A failure's
        // worker queue may resume here; a user stop is checked again by flush.
        if let current = try await host.teams.read(project: project, session: session), current.state == .active,
           current.members.first(where: { $0.sessionID == session })?.paused != true {
            let (reply, _) = try await worker.call(WireRequest(AgentQueueRequest(sessionID: session, action: .resume, teamRevision: current.revision)), descriptors: [])
            _ = try reply.result.get()
        }
        return worker
    }

    /// Persisted envelopes retry with the same receiver message ID. A stopped
    /// receiver keeps its queue paused even when durable enqueue succeeds.
    static func flush(project: String, session: String, host: SessionHost) async -> [String] {
        do {
            let envelopes = try await host.teams.pending(project: project, session: session)
            var failures: [String] = []
            for envelope in envelopes {
                guard let team = try await host.teams.read(project: project, session: session), team.state == .active,
                      team.members.first(where: { $0.sessionID == envelope.recipient })?.paused != true else { continue }
                let worker: WorkerProcess
                do { worker = try await receiver(project: project, session: envelope.recipient, team: team, host: host) }
                catch { failures.append(envelope.recipient + ": " + String(describing: error)); continue }
                guard try await host.teams.pending(project: project, session: session).contains(where: { $0.id == envelope.id && $0.recipient == envelope.recipient }),
                      let current = try await host.teams.read(project: project, session: session), current.state == .active else { continue }
                let prompt = AgentPromptRequest(sessionID: envelope.recipient, text: envelope.text,
                    messageID: envelope.id, fromSessionID: envelope.sender, delivery: .steer, teamRevision: current.revision)
                do {
                    // A new assignment is the leader's recovery attempt. Resume
                    // failure-paused queues, while reader-paused members remain
                    // excluded and the worker rejects an older control revision.
                    if current.workItems.contains(where: { $0.state == .working && $0.attempts.last?.messageID == envelope.id }) {
                        let resume = AgentQueueRequest(sessionID: envelope.recipient, action: .resume, teamRevision: current.revision)
                        let (reply, _) = try await worker.call(WireRequest(resume), descriptors: [])
                        _ = try reply.result.get()
                    }
                    let (reply, _) = try await worker.call(WireRequest(prompt), descriptors: [])
                    _ = try reply.result.get()
                    try await host.teams.acknowledge(project: project, session: session, envelope: envelope)
                } catch { failures.append(envelope.recipient + ": " + String(describing: error)) }
            }
            if !failures.isEmpty {
                await AgentTeamDeliveryRetry.shared.schedule(project: project, session: session, host: host)
            }
            return failures
        } catch { return [String(describing: error)] }
    }
}

/// Retry transient receiver failures without busy polling or changing message
/// identity. Persistent failures stay visible and durable for the next input.
private actor AgentTeamDeliveryRetry {
    static let shared = AgentTeamDeliveryRetry()
    private var tasks: [String: Task<Void, Never>] = [:]
    func schedule(project: String, session: String, host: SessionHost) {
        let key = project + ":" + session
        guard tasks[key] == nil else { return }
        tasks[key] = Task {
            for seconds in [1, 2, 4, 8, 16] {
                do {
                    try await Task.sleep(for: .seconds(seconds))
                    guard let team = try await host.teams.read(project: project, session: session), team.state == .active,
                          try await host.teams.hasPending(project: project, session: session) else { break }
                    if await AgentTeamHandler.flush(project: project, session: session, host: host).isEmpty { break }
                } catch { break }
            }
            self.finished(key)
        }
    }
    private func finished(_ key: String) { tasks[key] = nil }
}
