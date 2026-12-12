import Foundation
import Observation

@MainActor
@Observable
final class MainTaskConversation {
    enum Issue: Equatable {
        case configuration, configurationChanged, unclear, rejectedKey, quota, invalidResponse, requestFailed
        case deadlineChanged, deadlineSaveFailed

        var text: String {
            switch self {
            case .deadlineChanged: String(localized: "任务或本机任务库已更新。请重新提出修改并核对。")
            case .deadlineSaveFailed: String(localized: "无法保存截止日期。已保留本次修改，请重试。")
            case .configuration: String(localized: "请配置可用的模型，已保留原文。")
            case .configurationChanged: String(localized: "模型配置已更改。请重新处理保留的原文。")
            case .unclear: String(localized: "模型还不能确定内容，原文已保留。请补充后重试。")
            case .rejectedKey: String(localized: "服务商拒绝访问，原文已保留。请检查密钥后重试。")
            case .quota: String(localized: "服务商报告额度或频率受限，原文已保留。请稍后重试。")
            case .invalidResponse: String(localized: "模型未返回可用的结果，原文已保留。请重试。")
            case .requestFailed: String(localized: "模型请求失败，原文已保留。请检查网络后重试。")
            }
        }

        var offersSettings: Bool { self == .configuration || self == .rejectedKey }
    }

    struct ReviewSummary {
        let title: String
        var plannedOn: TaskDay?
        var dueOn: TaskDay?
        var reminderAt: Date?
    }

    struct DeadlineReview: Identifiable {
        let id = UUID()
        let original: TaskRecord
        let datasetID: UUID
        let sourceID: UUID
        var day: TaskDay
    }

    struct DeadlineChoice: Identifiable {
        let id: UUID
        let title: String
        let details: String
    }

    private enum DeadlineClarification {
        case title(TaskDay?)
        case selection([UUID], TaskDay?)
        case date(UUID)
    }

    private struct DeadlineRequest {
        let title: String
        let date: String
        let hasDeadlineField: Bool
        let isSchedulingVerb: Bool
        let otherFieldTask: String?

        init?(_ source: String) {
            guard !MainTaskConversation.isQuestion(source),
                  let match = source.wholeMatch(of: #/^(?:(?:请|帮我|麻烦|把|将|修改)\s*)*(.*?)\s*(的?截止(?:日期|日)?改|改到|改为|改成|调整到|延期到)(?:到|为)?\s*(.*)$/#)
                    ?? source.wholeMatch(of: #/^(?:(?:请|帮我|麻烦|把|将|修改)\s*)*(.*?)\s*(的?截止(?:日期|日)?)(?:为|到)\s*(.*)$/#)
            else { return nil }
            let rawTarget = match.1.trimmingCharacters(in: .whitespacesAndNewlines)
            let target = rawTarget.replacing(#/的?截止(?:日期|日)?(?:时间)?$/#, with: "")
            hasDeadlineField = match.2.contains("截止") || rawTarget != target
            isSchedulingVerb = ["改到", "调整到", "延期到"].contains(String(match.2))
            let other = target.wholeMatch(of: #/(.+?)(?:的(?:提醒|安排|计划|备注|标题)|提醒时间|安排日期|计划日期)$/#)
            otherFieldTask = other.map { MainTaskConversation.cleanTaskTitle(String($0.1)) }
            title = MainTaskConversation.cleanTaskTitle(target)
            date = String(match.3)
        }
    }

    private struct Request {
        let intake: TaskIntake
        var messages: [TaskIntake.ConversationMessage]
    }

    private let conversationID = UUID()
    private let workspace: TaskWorkspace
    private let models: TaskModelSettings
    private var connectionRevision: UUID
    private var modelMessageIDs: Set<UUID> = []
    private var cloudHistory: [TaskIntake.ConversationMessage] = []
    private var userTaskInput: [String] = []
    private var lastRequest: Request?
    private var requestTask: Task<Void, Never>?
    private var turn: TaskIntake.ConversationTurn?
    private var lastProposal: TaskIntake.NewTask?
    private var proposalInputCount = 0
    private var draftInputCount = 0
    private var draftConnectionRevision: UUID?
    private var deadlineClarification: DeadlineClarification?

    private(set) var latestSavedReceiptID: UUID?
    private(set) var messages: [TaskIntake.ConversationMessage] = []
    private(set) var issue: Issue?
    private(set) var actionID = UUID()
    private(set) var showsDraft = false
    private(set) var draft: TaskWorkspace.Editor?
    private(set) var showsDeadlineReview = false
    private(set) var deadlineReview: DeadlineReview?
    var expanded = true
    var reply = ""

    init(workspace: TaskWorkspace, models: TaskModelSettings) {
        self.workspace = workspace
        self.models = models
        connectionRevision = models.connectionRevision
    }

    var pending: Bool { requestTask != nil }

    var canStartFromToday: Bool {
        !pending && draft == nil && deadlineReview == nil && deadlineClarification == nil && userTaskInput.isEmpty
    }

    var deadlineChoices: [DeadlineChoice] {
        guard case .selection(let ids, _) = deadlineClarification else { return [] }
        return ids.enumerated().compactMap { index, id in
            guard let task = workspace.taskRecord(id) else { return nil }
            let deadline = task.dueOn.map { String(localized: "截止 \($0.iso8601)") } ?? String(localized: "未设截止日期")
            let plan = task.plannedOn.map { String(localized: "安排 \($0.iso8601)") }
            let description = [deadline, plan, String(localized: "第 \(index + 1) 项")].compactMap { $0 }.joined(separator: " · ")
            return DeadlineChoice(id: id, title: task.title, details: description)
        }
    }

    var quickReplies: [String] {
        guard connectionRevision == models.connectionRevision, !pending,
              case .question(_, let options, _) = turn else { return [] }
        return options
    }

    var canRetry: Bool { models.hasActiveConfiguration && issue != nil && lastRequest != nil && !pending }

    var canViewDraft: Bool {
        guard connectionRevision == models.connectionRevision, !pending, issue == nil else { return false }
        if draft != nil && draftInputCount == userTaskInput.count { return true }
        switch turn {
        case .draft, .advice: return true
        case .question, nil: return false
        }
    }

    var reviewSummary: ReviewSummary? {
        if models.hasActiveConfiguration, let deadlineReview {
            return ReviewSummary(title: deadlineReview.original.title, dueOn: deadlineReview.day)
        }
        guard canViewDraft else { return nil }
        if let record = draft?.record {
            return ReviewSummary(title: record.title, plannedOn: record.plannedOn, dueOn: record.dueOn, reminderAt: record.reminderAt)
        }
        guard let task = turn?.proposedTask else { return nil }
        return ReviewSummary(title: task.title, plannedOn: task.plannedOn, dueOn: task.dueOn, reminderAt: task.reminderAt)
    }

    var canCapture: Bool {
        connectionRevision == models.connectionRevision && !pending && !userTaskInput.isEmpty
    }

    func synchronizeConnection() {
        guard connectionRevision != models.connectionRevision else { return }
        connectionRevision = models.connectionRevision
        let hadModelResult = !modelMessageIDs.isEmpty || lastRequest != nil
        cancelRequest()
        guard hadModelResult else { return }
        messages.removeAll { modelMessageIDs.contains($0.id) }
        modelMessageIDs.removeAll()
        // A retry keeps the original date context and sends only the user's words.
        lastRequest?.messages.removeAll { $0.role == .assistant }
        cloudHistory = lastRequest?.messages ?? []
        turn = nil
        lastProposal = nil
        proposalInputCount = 0
        if draftConnectionRevision != nil { clearDraft() }
        actionID = UUID()
        if lastRequest != nil { issue = .configurationChanged }
    }

    @discardableResult
    func send(_ source: String, intake: TaskIntake = TaskIntake(now: .now, timeZone: .current)) -> Bool {
        synchronizeConnection()
        let text = source.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !showsDraft, !showsDeadlineReview, !pending, models.hasActiveConfiguration else { return false }
        let message = TaskIntake.ConversationMessage(role: .user, text: text)
        messages.append(message)
        actionID = UUID()
        issue = nil
        deadlineReview = nil
        if handleDeadline(text, intake: intake, sourceID: message.id) {
            clearTaskContext()
            lastRequest = nil
            cloudHistory.removeAll()
            return true
        }
        clearDeadlineContext()
        userTaskInput.append(text)
        cloudHistory.append(message)
        cloudHistory = Array(cloudHistory.suffix(24).drop(while: { $0.role != .user }))
        lastRequest = Request(intake: intake, messages: cloudHistory)
        turn = nil
        request()
        return true
    }

    func choose(_ option: String, for id: UUID) {
        synchronizeConnection()
        guard id == actionID, quickReplies.contains(option) else { return }
        send(option)
    }

    func retry() {
        synchronizeConnection()
        guard canRetry, !showsDraft else { return }
        request()
    }

    func summarizeToday() {
        synchronizeConnection()
        guard models.hasActiveConfiguration, workspace.canEdit, !showsDraft, !showsDeadlineReview, !pending else { return }
        workspace.refreshToday()
        messages.append(.init(role: .user, text: String(localized: "总结一下今天的进展。")))
        let summary = String(localized: "今天已完成 \(workspace.completedToday.count) 项，还有 \(workspace.todayTasks.count) 项待办。")
        messages.append(.init(role: .assistant, text: summary))
        clearTaskContext()
        clearDeadlineContext()
        lastRequest = nil
        issue = nil
        actionID = UUID()
    }

    func startManualDraft(_ source: String) {
        guard canStartFromToday else { return }
        messages.append(.init(role: .user, text: source))
        userTaskInput = [source]
        openDraft(for: actionID, directly: true)
    }

    func openDraft(for id: UUID, directly: Bool = false, locale: Locale = .current) {
        synchronizeConnection()
        guard id == actionID, directly ? canCapture : canViewDraft else { return }
        let userInput = userTaskInput.joined(separator: "\n")
        if draft == nil {
            guard let initial = userTaskInput.first else { return }
            let proposal = turn?.proposedTask ?? lastProposal
            let task: TaskIntake.NewTask
            if let proposal {
                task = proposal
                draftConnectionRevision = connectionRevision
            } else if directly {
                workspace.refreshToday()
                task = .init(title: initial, plannedOn: workspace.today)
            } else {
                return
            }
            draft = workspace.makeNewDraft(task, from: userInput)
            draftInputCount = proposal == nil ? 1 : proposalInputCount
        }
        guard let draft else { return }
        if directly { prepareDirectCapture(draft, with: Array(userTaskInput.dropFirst(draftInputCount)), locale: locale) }
        draft.rawIntake = userInput
        draftInputCount = userTaskInput.count
        showsDraft = true
    }

    func returnToConversation() {
        synchronizeConnection()
        showsDraft = false
        showsDeadlineReview = false
    }

    func confirm(_ editor: TaskWorkspace.Editor) -> Bool {
        synchronizeConnection()
        guard showsDraft, draft === editor, workspace.confirmNewTask(editor) else { return false }
        recordSaved(title: workspace.taskRecord(editor.record.id)?.title ?? editor.trimmedTitle)
        return true
    }

    func chooseDeadlineTask(_ id: UUID, for action: UUID) {
        synchronizeConnection()
        guard action == actionID, models.hasActiveConfiguration,
              case .selection(let ids, let day) = deadlineClarification, ids.contains(id),
              let task = workspace.taskRecord(id) else { return }
        let choice = TaskIntake.ConversationMessage(role: .user, text: task.title)
        messages.append(choice)
        actionID = UUID()
        presentDeadline(task, day: day, sourceID: choice.id)
    }

    func openDeadlineReview(for action: UUID) {
        synchronizeConnection()
        guard action == actionID, models.hasActiveConfiguration, deadlineReview != nil else { return }
        showsDeadlineReview = true
    }

    func updateDeadline(_ day: TaskDay, for reviewID: UUID) {
        guard showsDeadlineReview, deadlineReview?.id == reviewID else { return }
        deadlineReview?.day = day
    }

    func confirmDeadline(_ reviewID: UUID) -> Bool {
        synchronizeConnection()
        guard models.hasActiveConfiguration, showsDeadlineReview,
              let review = deadlineReview, review.id == reviewID else { return false }
        let command = ScopedTaskAssistantCommand(
            id: review.id, conversationID: conversationID, datasetID: review.datasetID, taskID: review.original.id,
            sourceMessageIDs: [review.sourceID], baseRevision: review.original.revision ?? 0,
            changes: [.init(field: .deadline, operation: .set, value: review.day.iso8601)], suggestedNote: false
        )
        do {
            try workspace.confirmMainAssistantDeadline(command, expectedTask: review.original)
            recordSaved(title: review.original.title)
            return true
        } catch ScopedTaskAssistantError.staleTask {
            clearDeadlineContext()
            workspace.reload()
            issue = .deadlineChanged
        } catch TaskFileStore.StoreError.staleSnapshot {
            clearDeadlineContext()
            workspace.reload()
            issue = .deadlineChanged
        } catch {
            issue = .deadlineSaveFailed
        }
        return false
    }

    func cancelRequest() {
        requestTask?.cancel()
        requestTask = nil
    }

    private func handleDeadline(_ text: String, intake: TaskIntake, sourceID: UUID) -> Bool {
        if let request = DeadlineRequest(text) {
            if let title = request.otherFieldTask, !workspace.taskRecords(named: title).isEmpty {
                clearDeadlineContext()
                messages.append(.init(role: .assistant, text: String(localized: "请打开对应的已有任务，在详情中修改该字段。")))
                return true
            }
            let day = deadlineDay(request.date, intake: intake)
            if request.title.isEmpty, let day, case .date(let id) = deadlineClarification,
               let task = workspace.taskRecord(id) {
                presentDeadline(task, day: day, sourceID: sourceID)
                return true
            }
            let namesKnownTask = !workspace.taskRecords(named: request.title).isEmpty
            guard request.hasDeadlineField || namesKnownTask || (request.isSchedulingVerb && day != nil) else { return false }
            resolveDeadlineTask(request.title, day: day, sourceID: sourceID)
            return true
        }
        switch deadlineClarification {
        case .title(let day), .selection(_, let day):
            guard !Self.isQuestion(text) else { return false }
            resolveDeadlineTask(Self.cleanTaskTitle(text), day: day, sourceID: sourceID)
            return true
        case .date(let id):
            guard !Self.isQuestion(text) else { return false }
            guard let task = workspace.taskRecord(id) else {
                clearDeadlineContext()
                issue = .deadlineChanged
                return true
            }
            presentDeadline(task, day: deadlineDay(text, intake: intake), sourceID: sourceID)
            return true
        case nil:
            return false
        }
    }

    private func deadlineDay(_ text: String, intake: TaskIntake) -> TaskDay? {
        ScopedTaskAssistantCommand.resolveDeadline(text, relativeTo: intake.now, timeZone: intake.timeZone)
    }

    private nonisolated static func isQuestion(_ text: String) -> Bool {
        text.contains("？") || text.contains("?") || text.firstMatch(
            of: #/^(?:如果|假如|假设|请问|如何|怎样|能否|可否|是否|什么|为什么|请解释|请翻译|请回答)/#
        ) != nil
    }

    private nonisolated static func cleanTaskTitle(_ text: String) -> String {
        text.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: #"「」『』“”"。！"#)))
    }

    private func resolveDeadlineTask(_ title: String, day: TaskDay?, sourceID: UUID) {
        let candidates = workspace.taskRecords(named: title)
        switch candidates.count {
        case 0:
            deadlineClarification = .title(day)
            messages.append(.init(role: .assistant, text: String(localized: "要改哪一项？请输入现有任务的完整标题。")))
        case 1:
            presentDeadline(candidates[0], day: day, sourceID: sourceID)
        default:
            deadlineClarification = .selection(candidates.map(\.id), day)
            messages.append(.init(role: .assistant, text: String(localized: "有同名任务。要修改哪一项？")))
        }
    }

    private func presentDeadline(_ task: TaskRecord, day: TaskDay?, sourceID: UUID) {
        guard let day, let datasetID = workspace.taskDatasetID else {
            deadlineClarification = .date(task.id)
            messages.append(.init(role: .assistant, text: String(localized: "「\(task.title)」的截止日期要改到哪天？")))
            return
        }
        deadlineClarification = nil
        deadlineReview = DeadlineReview(original: task, datasetID: datasetID, sourceID: sourceID, day: day)
        showsDeadlineReview = true
        messages.append(.init(role: .assistant, text: String(localized: "我准备了「\(task.title)」的截止日期修改。")))
    }

    private func clearDeadlineContext() {
        deadlineClarification = nil
        deadlineReview = nil
        showsDeadlineReview = false
    }

    private func recordSaved(title: String) {
        let receipt = TaskIntake.ConversationMessage(role: .assistant, text: String(localized: "已保存「\(title)」。"))
        messages.append(receipt)
        latestSavedReceiptID = receipt.id
        clearTaskContext()
        clearDeadlineContext()
        cloudHistory.removeAll()
        lastRequest = nil
        issue = nil
        actionID = UUID()
    }

    private func request() {
        guard let lastRequest else { return }
        let model: TaskIntake.Model
        do {
            model = try models.activeModel()
        } catch {
            models.refreshKeyStatus()
            synchronizeConnection()
            issue = .configuration
            return
        }
        let revision = connectionRevision
        let id = actionID
        issue = nil
        requestTask = Task { [weak self] in
            do {
                let result = try await lastRequest.intake.assistantConversation(lastRequest.messages, using: model)
                guard let self, !Task.isCancelled, self.finishRequest(for: id, revision: revision) else { return }
                self.receive(result)
            } catch {
                guard let self, !Task.isCancelled, self.finishRequest(for: id, revision: revision) else { return }
                self.issue = Self.issue(for: error)
            }
        }
    }

    private func finishRequest(for id: UUID, revision: UUID) -> Bool {
        guard id == actionID else { return false }
        if revision != models.connectionRevision {
            synchronizeConnection()
            return false
        }
        requestTask = nil
        return true
    }

    private func receive(_ result: TaskIntake.AssistantTurn) {
        switch result {
        case .reply(let text):
            appendModelMessage(text)
            clearTaskContext()
        case .task(let result):
            turn = result
            if let proposal = result.proposedTask {
                lastProposal = proposal
                proposalInputCount = userTaskInput.count
                clearDraft()
            }
            switch result {
            case .draft(let task):
                // Keep an acknowledgement in the model history so a later turn stays ordered.
                let receipt = String(localized: "待办草稿已准备好：\(task.title)")
                appendModelMessage(receipt)
                openDraft(for: actionID)
            case .question(let text, _, _):
                appendModelMessage(text)
            case .advice(let nextStep, let checks, _):
                let advice = ([nextStep] + checks.map { "• " + $0 }).joined(separator: "\n")
                appendModelMessage(advice, advice: [nextStep] + checks)
            }
        }
    }

    private func appendModelMessage(_ text: String, advice: [String] = []) {
        let message = TaskIntake.ConversationMessage(role: .assistant, text: text, advice: advice)
        messages.append(message)
        cloudHistory.append(message)
        modelMessageIDs.insert(message.id)
    }

    private func clearDraft() {
        draft = nil
        showsDraft = false
        draftInputCount = 0
        draftConnectionRevision = nil
    }

    private func clearTaskContext() {
        userTaskInput.removeAll()
        turn = nil
        lastProposal = nil
        proposalInputCount = 0
        clearDraft()
    }

    private func prepareDirectCapture(_ draft: TaskWorkspace.Editor, with replies: [String], locale: Locale) {
        let priorNotes = TaskRecord.notesAndDraftReference(TaskRecord.notesBeforeSuggestions(draft.record.notes))
        var notes = [priorNotes.facts] + replies
        var reference = [priorNotes.reference].compactMap { $0 }.filter { !$0.isEmpty }
        if !replies.isEmpty {
            if draft.record.plannedOn == draft.original.plannedOn, let date = draft.record.plannedOn?.date() {
                let day = date.formatted(.dateTime.year().month().day().locale(locale))
                reference.append(String(localized: "安排日期：\(day)"))
                draft.record.plannedOn = nil
            }
            if draft.record.dueOn == draft.original.dueOn, let date = draft.record.dueOn?.date() {
                let day = date.formatted(.dateTime.year().month().day().locale(locale))
                reference.append(String(localized: "截止日期：\(day)"))
                draft.record.dueOn = nil
            }
            if draft.record.reminderAt == draft.original.reminderAt, let date = draft.record.reminderAt {
                let minute = date.formatted(.dateTime.year().month().day().hour().minute().locale(locale))
                reference.append(String(localized: "提醒时间：\(minute)"))
                draft.record.reminderAt = nil
            }
            let originalTags = Set(draft.original.tagIds ?? [])
            let keptTags = draft.record.tagIds ?? []
            let names = workspace.tags.filter { keptTags.contains($0.id) && originalTags.contains($0.id) }.map(\.name)
            if !names.isEmpty {
                let labels = names.joined(separator: "、")
                reference.append(String(localized: "标签：\(labels)"))
                draft.record.tagIds = keptTags.filter { !originalTags.contains($0) }
            }
        }
        if !reference.isEmpty {
            notes.append(([TaskRecord.priorDraftReferenceHeading] + reference).joined(separator: "\n"))
        }
        draft.record.notes = notes.filter { !$0.isEmpty }.joined(separator: "\n\n")
    }

    private static func issue(for error: Error) -> Issue {
        switch error as? CloudTaskModelError {
        case .keyMissing, .keyStorage, .invalidKey: .configuration
        case .unclear: .unclear
        case .rejectedKey: .rejectedKey
        case .quota: .quota
        case .invalidResponse: .invalidResponse
        default: .requestFailed
        }
    }
}
