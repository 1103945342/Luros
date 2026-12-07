import LurosCore
import LurosProtocol
import UIKit

/// A team's task overview and its separate public room. Task management stays
/// conversational; the direct controls stop work or open its original context.
@MainActor
final class TeamWorkspaceController: UIViewController, UITableViewDataSource, UITableViewDelegate {
    private let projectRoot: URL?
    private let sessionID: String
    private let runtime = TeamRuntime()
    @objc dynamic var onOpenConversation: ((String) -> Void)?
    @objc dynamic var onDiscussTask: ((String, String) -> Void)?
    private let sections = UISegmentedControl(items: [String(localized: "Tasks"), String(localized: "Members"), String(localized: "Team Room"), String(localized: "Deliveries")])
    private let table = UITableView(frame: .zero, style: .insetGrouped)
    private let notice = UILabel()
    private let input = UITextView()
    private let send = UIButton(type: .system)
    private let recipient = UIButton(type: .system)
    private let entry = UIStackView()
    @objc dynamic private var selectedRecipient: String?
    @objc dynamic private var sending = false
    private enum Row {
        case attention(AgentTeam.Attention), decision(AgentTeam.Decision), task(AgentTeam.WorkItem), member(String, String, String, Bool)
        case message(AgentTeam.Message), delivery(AgentTeam.Delivery), earlier
    }
    private var rows: [Row] = []
    private var pendingSend: (id: UUID, text: String, recipient: String?)?

    init(sessionID: String, projectRoot: URL? = nil) {
        self.projectRoot = projectRoot
        self.sessionID = sessionID
        super.init(nibName: nil, bundle: nil)
        title = String(localized: "Team")
        navigationItem.rightBarButtonItem = UIBarButtonItem(title: String(localized: "Close"), primaryAction: UIAction { [weak self] _ in self?.dismiss(animated: true) })
    }
    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Use init(sessionID:)") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemGroupedBackground
        sections.selectedSegmentIndex = 0
        sections.addAction(UIAction { [weak self] _ in self?.render() }, for: .valueChanged)
        notice.numberOfLines = 0
        notice.font = .preferredFont(forTextStyle: .footnote)
        notice.adjustsFontForContentSizeCategory = true
        table.dataSource = self; table.delegate = self
        table.rowHeight = UITableView.automaticDimension; table.estimatedRowHeight = 85
        table.register(UITableViewCell.self, forCellReuseIdentifier: "row")
        input.font = .preferredFont(forTextStyle: .body)
        input.adjustsFontForContentSizeCategory = true
        input.accessibilityLabel = String(localized: "Message")
        input.backgroundColor = .secondarySystemGroupedBackground
        send.setTitle(String(localized: "Send"), for: .normal)
        send.addAction(UIAction { [weak self] _ in self?.post() }, for: .touchUpInside)
        recipient.showsMenuAsPrimaryAction = true
        recipient.setContentHuggingPriority(.required, for: .horizontal)
        entry.axis = .horizontal; entry.alignment = .center; entry.spacing = 8
        entry.addArrangedSubview(recipient); entry.addArrangedSubview(input); entry.addArrangedSubview(send)
        for child in [sections, notice, table, entry] { child.translatesAutoresizingMaskIntoConstraints = false; view.addSubview(child) }
        NSLayoutConstraint.activate([
            sections.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 8),
            sections.leadingAnchor.constraint(equalTo: view.layoutMarginsGuide.leadingAnchor),
            sections.trailingAnchor.constraint(equalTo: view.layoutMarginsGuide.trailingAnchor),
            notice.topAnchor.constraint(equalTo: sections.bottomAnchor, constant: 8),
            notice.leadingAnchor.constraint(equalTo: view.layoutMarginsGuide.leadingAnchor),
            notice.trailingAnchor.constraint(equalTo: view.layoutMarginsGuide.trailingAnchor),
            table.topAnchor.constraint(equalTo: notice.bottomAnchor, constant: 4),
            table.leadingAnchor.constraint(equalTo: view.leadingAnchor), table.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            table.bottomAnchor.constraint(equalTo: entry.topAnchor),
            entry.leadingAnchor.constraint(equalTo: view.layoutMarginsGuide.leadingAnchor),
            entry.trailingAnchor.constraint(equalTo: view.layoutMarginsGuide.trailingAnchor),
            entry.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor, constant: -8),
            input.heightAnchor.constraint(equalToConstant: 80)
        ])
        runtime.onChange = { [weak self] in self?.render() }
        render()
    }
    override func viewDidAppear(_ animated: Bool) { super.viewDidAppear(animated); runtime.follow(sessionID) }
    override func viewDidDisappear(_ animated: Bool) { super.viewDidDisappear(animated); runtime.stopFollowing() }

    @objc(luros_renderTeam) dynamic private func render() {
        guard isViewLoaded else { return }
        guard let team = runtime.team else {
            rows = []; entry.isHidden = true
            notice.text = runtime.failure.map { String(localized: "Could Not Read the Team") + "\n" + $0.readableMessage } ?? String(localized: "No Team Yet")
            navigationItem.leftBarButtonItem = UIBarButtonItem(title: String(localized: "Team History"), primaryAction: UIAction { [weak self] _ in self?.history() })
            table.reloadData(); return
        }
        notice.text = team.objective + "\n" + TeamText.summary(team)
        if let usage = team.usage {
            notice.text = (notice.text ?? "") + "\n" + String(localized: "Tokens") + ": \(usage.input + usage.output + usage.cacheRead + usage.cacheWrite)"
        }
        if let failure = runtime.failure { notice.text = (notice.text ?? "") + "\n" + failure.readableMessage }
        navigationItem.leftBarButtonItems = [
            UIBarButtonItem(title: String(localized: "Stop Team"), primaryAction: UIAction { [weak self] _ in self?.stop(member: nil) }),
            UIBarButtonItem(title: String(localized: "Team History"), primaryAction: UIAction { [weak self] _ in self?.history() })
        ]
        entry.isHidden = sections.selectedSegmentIndex != 2
        send.isEnabled = !sending
        let name = selectedRecipient.flatMap { id in team.members.first { $0.sessionID == id }?.name } ?? String(localized: "Leader")
        recipient.setTitle(name, for: .normal)
        recipient.accessibilityLabel = String(localized: "Send to…")
        recipient.accessibilityValue = name
        let choices = [(team.leaderSessionID, String(localized: "Leader"))] + team.members.map { ($0.sessionID, $0.name) }
        recipient.menu = UIMenu(children: choices.map { id, label in
            UIAction(title: label, state: (selectedRecipient ?? team.leaderSessionID) == id ? .on : .off) { [weak self] _ in
                self?.selectedRecipient = id; self?.render()
            }
        })
        switch sections.selectedSegmentIndex {
        case 0:
            rows = (team.attention ?? []).map(Row.attention)
            rows += team.decisions.filter { $0.answer == nil }.map(Row.decision)
            rows += team.workItems.sorted { rank($0.state) < rank($1.state) }.map(Row.task)
        case 1:
            rows = [.member(team.leaderSessionID, String(localized: "Leader"), team.objective, team.state == .paused)]
            rows += team.members.map { .member($0.sessionID, $0.name, $0.responsibility + ($0.failure.map { "\n" + $0 } ?? ""), $0.paused || team.state == .paused) }
        case 2:
            rows = []
            if (team.messages.first?.sequence ?? 1) > 1 { rows.append(.earlier) }
            rows += team.messages.map(Row.message)
        default: rows = team.deliveries.reversed().map(Row.delivery)
        }
        table.reloadData()
    }
    private func rank(_ state: AgentTeam.WorkItem.State) -> Int {
        switch state { case .blocked: 0; case .review: 1; case .working: 2; case .pending: 3; default: 4 }
    }
    @objc dynamic func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { rows.count }
    @objc dynamic func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "row", for: indexPath)
        var content = cell.defaultContentConfiguration()
        content.textProperties.numberOfLines = 0; content.secondaryTextProperties.numberOfLines = 0
        cell.accessoryView = nil; cell.accessoryType = .none
        switch rows[indexPath.row] {
        case let .attention(attention): content.text = attention.question; content.secondaryText = String(localized: "Needs Attention"); cell.accessoryType = .disclosureIndicator
        case let .decision(decision): content.text = decision.question; content.secondaryText = String(localized: "Needs Attention"); cell.accessoryType = .disclosureIndicator
        case let .task(task):
            content.text = task.title
            let member = runtime.team?.members.first { $0.sessionID == task.memberSessionID }?.name
            content.secondaryText = [TeamText.state(task.state), member, task.progress.isEmpty ? nil : task.progress].compactMap { $0 }.joined(separator: "\n")
            cell.accessoryType = .disclosureIndicator
        case let .member(id, name, responsibility, paused):
            content.text = name; content.secondaryText = responsibility + (paused ? "\n" + String(localized: "Paused") : "")
            let stop = UIButton(type: .system)
            stop.setTitle(id == runtime.team?.leaderSessionID ? String(localized: "Stop Team") : String(localized: "Stop Member"), for: .normal)
            stop.addAction(UIAction { [weak self] _ in self?.stop(member: id) }, for: .touchUpInside)
            stop.isEnabled = runtime.team?.retiredSessionIDs?.contains(id) != true
            stop.sizeToFit(); cell.accessoryView = stop
        case let .message(message):
            let author = message.senderSessionID.map { id in runtime.team?.members.first { $0.sessionID == id }?.name ?? String(localized: "Leader") } ?? String(localized: "You")
            content.text = author
            let status: String
            if Set(message.recipients).isSubset(of: Set(message.receivedRecipients ?? [])) { status = String(localized: "Received") }
            else if Set(message.recipients).isSubset(of: Set(message.enqueuedRecipients ?? [])) { status = String(localized: "Queued") }
            else { status = String(localized: "Message Delivery Pending") }
            content.secondaryText = message.text + "\n" + status
        case let .delivery(delivery):
            content.text = delivery.summary
            content.secondaryText = delivery.missingChecks.isEmpty ? nil : String(localized: "Missing Checks") + ": " + delivery.missingChecks.joined(separator: "; ")
        case .earlier: content.text = String(localized: "Earlier Messages")
        }
        cell.contentConfiguration = content
        return cell
    }
    @objc dynamic func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        switch rows[indexPath.row] {
        case let .attention(attention): onOpenConversation?(attention.sessionID)
        case let .member(id, _, _, _): onOpenConversation?(id)
        case let .task(task):
            guard let leader = runtime.team?.leaderSessionID else { return }
            let details = TeamTaskController(task: task, projectRoot: projectRoot, sessionID: sessionID)
            details.onDiscuss = { [weak self] title in self?.onDiscussTask?(leader, title) }
            details.onOpenMember = { [weak self] id in self?.onOpenConversation?(id) }
            navigationController?.pushViewController(details, animated: true)
        case .decision:
            if let leader = runtime.team?.leaderSessionID { onOpenConversation?(leader) }
        case .earlier:
            Task { do { try await runtime.earlierMessages() } catch { presentNotice(title: "Unable to Load Conversation", message: error.readableMessage) } }
        default: break
        }
    }
    @objc dynamic private func post() {
        let text = input.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !sending else { return }
        sending = true; send.isEnabled = false
        if pendingSend?.text != text || pendingSend?.recipient != selectedRecipient {
            pendingSend = (UUID(), text, selectedRecipient)
        }
        guard let pending = pendingSend else { return }
        let id = pending.id
        Task {
            defer { sending = false; send.isEnabled = true }
            do {
                let answer = try await LurosService.app.agentTeamMessage(AgentTeamMessageRequest(sessionID: sessionID,
                    text: text, recipients: pending.recipient.map { [$0] } ?? [], messageID: id))
                pendingSend = nil
                if input.text.trimmingCharacters(in: .whitespacesAndNewlines) == text { input.text = "" }
                if !answer.deliveryFailures.isEmpty { presentNotice(title: "Message Delivery Pending", message: answer.deliveryFailures.joined(separator: "\n")) }
            } catch { presentNotice(title: "Unable to Send", message: error.readableMessage) }
        }
    }
    @objc dynamic private func stop(member: String?) {
        Task {
            do {
                let answer = try await LurosService.app.agentTeamControl(AgentTeamControlRequest(sessionID: sessionID,
                    action: .stop, memberSessionID: member == runtime.team?.leaderSessionID ? nil : member))
                if !answer.deliveryFailures.isEmpty { presentNotice(title: "Unable to Stop", message: answer.deliveryFailures.joined(separator: "\n")) }
            } catch { presentNotice(title: "Unable to Stop", message: error.readableMessage) }
        }
    }
    @objc dynamic private func history() {
        let page = TeamLedgerController(sessionID: sessionID)
        page.onOpenChild = onOpenConversation
        navigationController?.pushViewController(page, animated: true)
    }
}

@MainActor
private final class TeamTaskController: UIViewController {
    private var task: AgentTeam.WorkItem
    private let projectRoot: URL?
    private let sessionID: String
    private let runtime = TeamRuntime()
    private let text = UITextView()
    @objc dynamic var onDiscuss: ((String) -> Void)?
    @objc dynamic var onOpenMember: ((String) -> Void)?
    init(task: AgentTeam.WorkItem, projectRoot: URL?, sessionID: String) {
        self.task = task; self.projectRoot = projectRoot; self.sessionID = sessionID
        super.init(nibName: nil, bundle: nil); title = task.title
    }
    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Use init(task:)") }
    override func viewDidLoad() {
        super.viewDidLoad()
        text.isEditable = false; text.font = .preferredFont(forTextStyle: .body)
        text.adjustsFontForContentSizeCategory = true
        text.translatesAutoresizingMaskIntoConstraints = false; view.addSubview(text)
        NSLayoutConstraint.activate([text.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            text.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
            text.leadingAnchor.constraint(equalTo: view.layoutMarginsGuide.leadingAnchor),
            text.trailingAnchor.constraint(equalTo: view.layoutMarginsGuide.trailingAnchor)])
        runtime.onChange = { [weak self] in
            guard let self, let updated = self.runtime.team?.workItems.first(where: { $0.id == self.task.id }) else { return }
            task = updated; renderTask()
        }
        renderTask()
    }
    override func viewDidAppear(_ animated: Bool) { super.viewDidAppear(animated); runtime.follow(sessionID) }
    override func viewDidDisappear(_ animated: Bool) { super.viewDidDisappear(animated); runtime.stopFollowing() }
    @objc dynamic private func renderTask() {
        title = task.title
        var lines = [TeamText.state(task.state), task.progress]
        lines += task.acceptance
        lines += [String(localized: "Outputs")] + task.outputs.map(\.summary)
        lines += [String(localized: "Checks")] + task.checks
        lines += [String(localized: "Missing Checks")] + task.missingChecks
        if let failure = runtime.failure { lines.append(failure.readableMessage) }
        let body = lines.joined(separator: "\n\n")
        if text.text != body { text.text = body }
        let outputs = task.outputs.compactMap { output -> UIKit.UIAction? in
            guard let path = output.path, CanonicalPath.isPlainRelative(path),
                  let root = output.root == .data ? DataFolder.app.root : projectRoot,
                  let realRoot = CanonicalPath.resolve(root.path),
                  let real = CanonicalPath.resolve(root.appendingPathComponent(path).path),
                  CanonicalPath.isCanonical(real, inside: realRoot) else { return nil }
            return UIAction(title: output.summary) { [weak self] _ in
                self?.navigationController?.pushViewController(ProjectFilePreviewController(url: URL(fileURLWithPath: real)), animated: true)
            }
        }
        navigationItem.leftItemsSupplementBackButton = true
        navigationItem.leftBarButtonItem = nil
        if !outputs.isEmpty { navigationItem.leftBarButtonItem = UIBarButtonItem(title: String(localized: "Outputs"), menu: UIMenu(children: outputs)) }
        navigationItem.rightBarButtonItems = [
            UIBarButtonItem(title: String(localized: "Discuss Task"), primaryAction: UIAction { [weak self] _ in if let self { onDiscuss?(task.title + " (" + task.id + ")") } }),
            UIBarButtonItem(title: String(localized: "Open Conversation"), primaryAction: UIAction { [weak self] _ in if let self, let id = task.memberSessionID { onOpenMember?(id) } })
        ]
    }
}
