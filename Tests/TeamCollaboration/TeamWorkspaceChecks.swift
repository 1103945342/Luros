import Darwin
import Foundation
import LurosCore
import LurosProtocol

private struct CheckFailure: Error { var message: String }
private func check(_ value: Bool, _ message: String) throws {
    if !value { throw CheckFailure(message: message) }
}
private func rejects(_ body: () async throws -> Void) async throws {
    do { try await body() } catch { return }
    throw CheckFailure(message: "Expected the operation to be refused")
}

@main
struct TeamWorkspaceChecks {
    static func main() async {
        do { try await run(); print("ok: persistent team lifecycle, delivery, pauses, recovery and project coordination") }
        catch { fputs("team workspace check failed: \(error)\n", stderr); exit(1) }
    }
    static func run() async throws {
        let root = URL(fileURLWithPath: CommandLine.arguments[1]).appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let directory = root.appendingPathComponent("teams")
        let project = UUID().uuidString, leader = UUID().uuidString
        let member = UUID().uuidString, second = UUID().uuidString
        let store = AgentTeamStore(directory: directory)
        let created = try await store.create(project: project, leader: leader, objective: "Deliver a checked change")
        try check(created.id != leader, "Team identity must be independent of the leader")
        try await rejects { _ = try await store.create(project: project, leader: UUID().uuidString, objective: "Conflicting team") }
        try await store.addMember(project: project, leader: leader, child: member, name: "Investigator", responsibility: "Find the cause")
        try await store.addMember(project: project, leader: leader, child: second, name: "Reviewer", responsibility: "Check the result")
        try await rejects { _ = try await store.create(project: project, leader: member, objective: "Nested team") }
        func apply(_ action: AgentTeamUpdateRequest.Action, caller: String? = nil, task: String? = nil,
                   target: String? = nil, text: String = "", files: [String]? = nil) async throws -> AgentTeam {
            let session = caller ?? leader
            let team = try await store.read(project: project, session: session)!
            var request = AgentTeamUpdateRequest(sessionID: session, action: action, expectedRevision: team.revision,
                workItemID: task, memberSessionID: target, text: text)
            request.files = files
            if action == .task { request.acceptance = ["Run the fixture"] }
            return try await store.update(project: project, caller: session, request: request)
        }
        var team = try await apply(.task, text: "Investigate", files: ["Source.swift"])
        let task = team.workItems.last!.id
        try check(task != member && task != created.id, "Tasks must have independent identities")
        team = try await apply(.assign, task: task, target: member)
        try check(team.workItems[0].attempts.count == 1, "Assignment records an attempt")
        try await rejects { _ = try await apply(.accept, caller: member, task: task) }
        team = try await apply(.task, text: "Overlapping work", files: ["Source.swift"])
        let overlap = team.workItems.last!.id
        try await rejects { _ = try await apply(.assign, task: overlap, target: second) }
        try await store.observed(project: project, session: member, task: "worker-one",
            event: TaskEvent(seq: EventSeq(1), kind: "finished", payload: .object(["reason": .string("completed"), "historical": .bool(true)])))
        try check(try await store.read(project: project, session: leader)?.workItems[0].state == .working,
                  "Historical replay never closes a new assignment")
        try await store.observed(project: project, session: member, task: "worker-one",
            event: TaskEvent(seq: EventSeq(2), kind: "finished", payload: .object(["reason": .string("completed")])))
        try check(try await store.read(project: project, session: leader)?.workItems[0].state == .working,
                  "An old turn ending before taking the assignment is not a result")
        let assignmentID = team.workItems[0].attempts[0].messageID
        try await store.observed(project: project, session: member, task: "worker-one",
            event: TaskEvent(seq: EventSeq(3), kind: "prompt", payload: .object(["id": .string(assignmentID.uuidString)])))
        try await store.observed(project: project, session: member, task: "worker-one",
            event: TaskEvent(seq: EventSeq(4), kind: "finished", payload: .object(["reason": .string("completed")])))
        team = try await store.read(project: project, session: leader)!
        try check(team.workItems[0].state == .review, "A completed turn requests review, never accepts work")
        _ = try await apply(.accept, task: task)
        _ = try await apply(.assign, task: overlap, target: second)
        _ = try await store.control(project: project, session: leader, action: .stop, member: second)
        try await store.observed(project: project, session: second, task: "stopped-worker",
            event: TaskEvent(seq: EventSeq(1), kind: "finished", payload: .object(["reason": .string("aborted")])))
        try await rejects { _ = try await apply(.assign, task: overlap, target: member) }
        try check(!(try await store.mayResume(project: project, session: leader)), "A stop revokes stale reader continuation")
        try await store.readerInput(project: project, session: leader)
        try check(try await store.mayResume(project: project, session: leader), "A fresh reader message permits explicit continuation")
        _ = try await store.control(project: project, session: leader, action: .resume, member: second)
        try check(!(try await store.mayResume(project: project, session: leader)), "Continuation is consumed")
        let message = AgentTeamMessageRequest(sessionID: leader, text: "Please review", recipients: [second])
        _ = try await store.post(project: project, session: leader, sender: leader, request: message)
        _ = try await store.post(project: project, session: leader, sender: leader, request: message)
        team = try await store.read(project: project, session: leader)!
        try check(team.messages.count == 1, "A retry preserves the same public message")
        let envelope = try await store.pending(project: project, session: leader).first { $0.id == message.messageID }!
        try await store.acknowledge(project: project, session: leader, envelope: envelope)
        team = try await store.read(project: project, session: leader)!
        try check(team.messages[0].enqueuedRecipients == [second], "Enqueue is recorded separately")
        try check(team.messages[0].receivedRecipients == nil, "Enqueue is not proof of receipt")
        try await store.observed(project: project, session: second, task: "worker-two",
            event: TaskEvent(seq: EventSeq(1), kind: "prompt", payload: .object(["id": .string(message.messageID.uuidString)])))
        team = try await store.read(project: project, session: leader)!
        try check(team.messages[0].receivedRecipients == [second], "Host events establish actual receipt")
        try await store.observed(project: project, session: second, task: "worker-two",
            event: TaskEvent(seq: EventSeq(2), kind: "approvalRequested", payload: .object(["approvalID": .string("approval"), "reason": .string("A reader decision")])) )
        team = try await store.read(project: project, session: leader)!
        try check(team.attention?.count == 1, "Pending decisions appear in the shared overview")
        _ = try await store.control(project: project, session: leader, action: .stop, member: nil)
        try check(try await store.pending(project: project, session: leader).isEmpty, "Paused teams do not deliver queued work")
        let restored = AgentTeamStore(directory: directory)
        team = try await restored.read(project: project, session: leader)!
        try check(team.state == .paused && team.members.count == 2, "Restart preserves members, tasks and pauses")
        _ = try await restored.control(project: project, session: leader, action: .resume, member: nil)
        try await restored.recover()
        team = try await restored.read(project: project, session: leader)!
        try check(team.state == .paused && team.workItems[1].state == .blocked, "Host recovery records interruption without inventing success")
        let before = try Data(contentsOf: directory.appendingPathComponent(project).appendingPathComponent(team.id + ".json"))
        let failing = AgentTeamStore(directory: directory, writer: { _, _ in throw CheckFailure(message: "Injected disk failure") })
        try await rejects { _ = try await failing.control(project: project, session: leader, action: .resume, member: nil) }
        let after = try Data(contentsOf: directory.appendingPathComponent(project).appendingPathComponent(team.id + ".json"))
        try check(before == after, "A failed save preserves the prior durable state")
        // Deleted receivers remain historical across restart and cannot be
        // resurrected by outbox delivery or reassignment.
        try await restored.retire(project: project, session: second)
        let retired = AgentTeamStore(directory: directory)
        try check(try await retired.read(project: project, session: leader)?.retiredSessionIDs?.contains(second) == true,
                  "Deletion is durable")
        try await rejects { _ = try await retired.openRequest(project: project, session: second) }
        try await rejects { _ = try await retired.control(project: project, session: leader, action: .resume, member: second) }
        try await retired.retire(project: project, session: leader)
        try await rejects { _ = try await retired.create(project: project, leader: leader, objective: "Reanimate") }
        let corrupt = directory.appendingPathComponent(project).appendingPathComponent(UUID().uuidString + ".json")
        try Data("{broken".utf8).write(to: corrupt)
        try check(try await restored.read(project: project, session: leader)?.id == team.id, "A damaged unrelated record does not hide healthy history")
        try check(try Data(contentsOf: corrupt) == Data("{broken".utf8), "Damaged bytes remain untouched")
        try await rejects { _ = try await restored.read(project: project, session: UUID().uuidString) }
        // A team continues across accepted deliveries, and recruiting beyond
        // the old six-conversation cap retains its independent task record.
        let anotherProject = UUID().uuidString, anotherLeader = UUID().uuidString
        _ = try await restored.create(project: anotherProject, leader: anotherLeader, objective: "Reusable team")
        for index in 0..<8 {
            try await restored.addMember(project: anotherProject, leader: anotherLeader, child: UUID().uuidString,
                name: "Member \(index)", responsibility: "Review")
        }
        var continuing = try await restored.read(project: anotherProject, session: anotherLeader)!
        try check(continuing.members.count == 8, "Recruitment has no old six-member cap")
        var taskRequest = AgentTeamUpdateRequest(sessionID: anotherLeader, action: .task, expectedRevision: continuing.revision, text: "Recorded before recruiting")
        taskRequest.acceptance = ["Visible criterion"]
        continuing = try await restored.update(project: anotherProject, caller: anotherLeader, request: taskRequest)
        let plannedTask = continuing.workItems[0].id
        try await restored.startMemberTask(project: anotherProject, leader: anotherLeader, member: continuing.members[0].sessionID,
            objective: "Assignment", acceptance: [], workItemID: plannedTask)
        continuing = try await restored.read(project: anotherProject, session: anotherLeader)!
        try check(continuing.workItems.count == 1 && continuing.workItems[0].acceptance == ["Visible criterion"],
                  "Recruitment preserves the existing task and acceptance")
        let reusedMember = continuing.members[0].sessionID
        try await restored.recordOpen(project: anotherProject, session: reusedMember,
            request: AgentOpenRequest(projectID: anotherProject, sessionID: reusedMember, model: "initial"))
        let parameters = AgentModelParameters(contextWindow: 64000, maxTokens: 4096)
        try await restored.configured(project: anotherProject, session: reusedMember, provider: nil,
            model: "reader-choice", accountID: "reader-account", effort: nil, tier: nil, parameters: parameters)
        let reopenedStore = AgentTeamStore(directory: directory)
        let savedChoice = try await reopenedStore.openRequest(project: anotherProject, session: reusedMember)
        try check(savedChoice?.model == "reader-choice" && savedChoice?.modelParameters == parameters,
                  "A reopened member preserves the reader's model and parameter choices")
        var fence = AgentTeamExecutionFence()
        try fence.receive(at: 10)
        try check(fence.stop(at: 11), "A fresh stop is applied")
        try await rejects { try fence.receive(at: 10) }
        try await rejects { try fence.receive(at: 12) }
        try await rejects { try fence.resume(at: 10) }
        try await rejects { try fence.resume(at: 11) }
        try await rejects { try fence.resume(at: nil) }
        try fence.resume(at: 12)
        try check(!fence.stop(at: 11), "An older stop cannot cancel an explicit newer continuation")
        try fence.receive(at: 12)
        try check(!fence.paused, "A newer explicit continuation releases the execution fence")
        let workspace = root.appendingPathComponent("project")
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: false)
        let writing = try ProjectWorkspaceLock.acquire(root: workspace, exclusive: false)
        try await rejects { let build = try ProjectWorkspaceLock.acquire(root: workspace, exclusive: true); build.finish() }
        writing.finish()
        let build = try ProjectWorkspaceLock.acquire(root: workspace, exclusive: true)
        try await rejects { let edit = try ProjectWorkspaceLock.acquire(root: workspace, exclusive: false); edit.finish() }
        build.finish()
        let edit = try ProjectWorkspaceLock.acquire(root: workspace, exclusive: false); edit.finish()
    }
}
