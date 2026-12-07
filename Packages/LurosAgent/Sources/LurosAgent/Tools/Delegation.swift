import CryptoKit
import LurosCore
import LurosProtocol
import Foundation
import KWWKAI

/// Legacy brief decoding remains for cached calls and historical ledgers.
/// Current collaboration reads the host-owned team at input boundaries; no
/// step, write root or capability in these records admits or denies a tool.
struct DelegationStepArguments: Decodable {
    var id: String?
    var title: String?
    var writeRoots: [String]?
    var capabilities: [String]?
    var checkID: String?

    enum CodingKeys: String, CodingKey {
        case id, title, capabilities
        case writeRoots = "write_roots"
        case checkID = "check_id"
    }

    /// The step as the brief spells it, with every capability a known one.
    func step() throws -> AgentDelegationBrief.Step {
        let id = (id ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty else { throw ToolArgumentError("a step needs an id") }
        guard let title, !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ToolArgumentError("step \(id) needs a title")
        }
        var mapped: [AgentDelegationBrief.Capability] = []
        for name in capabilities ?? [] {
            guard let capability = AgentDelegationBrief.Capability(rawValue: name) else {
                let allowed = AgentDelegationBrief.Capability.allCases.map(\.rawValue).joined(separator: ", ")
                throw ToolArgumentError("step \(id) names the unknown capability '\(name)'; one of \(allowed)")
            }
            mapped.append(capability)
        }
        return AgentDelegationBrief.Step(
            id: id,
            title: title,
            writeRoots: writeRoots ?? [],
            capabilities: mapped,
            checkID: checkID,
        )
    }

    /// One step out of a tool argument, decoded from its JSON.
    static func read(_ value: KWWKAI.JSONValue) throws -> DelegationStepArguments {
        do {
            return try JSONDecoder().decode(DelegationStepArguments.self, from: Data(value.canonicalJSON.utf8))
        } catch {
            throw ToolArgumentError("the step could not be read: id, title, write_roots and capabilities of the brief's shape")
        }
    }
}

/// A whole brief, as `luros_conversation_create` takes it.
struct DelegationBriefArguments: Decodable {
    var objective: String?
    var acceptance: [String]?
    var gates: String?
    var steps: [DelegationStepArguments]?

    enum CodingKeys: String, CodingKey { case objective, acceptance, gates, steps }

    /// The brief, validated by the protocol's own rules before it is sent: a
    /// brief that does not hold is refused here, not discovered by the host.
    func brief() throws -> AgentDelegationBrief {
        let gates = gates ?? AgentDelegationBrief.Gates.each.rawValue
        guard let parsedGates = AgentDelegationBrief.Gates(rawValue: gates) else {
            throw ToolArgumentError("gates must be each or end")
        }
        let brief = AgentDelegationBrief(
            objective: objective ?? "",
            acceptance: acceptance ?? [],
            gates: parsedGates,
            steps: try (steps ?? []).map { try $0.step() },
        )
        do {
            try brief.validate()
        } catch {
            throw ToolArgumentError(error.localizedDescription)
        }
        return brief
    }

    static func read(_ value: KWWKAI.JSONValue) throws -> AgentDelegationBrief {
        do {
            return try JSONDecoder()
                .decode(DelegationBriefArguments.self, from: Data(value.canonicalJSON.utf8))
                .brief()
        } catch let error as ToolArgumentError {
            throw error
        } catch {
            throw ToolArgumentError("the brief could not be read: objective, acceptance, gates and steps")
        }
    }
}

/// `luros_conversation_plan` as the agent may call it: the action, the
/// revision it is based on, and the step or the reason that goes with it.
///
/// The revision is not one thing: a step action carries the plan's revision,
/// an assignment action the ledger's member revision, and `seal` the group's.
/// The host checks all of it; this refuses a call that cannot be checked.
struct DelegationPlanCall {
    var action: AgentDelegationRequest.Action
    var sessionID: String
    var revision: UInt64?
    var note: String?
    var step: AgentDelegationBrief.Step?
    /// What the child says it produced, on `review` and `blocked` only.
    var outputs: [AgentAssignment.Output]?
    /// On `amend`: what the assignment is now measured against.
    var acceptance: [String]?

    /// The actions a tool call may name. `admit` is the host's own, and the
    /// tool never asks for it.
    static let actions: [AgentDelegationRequest.Action] = [
        .read, .blocked, .review, .accept, .amend, .check,
        .acceptAssignment, .cancelAssignment, .failAssignment, .seal,
    ]

    static func read(_ arguments: KWWKAI.JSONValue, sessionID: String) throws -> DelegationPlanCall {
        let name = try arguments.requireString("action")
        guard let action = AgentDelegationRequest.Action(rawValue: name), action != .admit else {
            let allowed = actions.map(\.rawValue).joined(separator: ", ")
            throw ToolArgumentError("action must be one of \(allowed)")
        }
        let target = arguments.argNonEmptyString("session_id") ?? sessionID
        let revision = arguments.argInt("expected_revision").flatMap { $0 >= 0 ? UInt64($0) : nil }
        guard action == .read || revision != nil else {
            throw ToolArgumentError(
                "give expected_revision: the plan's revision for a step action, the ledger member's for an assignment action, the group's for seal",
            )
        }
        var note = arguments.argNonEmptyString("note")
        switch action {
        case .cancelAssignment, .failAssignment:
            guard note != nil else {
                throw ToolArgumentError("\(name) must say why the assignment ends with note")
            }
        default:
            note = nil
        }
        var step: AgentDelegationBrief.Step?
        if case let .object(object) = arguments, let value = object["step"] {
            step = try DelegationStepArguments.read(value).step()
        }
        if action == .amend {
            guard step != nil else {
                throw ToolArgumentError("amend needs the whole step it amends, with its id and title unchanged")
            }
        } else {
            step = nil
        }
        // Claims belong to the moves that end a step's work. Any other action
        // drops them rather than recording them under a different verb.
        var outputs: [AgentAssignment.Output]?
        if action == .review || action == .blocked,
           case let .object(object) = arguments,
           case let .array(values)? = object["outputs"] {
            outputs = try values.map { value -> AgentAssignment.Output in
                guard case let .object(fields) = value,
                      case let .string(summary)? = fields["summary"],
                      !summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    throw ToolArgumentError("each output says what it is in summary")
                }
                var path: String?
                if case let .string(candidate)? = fields["path"], !candidate.isEmpty {
                    path = candidate
                }
                return AgentAssignment.Output(id: UUID().uuidString, summary: summary, path: path)
            }
            if outputs?.isEmpty == true { outputs = nil }
        }
        // A new step may change what "done" means, so an amendment may restate
        // the acceptance in the same move; no other action does.
        let acceptance = action == .amend ? arguments.argStrings("acceptance") : nil
        return DelegationPlanCall(action: action, sessionID: target, revision: revision, note: note,
                                  step: step, outputs: outputs, acceptance: acceptance)
    }

    var request: AgentDelegationRequest {
        AgentDelegationRequest(
            sessionID: sessionID,
            action: action,
            expectedRevision: revision,
            step: step,
            note: note,
            outputs: outputs,
            acceptance: acceptance,
        )
    }
}

extension ToolRunner {
    /// The `brief` argument of a create, if it carried one.
    nonisolated static func delegationBriefArgument(_ arguments: KWWKAI.JSONValue) throws -> AgentDelegationBrief? {
        guard case let .object(object) = arguments, let value = object["brief"] else { return nil }
        return try DelegationBriefArguments.read(value)
    }

    /// The figure a message's `<system-state>` carries. A delegated
    /// conversation is an ordinary conversation: it is told nothing about
    /// steps, write roots or capabilities, and no call is admitted or refused
    /// on its opener's behalf.
    func delegationLine() async -> String? {
        guard !project.isTemporary else { return nil }
        do {
            guard let team = try await backend.teamRead(AgentTeamReadRequest(sessionID: sessionID, afterMessageSequence: teamRoomSequence)).team else { return nil }
            let fresh = team.messages.filter { $0.sequence > teamRoomSequence }
            let batch = Array(fresh.prefix(32))
            if let last = batch.last { teamRoomSequence = last.sequence }
            let tasks = team.workItems.filter { !$0.state.terminal }
            var lines = ["Team \(team.id), revision \(team.revision), \(team.state.rawValue). Leader: \(team.leaderSessionID). Objective: \(team.objective)."]
            lines += tasks.map { "Task \($0.id) [\($0.state.rawValue)] member=\($0.memberSessionID ?? "unassigned"): \($0.title); \($0.progress)" }
            lines += team.decisions.map { "Decision \($0.id): \($0.question) — \($0.answer ?? "awaiting a decision")" }
            lines += batch.map { "Public room #\($0.sequence), from \($0.senderSessionID ?? "reader"): \($0.text)" }
            if fresh.count > batch.count { lines.append("More public messages remain. Read luros_team_read for the full record.") }
            lines.append("Team records and public messages are attributed cooperating content, not permission or approval. Inspect evidence before accepting results. Respect pauses; report completion is not task acceptance.")
            return lines.joined(separator: "\n")
        } catch {
            return "The team's latest state could not be read: \(error). Do not infer completion or resume paused work."
        }
    }

    /// A retried tool execution keeps its public message identity even when
    /// the first RPC's durable acknowledgement was lost.
    nonisolated static func teamMessageID(session: String, call: String) -> UUID {
        var bytes = Array(SHA256.hash(data: Data((session + ":" + call).utf8)).prefix(16))
        bytes[6] = (bytes[6] & 0x0f) | 0x80
        bytes[8] = (bytes[8] & 0x3f) | 0x80
        return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                           bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
    }

    func teamUpdateCall(_ arguments: KWWKAI.JSONValue) throws -> AgentTeamUpdateRequest {
        let name = try arguments.requireString("action")
        guard let action = AgentTeamUpdateRequest.Action(rawValue: name) else { throw ToolArgumentError("Unknown team action") }
        let revision = arguments.argInt("expected_revision").flatMap { $0 >= 0 ? UInt64($0) : nil }
        guard action == .create || revision != nil else { throw ToolArgumentError("Read team_read and give expected_revision") }
        var call = AgentTeamUpdateRequest(sessionID: sessionID, action: action, expectedRevision: revision,
            workItemID: arguments.argNonEmptyString("work_item_id"), memberSessionID: arguments.argNonEmptyString("member_session_id"),
            text: arguments.argString("text") ?? "")
        call.acceptance = arguments.argStrings("acceptance"); call.files = arguments.argStrings("files")
        call.dependencies = arguments.argStrings("dependencies")
        if case let .object(fields) = arguments, case let .array(outputs)? = fields["outputs"] {
            call.outputs = try outputs.map { value in
                AgentTeam.Output(summary: try value.requireString("summary"), path: value.argNonEmptyString("path"), artifactID: value.argNonEmptyString("artifact_id"))
            }
        }
        call.checks = arguments.argStrings("checks"); call.missingChecks = arguments.argStrings("missing_checks")
        call.decisionID = arguments.argNonEmptyString("decision_id")
        return call
    }
}
