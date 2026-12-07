import LurosProtocol
import Foundation

/// Old delegation plans are historical records. Their retired admission and
/// transition helpers remain testable, but no wire request can advance them.
enum AgentDelegationHandler {
    static func handle(_ request: HostRequest, host: SessionHost) async -> HostReply {
        do {
            let action = try request.decode(AgentDelegationRequest.self)
            guard action.action == .read else {
                throw LurosError(.conflict, "This is a historical team ledger. Use the new team tools for current work.")
            }
            if request.caller == .app {
                let record = try await host.delegations.record(action.sessionID)
                return (.success(request.requestID, AgentDelegationResponse(
                    plan: record?.plan, ledger: try await host.assignments.read(opener: action.sessionID)
                )), [])
            }
            guard case let .worker(.agent, caller?) = request.caller,
                  let entry = await AgentSessionTable.shared.entry(caller),
                  let task = await host.registry.record(entry.task.taskID), !task.state.isTerminal else {
                throw LurosError(.denied, "Only an authenticated agent session may read a delegation.")
            }
            var result = try await host.delegations.apply(action, caller: caller)
            if let saved = try await host.delegations.record(action.sessionID) {
                if caller == saved.opener { result.ledger = try await host.assignments.read(opener: caller) }
            } else if caller == action.sessionID {
                result.ledger = try await host.assignments.read(opener: caller)
            }
            return (.success(request.requestID, result), [])
        } catch { return request.fail(error) }
    }
}
