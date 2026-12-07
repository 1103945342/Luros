import Foundation

/// A team's work is independent of its conversations and of executable host tasks.
/// These records describe cooperation; they grant no tool or filesystem authority.
public struct AgentTeam: Codable, Sendable, Equatable {
    public enum State: String, Codable, Sendable { case active, paused, delivered }
    public struct Member: Codable, Sendable, Equatable {
        public var sessionID: String
        public var name: String
        public var responsibility: String
        public var paused: Bool
        public var failure: String?
        public init(sessionID: String, name: String, responsibility: String, paused: Bool = false) {
            self.sessionID = sessionID; self.name = name; self.responsibility = responsibility; self.paused = paused
        }
    }
    public struct Output: Codable, Sendable, Equatable {
        public enum Root: String, Codable, Sendable { case project, data }
        public var summary: String
        public var path: String?
        public var artifactID: String?
        public var root: Root
        public init(summary: String, path: String? = nil, artifactID: String? = nil, root: Root = .project) {
            self.summary = summary; self.path = path; self.artifactID = artifactID; self.root = root
        }
    }
    public struct Attention: Codable, Sendable, Equatable {
        public var sessionID: String
        public var approvalID: String
        public var question: String
        public init(sessionID: String, approvalID: String, question: String) {
            self.sessionID = sessionID; self.approvalID = approvalID; self.question = question
        }
    }
    public struct Usage: Codable, Sendable, Equatable {
        public var input: Int64 = 0
        public var output: Int64 = 0
        public var cacheRead: Int64 = 0
        public var cacheWrite: Int64 = 0
        public init() {}
    }
    public struct WorkItem: Codable, Sendable, Equatable {
        public enum State: String, Codable, Sendable {
            case pending, working, blocked, review, accepted, cancelled, failed
            public var terminal: Bool { self == .accepted || self == .cancelled || self == .failed }
        }
        public var id: String
        public var title: String
        public var acceptance: [String]
        public var memberSessionID: String?
        public var dependencies: [String]
        public var files: [String]
        public var state: State
        public var progress: String
        public var outputs: [Output]
        public var checks: [String]
        public var missingChecks: [String]
        public var attempts: [Attempt]
        public init(id: String = UUID().uuidString, title: String, acceptance: [String] = [],
                    dependencies: [String] = [], files: [String] = []) {
            self.id = id; self.title = title; self.acceptance = acceptance
            self.dependencies = dependencies; self.files = files
            memberSessionID = nil; state = .pending; progress = ""
            outputs = []; checks = []; missingChecks = acceptance; attempts = []
        }
    }
    public struct Attempt: Codable, Sendable, Equatable {
        public var id: String
        public var memberSessionID: String
        public var messageID: UUID
        public var outcome: String?
        public var startedAt: Date
        public var hostTaskID: String?
        public var acceptedAt: Date?
        public init(memberSessionID: String, messageID: UUID) {
            id = UUID().uuidString; self.memberSessionID = memberSessionID
            self.messageID = messageID; outcome = nil; startedAt = Date()
        }
    }
    public struct Message: Codable, Sendable, Equatable {
        public var id: UUID
        public var sequence: UInt64
        /// Nil is the authenticated reader, never a worker claiming to be them.
        public var senderSessionID: String?
        public var recipients: [String]
        public var workItemID: String?
        public var text: String
        public var at: Date
        public var enqueuedRecipients: [String]?
        public var receivedRecipients: [String]?
        public init(id: UUID, sequence: UInt64, senderSessionID: String?, recipients: [String],
                    workItemID: String?, text: String) {
            self.id = id; self.sequence = sequence; self.senderSessionID = senderSessionID
            self.recipients = recipients; self.workItemID = workItemID; self.text = text; at = Date()
        }
    }
    public struct Decision: Codable, Sendable, Equatable {
        public var id: String
        public var question: String
        public var answer: String?
        public var workItemIDs: [String]
        public init(id: String = UUID().uuidString, question: String, answer: String? = nil, workItemIDs: [String] = []) {
            self.id = id; self.question = question; self.answer = answer; self.workItemIDs = workItemIDs
        }
    }
    public struct Delivery: Codable, Sendable, Equatable {
        public var id: String
        public var summary: String
        public var workItemIDs: [String]
        public var missingChecks: [String]
        public var at: Date
        public init(summary: String, workItemIDs: [String], missingChecks: [String]) {
            id = UUID().uuidString; self.summary = summary; self.workItemIDs = workItemIDs
            self.missingChecks = missingChecks; at = Date()
        }
    }
    public var id: String
    public var projectID: String
    public var leaderSessionID: String
    public var objective: String
    public var revision: UInt64
    public var state: State
    public var members: [Member]
    public var workItems: [WorkItem]
    public var messages: [Message]
    public var decisions: [Decision]
    public var deliveries: [Delivery]
    public var attention: [Attention]?
    public var usage: Usage?
    /// Deleted conversations remain in history but may never be reopened by delivery.
    public var retiredSessionIDs: [String]?
    public init(projectID: String, leaderSessionID: String, objective: String) {
        id = UUID().uuidString; self.projectID = projectID; self.leaderSessionID = leaderSessionID
        self.objective = objective; revision = 1; state = .active
        members = []; workItems = []; messages = []; decisions = []; deliveries = []
    }
    public func contains(_ session: String) -> Bool {
        leaderSessionID == session || members.contains { $0.sessionID == session }
    }
}

public struct AgentTeamReadRequest: OperationRequest {
    public typealias Response = AgentTeamResponse
    public static let operation = AppOperation.agentTeamRead
    public var sessionID: String
    public var afterRevision: UInt64?
    public var waitMilliseconds: Int
    public var afterMessageSequence: UInt64?
    public var beforeMessageSequence: UInt64?
    public init(sessionID: String, afterRevision: UInt64? = nil, waitMilliseconds: Int = 0, afterMessageSequence: UInt64? = nil, beforeMessageSequence: UInt64? = nil) {
        self.sessionID = sessionID; self.afterRevision = afterRevision; self.waitMilliseconds = waitMilliseconds
        self.afterMessageSequence = afterMessageSequence; self.beforeMessageSequence = beforeMessageSequence
    }
}

public struct AgentTeamUpdateRequest: OperationRequest {
    public typealias Response = AgentTeamResponse
    public static let operation = AppOperation.agentTeamUpdate
    public enum Action: String, Codable, Sendable {
        case create, task, revise, assign, progress, blocked, review, accept, cancel, fail, decision, deliver
    }
    public var sessionID: String
    public var action: Action
    public var expectedRevision: UInt64?
    public var workItemID: String?
    public var memberSessionID: String?
    public var text: String
    public var acceptance: [String]?
    public var files: [String]?
    public var dependencies: [String]?
    public var outputs: [AgentTeam.Output]?
    public var checks: [String]?
    public var missingChecks: [String]?
    public var decisionID: String?
    public init(sessionID: String, action: Action, expectedRevision: UInt64? = nil,
                workItemID: String? = nil, memberSessionID: String? = nil, text: String = "") {
        self.sessionID = sessionID; self.action = action; self.expectedRevision = expectedRevision
        self.workItemID = workItemID; self.memberSessionID = memberSessionID; self.text = text
    }
}

public struct AgentTeamMessageRequest: OperationRequest {
    public typealias Response = AgentTeamResponse
    public static let operation = AppOperation.agentTeamMessage
    public var sessionID: String
    public var messageID: UUID
    public var recipients: [String]
    public var workItemID: String?
    public var text: String
    public init(sessionID: String, text: String, recipients: [String] = [], workItemID: String? = nil,
                messageID: UUID = UUID()) {
        self.sessionID = sessionID; self.text = text; self.recipients = recipients
        self.workItemID = workItemID; self.messageID = messageID
    }
}

public struct AgentTeamControlRequest: OperationRequest {
    public typealias Response = AgentTeamResponse
    public static let operation = AppOperation.agentTeamControl
    public enum Action: String, Codable, Sendable { case stop, resume }
    public var sessionID: String
    public var action: Action
    /// Nil acts on the whole team; a session acts only on that member.
    public var memberSessionID: String?
    public init(sessionID: String, action: Action, memberSessionID: String? = nil) {
        self.sessionID = sessionID; self.action = action; self.memberSessionID = memberSessionID
    }
}

public struct AgentTeamReceipt: Codable, Sendable {
    public var messageID: UUID
    public var enqueued: [String]
    public var received: [String]
    public init(message: AgentTeam.Message) {
        messageID = message.id; enqueued = message.enqueuedRecipients ?? []; received = message.receivedRecipients ?? []
    }
}

public struct AgentTeamResponse: Codable, Sendable {
    public var team: AgentTeam?
    public var deliveryFailures: [String]
    public var messagesHaveEarlier: Bool
    public var messagesHaveMore: Bool
    public var receipts: [AgentTeamReceipt]
    public init(team: AgentTeam?, deliveryFailures: [String] = [], messagesHaveEarlier: Bool = false, messagesHaveMore: Bool = false, receipts: [AgentTeamReceipt] = []) {
        self.receipts = receipts
        self.messagesHaveEarlier = messagesHaveEarlier; self.messagesHaveMore = messagesHaveMore
        self.team = team; self.deliveryFailures = deliveryFailures
    }
}

public extension LurosService {
    func agentTeamRead(_ request: AgentTeamReadRequest) async throws -> AgentTeamResponse { try await send(request) }
    func agentTeamUpdate(_ request: AgentTeamUpdateRequest) async throws -> AgentTeamResponse { try await send(request) }
    func agentTeamMessage(_ request: AgentTeamMessageRequest) async throws -> AgentTeamResponse { try await send(request) }
    func agentTeamControl(_ request: AgentTeamControlRequest) async throws -> AgentTeamResponse { try await send(request) }
}

/// Worker-side ordering for host team requests. A Stop wins over any older
/// delivery or resume, including requests already travelling on the channel.
/// This is execution ordering, not permission admission for an agent tool.
public struct AgentTeamExecutionFence: Sendable {
    public private(set) var revision: UInt64 = 0
    public private(set) var paused = false
    public init() {}
    public mutating func stop(at incoming: UInt64?) -> Bool {
        guard let incoming else { return true }
        guard incoming >= revision else { return false }
        revision = incoming; paused = true
        return true
    }
    public mutating func receive(at incoming: UInt64?) throws {
        guard let incoming else { return }
        guard incoming >= revision, !paused else { throw stale() }
        revision = incoming
    }
    public mutating func resume(at incoming: UInt64?) throws {
        guard let incoming else {
            guard !paused else { throw stale() }
            return
        }
        guard incoming >= revision, !paused || incoming > revision else { throw stale() }
        revision = incoming; paused = false
    }
    private func stale() -> LurosError {
        LurosError(.conflict, "A newer team stop superseded this request. Read the current team state before continuing.")
    }
}
