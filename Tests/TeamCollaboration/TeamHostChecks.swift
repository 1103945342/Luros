import Foundation
import LurosCore
import LurosProtocol

// Test doubles stop at the authenticated host and worker transport boundary.
// The team handler and persistent store compiled by this test are production.
enum Caller: Sendable, Equatable { case app, worker(WorkerRole, instance: String?) }
typealias HostReply = (WireReply, [OwnedDescriptor])
struct HostRequest: Sendable {
    var request: WireRequest
    var descriptors: [OwnedDescriptor]
    var caller: Caller
    var trustedTeamRevision: UInt64? = nil
    var operation: AppOperation { request.operation }
    var requestID: String { request.requestID }
    func decode<R: OperationRequest>(_ type: R.Type) throws -> R { try request.decode(type) }
    func fail(_ error: Error) -> HostReply { (.failure(requestID, (error as? LurosError) ?? LurosError(.internal, String(describing: error))), []) }
}
struct ResolvedProject: Sendable { var id: String; var path: String }
enum AgentProjects {
    static func resolve(home: String, projectID: String?, projectName: String?) throws -> ResolvedProject {
        ResolvedProject(id: projectID!, path: home + "/project")
    }
}
actor AgentSessionTable {
    struct Entry: Sendable { var project: ResolvedProject; var mode: ApprovalMode; var task: TaskHandle }
    static let shared = AgentSessionTable()
    var entries: [String: Entry] = [:]
    func entry(_ id: String) -> Entry? { entries[id] }
    func add(_ id: String, project: String, task: TaskHandle) { entries[id] = .init(project: .init(id: project, path: ""), mode: .full, task: task) }
}
actor TeamRegistryStub {
    struct Record: Sendable { var state: TaskState; var resume: JSONValue? }
    var records: [TaskID: Record] = [:]
    func record(_ id: TaskID) -> Record? { records[id] }
    func set(_ id: TaskID, state: TaskState, project: String?) {
        records[id] = Record(state: state, resume: project.map { .object(["request": .object(["projectID": .string($0)])]) })
    }
}
actor TeamArtifactsStub {
    struct Artifact: Sendable { var projectID: String; var path: String }
    func artifact(_ id: String) -> Artifact? { nil }
    func belongsToProject(buildID: String, projectID: String) -> Bool { false }
}
final class TeamChannelStub: @unchecked Sendable { let isClosed = false }
final class WorkerProcess: @unchecked Sendable {
    let channel = TeamChannelStub()
    private let lock = NSLock()
    private var prompts: [UUID] = []
    func call(_ request: WireRequest, descriptors: [OwnedDescriptor]) async throws -> HostReply {
        if request.operation == .agentPrompt {
            let prompt = try request.decode(AgentPromptRequest.self)
            if let id = prompt.messageID { append(id) }
        }
        return (.success(request.requestID, Acknowledged()), [])
    }
    private func append(_ id: UUID) { lock.lock(); defer { lock.unlock() }; prompts.append(id) }
    func received() -> [UUID] { lock.lock(); defer { lock.unlock() }; return prompts }
}
actor TeamWorkersStub {
    var workers: [String: WorkerProcess] = [:]
    func existing(_ role: WorkerRole, instance: String) -> WorkerProcess? { workers[instance] }
    func add(_ id: String, worker: WorkerProcess) { workers[id] = worker }
}
final class SessionHost: @unchecked Sendable {
    let teams: AgentTeamStore
    let home: String
    let dataFolder: DataFolder
    let registry = TeamRegistryStub()
    let artifacts = TeamArtifactsStub()
    let workers = TeamWorkersStub()
    init(root: URL) { home = root.path; dataFolder = DataFolder(root: root); teams = AgentTeamStore(directory: root.appendingPathComponent("teams")) }
}
enum AgentHandler {
    static func handle(_ request: HostRequest, host: SessionHost) async -> HostReply {
        if request.operation == .agentOpen {
            do {
                let open = try request.decode(AgentOpenRequest.self)
                await host.workers.add(open.sessionID!, worker: WorkerProcess())
                return (.success(request.requestID, Acknowledged()), [])
            } catch { return request.fail(error) }
        }
        return (.success(request.requestID, Acknowledged()), [])
    }
}

@main
struct TeamHostChecks {
    static func check(_ condition: Bool, _ message: String) {
        guard condition else { fatalError(message) }
    }
    static func main() async throws {
        let root = URL(fileURLWithPath: CommandLine.arguments[1]).appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("project"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let host = SessionHost(root: root)
        let project = UUID().uuidString, leader = UUID().uuidString, member = UUID().uuidString
        let task = TaskHandle(taskID: TaskID(UUID().uuidString), kind: .agent)
        await host.registry.set(task.taskID, state: .running, project: project)
        await AgentSessionTable.shared.add(leader, project: project, task: task)
        await AgentSessionTable.shared.add(member, project: project, task: task)
        _ = try await host.teams.create(project: project, leader: leader, objective: "Verify host integration")
        try await host.teams.addMember(project: project, leader: leader, child: member, name: "Member", responsibility: "Inspect")
        let worker = WorkerProcess()
        await host.workers.add(member, worker: worker)
        func call<R: OperationRequest>(_ value: R, caller: Caller = .app) async throws -> WireReply {
            await AgentTeamHandler.handle(HostRequest(request: try WireRequest(value), descriptors: [], caller: caller), host: host).0
        }
        let spoofed = try await call(AgentTeamReadRequest(sessionID: leader), caller: .worker(.agent, instance: member))
        if case .success = spoofed.result { fatalError("A member impersonated its leader") }
        let publicMessage = AgentTeamMessageRequest(sessionID: leader, text: "Review this", recipients: [member])
        _ = try (await call(publicMessage)).result.get()
        _ = try (await call(publicMessage)).result.get()
        check(worker.received() == [publicMessage.messageID], "Transport retries must not enqueue a duplicate")
        for number in 0..<70 {
            _ = try await host.teams.post(project: project, session: leader, sender: leader,
                request: .init(sessionID: leader, text: "History \(number)", recipients: [leader]))
        }
        let page = try JSONCoding.decode(AgentTeamResponse.self, from: (await call(AgentTeamReadRequest(sessionID: leader, afterMessageSequence: 0))).result.get())
        check(page.team?.messages.count == 64 && page.messagesHaveMore, "Public history must be paged without dropping its cursor")
        let next = try JSONCoding.decode(AgentTeamResponse.self, from: (await call(AgentTeamReadRequest(sessionID: leader, afterMessageSequence: 64))).result.get())
        check(next.team?.messages.count == 7 && !next.messagesHaveMore, "The next history page must include every remaining message")
        var update = AgentTeamUpdateRequest(sessionID: leader, action: .task,
            expectedRevision: try await host.teams.read(project: project, session: leader)!.revision, text: "Confined output")
        update.files = ["../outside.swift"]
        let escaped = try await call(update, caller: .worker(.agent, instance: leader))
        if case .success = escaped.result { fatalError("An invalid coordination path was recorded") }
        update.files = ["Future/File.swift"]
        let allowed = try await call(update, caller: .worker(.agent, instance: leader))
        _ = try allowed.result.get()
        _ = try (await call(AgentTeamControlRequest(sessionID: leader, action: .stop))).result.get()
        let resume = try await call(AgentTeamControlRequest(sessionID: leader, action: .resume), caller: .worker(.agent, instance: leader))
        if case .success = resume.result { fatalError("A report resumed a user-stopped team") }
        await host.registry.set(task.taskID, state: .succeeded, project: project)
        let ended = try await call(AgentTeamReadRequest(sessionID: member), caller: .worker(.agent, instance: member))
        if case .success = ended.result { fatalError("A terminal worker retained team execution authority") }
        print("ok: authenticated team handler, durable transport dedupe, paging, canonical paths and explicit resume")
    }
}
