import LurosProtocol
import Foundation

/// A visible team's projection. The host remains the only writer of team state.
@MainActor
final class TeamRuntime {
    var team: AgentTeam?
    @objc dynamic var failure: Error?
    @objc dynamic var onChange: (() -> Void)?
    @objc dynamic private(set) var sessionID: String?
    private var reader: Task<Void, Never>?

    @objc dynamic func follow(_ session: String?) {
        guard sessionID != session || reader == nil else { return }
        reader?.cancel(); reader = nil
        if sessionID != session { team = nil; failure = nil }
        sessionID = session
        guard let session else { onChange?(); return }
        reader = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                do {
                    let response = try await LurosService.app.agentTeamRead(AgentTeamReadRequest(
                        sessionID: session, afterRevision: team?.revision, waitMilliseconds: team == nil ? 0 : 20000,
                        afterMessageSequence: team?.messages.last?.sequence))
                    guard !Task.isCancelled, sessionID == session else { return }
                    var incoming = response.team
                    if incoming?.id == team?.id, let existing = team?.messages {
                        let additions = incoming?.messages ?? []
                        var merged = Dictionary(existing.map { ($0.id, $0) }, uniquingKeysWith: { _, new in new })
                        for message in additions { merged[message.id] = message }
                        incoming?.messages = merged.values.sorted { $0.sequence < $1.sequence }
                    }
                    if var value = incoming {
                        let receipts = Dictionary(response.receipts.map { ($0.messageID, $0) }, uniquingKeysWith: { _, new in new })
                        for index in value.messages.indices {
                            if let receipt = receipts[value.messages[index].id] {
                                value.messages[index].enqueuedRecipients = receipt.enqueued
                                value.messages[index].receivedRecipients = receipt.received
                            }
                        }
                        incoming = value
                    }
                    let changed = incoming != team || failure != nil
                    team = incoming; failure = nil
                    if changed { onChange?() }
                    if response.messagesHaveMore { continue }
                    if team == nil { try await Task.sleep(for: .seconds(3)) }
                } catch is CancellationError { return }
                catch {
                    guard sessionID == session, !Task.isCancelled else { return }
                    failure = error; onChange?()
                    try? await Task.sleep(for: .seconds(3))
                }
            }
        }
    }
    @objc dynamic func stopFollowing() { reader?.cancel(); reader = nil }
    func earlierMessages() async throws {
        guard let sessionID, let first = team?.messages.first else { return }
        let response = try await LurosService.app.agentTeamRead(AgentTeamReadRequest(
            sessionID: sessionID, beforeMessageSequence: first.sequence))
        guard response.team?.id == team?.id else { return }
        let old = team?.messages ?? []
        var merged = Dictionary(old.map { ($0.id, $0) }, uniquingKeysWith: { _, new in new })
        for message in response.team?.messages ?? [] { merged[message.id] = message }
        team?.messages = merged.values.sorted { $0.sequence < $1.sequence }
        onChange?()
    }
    deinit { reader?.cancel() }
}

enum TeamText {
    static func state(_ state: AgentTeam.WorkItem.State) -> String {
        switch state {
        case .pending: String(localized: "Pending")
        case .working: String(localized: "Working")
        case .blocked: String(localized: "Blocked")
        case .review: String(localized: "Ready for Review")
        case .accepted: String(localized: "Accepted")
        case .cancelled: String(localized: "Cancelled")
        case .failed: String(localized: "Failed")
        }
    }
    static func summary(_ team: AgentTeam) -> String {
        let state: String
        switch team.state {
        case .active: state = String(localized: "Working")
        case .paused: state = String(localized: "Paused")
        case .delivered: state = String(localized: "Delivered")
        }
        let open = team.workItems.filter { !$0.state.terminal }.count
        let attention = team.workItems.filter { $0.state == .blocked || $0.state == .review }.count
            + team.decisions.filter { $0.answer == nil }.count + (team.attention?.count ?? 0)
        return [state, String(localized: "Tasks") + ": \(open)", String(localized: "Needs Attention") + ": \(attention)"].joined(separator: " · ")
    }
}
