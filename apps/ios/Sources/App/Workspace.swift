import Foundation
import Observation

enum WorkspacePane {
    case tasks
    case assistant
}

enum WorkspaceAssistantRoute: Hashable {
    case main
    case task(UUID)
}

enum TaskScope: CaseIterable, Identifiable {
    case today
    case all

    var id: Self { self }
}

struct WorkspaceTask: Identifiable {
    var id = UUID()
    var title: String
    var deadline: Date?
    var plannedDay: Date? = nil
    var completedAt: Date? = nil
    var notes = ""
    var suggestions: [String] = []
    var tagIDs: Set<String> = []
    var reminderAt: Date?
    var attachmentIDs: [UUID] = []
    var version = 0
}

enum WorkspaceTaskListGroup: CaseIterable, Identifiable {
    case overdue, pending, future, completed

    var id: Self { self }
}

struct WorkspaceTaskListTarget: Identifiable {
    let datasetID: UUID
    let record: TaskRecord

    var id: UUID { record.id }
}

struct WorkspaceTaskFields: Equatable {
    var title = ""
    var deadline: Date?
    var plannedDay: Date?
    var notes = ""
    var tagIDs: Set<String> = []
    var reminderAt: Date?
    var attachmentIDs: [UUID] = []

    init(task: WorkspaceTask?, plannedDay: Date?, tagID: String?) {
        title = task?.title ?? ""
        deadline = task?.deadline
        self.plannedDay = task == nil ? plannedDay : task?.plannedDay
        notes = task?.notes ?? ""
        tagIDs = task?.tagIDs ?? Set([tagID].compactMap { $0 })
        reminderAt = task?.reminderAt
        attachmentIDs = task?.attachmentIDs ?? []
    }
}

struct WorkspaceTaskDetail {
    let id = UUID()
    let openedAsNew: Bool
    var taskID: UUID?
    var original: WorkspaceTaskFields
    var fields: WorkspaceTaskFields
    var writeDatasetID: UUID?
    var writeRecord: TaskRecord?
    var newTags: [TaskTag] = []
    var stagedAttachments: [WorkspaceAttachmentDraft] = []
    var voiceNeedsSave = false
    var createdFromVoice = false

    var fieldsForStorage: WorkspaceTaskFields {
        var normalized = fields
        if taskID == nil || normalized.title != original.title {
            normalized.title = normalized.title.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return normalized
    }
}

struct ConversationMessage: Identifiable {
    let id = UUID()
    let text: String
    var isUser = false
    var steps: [String] = []
    var choices: [TaskConversationChoice] = []
    var draftID: UUID? = nil
}

@MainActor
@Observable
final class Workspace {
    private typealias Turn = TaskConversationTurn<TaskConversationDraft>

    struct CompletedDay: Identifiable {
        let day: Date
        let tasks: [WorkspaceTask]
        var id: Date { day }
    }

    struct Recommendation: Identifiable {
        let task: WorkspaceTask
        let reason: String
        let score: Int
        var id: UUID { task.id }
    }

    struct AssistantProblem {
        let text: String
        var offersSettings = false
    }

    enum TaskDetailSaveState: Equatable {
        case idle, pending, saved, failed
    }

    enum TodayVoiceResult: Equatable {
        case created, createdReminderExpired, configureModel, retryCapture, retrySave, replacedLibrary
    }

    private struct TodayVoiceDraft {
        let id = UUID()
        let datasetID: UUID
        let source: String
        let recordedAt: Date
        let timeZone: TimeZone
        var task: TaskIntake.NewTask?
    }

    private struct AssistantRequest {
        let intake: TaskIntake
        let messages: [TaskIntake.ConversationMessage]
    }

    private struct RecommendationUndo {
        let taskID: UUID
        let version: Int
        let previousDay: Date?
        let plannedDay: Date
    }

    var pane: WorkspacePane = .tasks
    var scope: TaskScope = .today
    var tagFilterID: String?
    var composer = ""
    private(set) var tasks: [WorkspaceTask]
    private(set) var messages: [ConversationMessage] = []
    private(set) var taskDetail: WorkspaceTaskDetail?
    private(set) var taskTitleIsMissing = false
    private(set) var taskTitleIsTooLong = false
    private(set) var taskReminderIsPast = false
    private(set) var taskDetailSaveError: String?
    private(set) var taskDetailNeedsReload = false
    private(set) var taskDetailSaveState = TaskDetailSaveState.idle
    private(set) var taskDetailValidationRequest: UUID?
    @ObservationIgnored private var taskDetailAutoSave: Task<Void, Never>?
    @ObservationIgnored private var taskDetailComposing = false
    @ObservationIgnored private var taskDetailConfirmationPending = false
    @ObservationIgnored private var taskDetailImporting = false
    private(set) var storageNotice: String?
    private(set) var todayVoiceResult: TodayVoiceResult?
    private(set) var todayVoiceTaskID: UUID?
    private(set) var isPreparingTodayVoice = false
    private var todayVoiceDraft: TodayVoiceDraft?
    private(set) var assistantRoute: WorkspaceAssistantRoute = .main
    private let taskAssistantStore = ScopedTaskAssistantStore()
    private static let sampleTags = [
        TaskTag(id: "demo:work", name: "工作", color: .blue),
        TaskTag(id: "demo:life", name: "生活", color: .green)
    ]
    private(set) var tags = TaskTag.builtIn
    private(set) var reviewID: UUID?
    private(set) var savedTaskID: UUID?
    private(set) var draftError: String?
    private(set) var activeQuestionID: UUID?
    private(set) var assistantProblem: AssistantProblem?
    private(set) var isRequestingAssistant = false
    private var recommendationUndo: RecommendationUndo?

    private var drafts = TaskConversationDrafts()
    private var pendingRescheduleTaskID: UUID?
    private var releaseDeadline: Date?
    private var assistantHistory: [TaskIntake.ConversationMessage] = []
    private var failedRequest: AssistantRequest?
    let models: TaskModelSettings?
    private let store: TaskFileStore?
    private var snapshot: TaskSnapshot?
    private var snapshotIsNew = false
    private var taskListOrder: WorkspaceTaskOrder?
    let reminders: TaskReminders?
    private let clock: () -> Date
    let calendar: Calendar

    init(clock: @escaping () -> Date = Date.init, calendar: Calendar = .autoupdatingCurrent,
         store: TaskFileStore? = nil, reminders: TaskReminders? = nil, models: TaskModelSettings? = nil) {
        self.clock = clock
        self.calendar = calendar
        self.store = store
        self.reminders = reminders
        self.models = models
        tasks = []
        if store != nil {
            reloadTasks()
        } else {
            tasks = sampleTasks(asOf: now)
            tags += Self.sampleTags
            let data = TaskSnapshot(tasks: tasks.map { $0.record(previous: nil, timeZone: calendar.timeZone, now: now) },
                                    tags: Self.sampleTags)
            snapshot = data
            taskAssistantStore.setScope(datasetID: data.datasetId, directory: nil)
        }
    }

    private func sampleTasks(asOf date: Date) -> [WorkspaceTask] {
        let today = calendar.startOfDay(for: date)
        return [
            WorkspaceTask(title: "核对项目预算", deadline: today, tagIDs: [TaskTag.importantId, "demo:work"]),
            WorkspaceTask(title: "回复设计评审意见", deadline: today, tagIDs: [TaskTag.urgentId, "demo:work"]),
            WorkspaceTask(title: "买咖啡豆", deadline: nil, plannedDay: today, tagIDs: ["demo:life"]),
            WorkspaceTask(title: "合同发给法务审核", deadline: calendar.date(byAdding: .day, value: 1, to: today),
                          tagIDs: ["demo:work"]),
            WorkspaceTask(title: "对齐本周发布范围", deadline: today, completedAt: date, tagIDs: ["demo:work"])
        ]
    }

    var now: Date { clock() }
    var storageUnavailable: Bool { store != nil && snapshot == nil }
    var reminderNotice: String? { taskDetail == nil ? reminders?.notice : nil }
    var assistantDatasetID: UUID? { snapshot?.datasetId }

    var backupStore: TaskFileStore? { store }
    private(set) var needsRecovery = false
    var weeklyReview: String? { snapshot?.weeklyReview(through: TaskDay(now, timeZone: calendar.timeZone)) }

    func restorePrevious() {
        guard needsRecovery, let snapshot, let store else { return }
        do {
            try store.restorePrevious(matching: snapshot)
            reloadTasks()
        } catch {
            storageNotice = String(localized: "无法恢复，请检查备份和附件。原件已保留。")
        }
    }

    func reloadTasks() {
        guard let store else { return }
        do {
            let loaded = try store.load()
            needsRecovery = loaded.recovered
            if !loaded.isNew || !snapshotIsNew { installSnapshot(loaded.snapshot, isNew: loaded.isNew) }
            storageNotice = loaded.recovered ? String(localized: "当前显示上一版，请确认恢复后再编辑。") : nil
            refreshReminders()
        } catch {
            storageNotice = String(localized: "无法读取本机任务，原有数据已保留。")
        }
    }

    private func installSnapshot(_ data: TaskSnapshot, isNew: Bool = false) {
        if let snapshot, data.datasetId != snapshot.datasetId { assistantRoute = .main }
        if let id = todayVoiceTaskID,
           snapshot?.datasetId != data.datasetId || !data.tasks.contains(where: { $0.id == id }) {
            dismissTodayVoiceReceipt()
        }
        snapshot = data
        snapshotIsNew = isNew
        taskAssistantStore.setScope(datasetID: data.datasetId, directory: store?.directory)
        tasks = data.tasks.map { WorkspaceTask(record: $0, timeZone: calendar.timeZone) }
        tags = TaskTag.builtIn + (data.tags ?? [])
        if let store { taskListOrder = try? WorkspaceTaskOrder.load(for: data.datasetId, in: store) }
    }

    func refreshReminders() {
        guard let snapshot else { return }
        reminders?.update(tasks: snapshot.tasks, mayAskPermission: false, reconcilePending: true)
    }

    func dismissNotices() {
        if !storageUnavailable { storageNotice = nil }
        reminders?.dismissNotice()
    }

    private func commitTasks(_ nextTasks: [WorkspaceTask], retryReminder: UUID? = nil) throws {
        guard var next = snapshot else { throw CocoaError(.fileReadUnknown) }
        var writeBase: TaskFileStore.WriteBase?
        if let store {
            let loaded = try store.load()
            guard !loaded.recovered,
                  loaded.isNew ? snapshotIsNew : loaded.snapshot.snapshotId == next.snapshotId
            else { throw TaskFileStore.StoreError.staleSnapshot }
            writeBase = loaded.isNew ? .empty : .persisted(loaded.snapshot)
        }
        let previous = Dictionary(next.tasks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        next.tasks = nextTasks.map { $0.record(previous: previous[$0.id], timeZone: calendar.timeZone, now: now) }
        snapshot = try writeSnapshot(next, replacing: writeBase, retryReminder: retryReminder)
        snapshotIsNew = false
        tasks = nextTasks
    }

    private func writeSnapshot(_ draft: TaskSnapshot, replacing base: TaskFileStore.WriteBase?,
                               adding attachments: [AttachmentSelection] = [], retryReminder: UUID? = nil) throws -> TaskSnapshot {
        var next = draft
        next.snapshotId = UUID()
        let saved = try store?.save(next, adding: attachments, replacing: base) ?? next
        let hasReminder = retryReminder.map { id in saved.tasks.contains { $0.id == id && $0.reminderAt != nil } } ?? false
        reminders?.update(tasks: saved.tasks, mayAskPermission: hasReminder, retryID: retryReminder)
        storageNotice = nil
        return saved
    }

    private struct TaskDetailConflict: Error {}

    private func taskWriteBase(datasetID: UUID?) throws -> (TaskSnapshot, TaskFileStore.WriteBase?) {
        guard let snapshot else { throw CocoaError(.fileReadUnknown) }
        guard snapshot.datasetId == datasetID else { throw TaskDetailConflict() }
        guard let store else { return (snapshot, nil) }
        let loaded = try store.load()
        guard !loaded.recovered else { throw CocoaError(.fileReadCorruptFile) }
        if loaded.isNew, snapshotIsNew {
            return (snapshot, .empty)
        }
        let latest = loaded.snapshot
        guard !loaded.isNew, latest.datasetId == datasetID else { throw TaskDetailConflict() }
        return (latest, .persisted(latest))
    }

    private func taskDetailWriteBase(_ detail: WorkspaceTaskDetail) throws -> (TaskSnapshot, TaskFileStore.WriteBase?) {
        let (latest, base) = try taskWriteBase(datasetID: detail.writeDatasetID)
        guard store != nil else { return (latest, base) }
        if let id = detail.taskID {
            guard let opened = detail.writeRecord, let current = latest.tasks.first(where: { $0.id == id }),
                  opened.withStoredDatePrecision == current else { throw TaskDetailConflict() }
        }
        return (latest, base)
    }

    var conversationTask: WorkspaceTask? {
        guard case let .task(id) = assistantRoute else { return nil }
        return tasks.first { $0.id == id }
    }
    var detailTask: WorkspaceTask? { tasks.first { $0.id == taskDetail?.taskID } }
    var detailTags: [TaskTag] { tags + (taskDetail?.newTags ?? []) }
    var review: TaskConversationDraft? { reviewID.flatMap(draft) }
    var openTasks: [WorkspaceTask] {
        let pending = tasks.filter { $0.completedAt == nil }
        if scope == .all {
            guard let tagFilterID else { return pending }
            return pending.filter { $0.tagIDs.contains(tagFilterID) }
        }
        return pending.filter(isOnToday).sorted { priority(of: $0) > priority(of: $1) }
    }
    var completedToday: [WorkspaceTask] {
        tasks.filter { $0.completedAt.map { calendar.isDate($0, inSameDayAs: now) } ?? false }
    }

    private var orderedListTasks: [WorkspaceTask] {
        guard let ids = taskListOrder?.taskIDs else { return tasks }
        let previouslyOrdered = Set(ids)
        let byID = Dictionary(tasks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return tasks.filter { !previouslyOrdered.contains($0.id) } + ids.compactMap { byID[$0] }
    }

    private func taskListGroup(_ task: WorkspaceTask) -> WorkspaceTaskListGroup {
        if task.completedAt != nil { return .completed }
        let today = calendar.startOfDay(for: now)
        if let due = task.deadline, calendar.startOfDay(for: due) < today { return .overdue }
        if isOnToday(task) { return .pending }
        let dates = [task.deadline, task.plannedDay].compactMap { $0 }
        return dates.contains { calendar.startOfDay(for: $0) > today } ? .future : .pending
    }

    func taskListTasks(in group: WorkspaceTaskListGroup) -> [WorkspaceTask] {
        orderedListTasks.filter { task in
            (tagFilterID.map { task.tagIDs.contains($0) } ?? true) && taskListGroup(task) == group
        }
    }

    @discardableResult
    func moveTaskListTasks(in group: WorkspaceTaskListGroup, from offsets: IndexSet, to destination: Int,
                           expectedIDs: [UUID], expectedFilter: String?) -> Bool {
        guard scope == .all, group != .completed, !offsets.isEmpty, let snapshot,
              offsets.allSatisfy({ expectedIDs.indices.contains($0) }),
              (0...expectedIDs.count).contains(destination) else { return false }
        guard expectedFilter == tagFilterID, taskListTasks(in: group).map(\.id) == expectedIDs else {
            storageNotice = String(localized: "清单已在别处更新。请重新排序。")
            return false
        }

        let moving = offsets.map { expectedIDs[$0] }
        var reordered = expectedIDs.enumerated().filter { !offsets.contains($0.offset) }.map(\.element)
        reordered.insert(contentsOf: moving, at: destination - offsets.count(where: { $0 < destination }))
        guard reordered != expectedIDs else { return false }
        let slotReplacement = Dictionary(zip(expectedIDs, reordered), uniquingKeysWith: { first, _ in first })
        let ids = orderedListTasks.map { slotReplacement[$0.id] ?? $0.id }
        let order = WorkspaceTaskOrder(datasetID: snapshot.datasetId, taskIDs: ids)
        do {
            if let store { try order.save(in: store, snapshot: snapshot, replacing: taskListOrder) }
            taskListOrder = order
            storageNotice = nil
            return true
        } catch TaskFileStore.StoreError.staleSnapshot {
            reloadTasks()
            storageNotice = String(localized: "清单已在别处更新。请重新排序。")
        } catch {
            storageNotice = String(localized: "无法保存清单顺序。请重试。")
        }
        return false
    }

    func taskListTarget(_ id: UUID) -> WorkspaceTaskListTarget? {
        guard let snapshot, let record = snapshot.tasks.first(where: { $0.id == id }) else { return nil }
        return WorkspaceTaskListTarget(datasetID: snapshot.datasetId, record: record)
    }

    func planListTaskToday(_ target: WorkspaceTaskListTarget) {
        let planned = TaskDay(now, timeZone: calendar.timeZone)
        updateListTask(target, failure: "无法安排任务，请重试。") { tasks, index in
            guard tasks[index].completedAt == nil, tasks[index].plannedOn != planned, tasks[index].dueOn != planned else { return false }
            tasks[index].plannedOn = planned
            tasks[index].updatedAt = now
            tasks[index].revision = (tasks[index].revision ?? 0) + 1
            return true
        }
    }

    func deleteListTask(_ target: WorkspaceTaskListTarget) {
        if updateListTask(target, failure: "无法删除任务，请重试。", change: { tasks, index in
            tasks.remove(at: index)
            return true
        }) {
            finishDeletingTask(target.id)
        }
    }

    func openListTaskReminder(_ target: WorkspaceTaskListTarget) -> UUID? {
        guard scope == .all, target.record.completedAt == nil else { return nil }
        do {
            _ = try listTaskWriteBase(target)
            openTaskDetail(target.id)
            return taskDetail?.taskID == target.id ? taskDetail?.id : nil
        } catch is TaskDetailConflict {
            showListTaskConflict()
        } catch {
            storageNotice = String(localized: "无法读取本机任务，原有数据已保留。")
        }
        return nil
    }

    private func listTaskWriteBase(_ target: WorkspaceTaskListTarget) throws -> (TaskSnapshot, TaskFileStore.WriteBase?, Int) {
        let (latest, base) = try taskWriteBase(datasetID: target.datasetID)
        guard let index = latest.tasks.firstIndex(where: { $0.id == target.id }),
              latest.tasks[index].withStoredDatePrecision == target.record.withStoredDatePrecision else {
            throw TaskDetailConflict()
        }
        return (latest, base, index)
    }

    private func showListTaskConflict() {
        reloadTasks()
        storageNotice = String(localized: "任务或任务库已在别处更新。请重新操作。")
    }

    @discardableResult
    private func updateListTask(_ target: WorkspaceTaskListTarget, failure: String.LocalizationValue,
                                change: (inout [TaskRecord], Int) -> Bool) -> Bool {
        guard scope == .all else { return false }
        if taskDetail?.taskID == target.id && taskDetailHasEdits {
            storageNotice = String(localized: "请先保存或放弃这项任务的编辑。")
            return false
        }
        do {
            var (latest, base, index) = try listTaskWriteBase(target)
            guard change(&latest.tasks, index) else { return false }
            installSnapshot(try writeSnapshot(latest, replacing: base))
            return true
        } catch is TaskDetailConflict {
            showListTaskConflict()
        } catch TaskFileStore.StoreError.staleSnapshot {
            showListTaskConflict()
        } catch {
            storageNotice = String(localized: failure)
        }
        return false
    }

    var recommendations: [Recommendation] {
        let today = calendar.startOfDay(for: now)
        guard let tomorrow = calendar.date(byAdding: .day, value: 1, to: today) else { return [] }
        let untouchedSamples = store == nil ? [] : Set((snapshot?.tasks ?? []).filter(isUntouchedSample).map(\.id))
        let pending = tasks.filter { $0.completedAt == nil && !untouchedSamples.contains($0.id) }
        let openToday = pending.count(where: isOnToday)
        let limit = openToday < 4 ? 3 : openToday < 7 ? 2 : 1
        return pending.compactMap { task -> Recommendation? in
            guard !isOnToday(task) else { return nil }
            let dueTomorrow = task.deadline.map { calendar.isDate($0, inSameDayAs: tomorrow) } ?? false
            let important = task.tagIDs.contains(TaskTag.importantId)
            let urgent = task.tagIDs.contains(TaskTag.urgentId)
            let carriedOver = task.plannedDay.map { $0 < today } ?? false
            let base = (dueTomorrow ? 4 : 0) + (important ? 3 : 0) + (urgent ? 2 : 0) + (carriedOver ? 1 : 0)
            guard base > 0 else { return nil }
            let handoff = handoffReason(for: task, dueTomorrow: dueTomorrow)
            let reason: String
            if let handoff { reason = handoff }
            else if dueTomorrow { reason = String(localized: "明天截止，今天可以先推进。") }
            else if important { reason = String(localized: "标为重要，可以安排一段时间处理。") }
            else if urgent { reason = String(localized: "标为紧急，可以先确认下一步。") }
            else { reason = String(localized: "先前已安排，今天可以继续。") }
            return Recommendation(task: task, reason: reason, score: base + (handoff == nil ? 0 : 2))
        }
        .sorted { $0.score > $1.score }
        .prefix(limit)
        .map { $0 }
    }

    private func isUntouchedSample(_ record: TaskRecord) -> Bool {
        guard record.completedAt == nil, record.createdAt == record.updatedAt,
              Self.sampleTags.contains(where: { record.tagIds?.contains($0.id) == true }),
              let sample = sampleTasks(asOf: record.createdAt).first(where: { $0.title == record.title })
        else { return false }
        let earliest = TaskDay(record.createdAt.addingTimeInterval(-12 * 3_600), timeZone: .gmt)
        let latest = TaskDay(record.createdAt.addingTimeInterval(14 * 3_600), timeZone: .gmt)
        let originalDays = (0...2).compactMap { earliest.addingDays($0) }.filter { $0 <= latest }
        let creationDay = calendar.startOfDay(for: record.createdAt)
        let deadlineOffset = sample.deadline.flatMap { calendar.dateComponents([.day], from: creationDay, to: $0).day }
        var expected = sample.record(previous: nil, timeZone: calendar.timeZone, now: record.createdAt)
        expected.id = record.id
        return originalDays.contains { day in
            var candidate = expected
            candidate.dueOn = deadlineOffset.flatMap { day.addingDays($0) }
            candidate.plannedOn = sample.plannedDay == nil ? nil : day
            return candidate == record
        }
    }

    private func handoffReason(for task: WorkspaceTask, dueTomorrow: Bool) -> String? {
        let notes = snapshot?.tasks.first { $0.id == task.id }?.notesForContext ?? task.notes
        let text = task.title + "\n" + notes
        let negations = ["取消", "不需要", "无需", "不用", "不必", "不发", "不交", "不给", "不请"]
        guard !negations.contains(where: text.contains) else { return nil }
        let clauses = notes.split { $0.isNewline || "，。；;,.！!".contains($0) }
            .map { $0.trimmingCharacters(in: .whitespaces) }
        let legalReview = task.title.contains("给法务审核") || task.title.hasPrefix("请法务审核") || clauses.contains {
            ["需要交给法务", "需要发给法务", "需提交给法务", "请法务审核"].contains(where: $0.hasPrefix)
        }
        if legalReview {
            return dueTomorrow ? String(localized: "明天截止，今天发出可以给法务留出审核时间。")
                : String(localized: "今天发出可以给法务留出审核时间。")
        }
        if clauses.contains(where: { clause in
            ["请对方审核", "请对方签字", "需要对方确认", "需要对方回复"].contains(where: clause.hasPrefix)
        }) {
            return dueTomorrow ? String(localized: "明天截止，今天联系可以给对方留出回复时间。")
                : String(localized: "今天联系可以给对方留出回复时间。")
        }
        return nil
    }

    var canUndoRecommendation: Bool {
        guard let undo = recommendationUndo, calendar.isDate(undo.plannedDay, inSameDayAs: now) else { return false }
        return tasks.contains { $0.id == undo.taskID && $0.version == undo.version }
    }

    func acceptRecommendation(_ id: UUID) {
        guard recommendations.contains(where: { $0.id == id }),
              let index = tasks.firstIndex(where: { $0.id == id }) else { return }
        let day = calendar.startOfDay(for: now)
        let previous = tasks[index].plannedDay
        var next = tasks
        next[index].plannedDay = day
        next[index].version += 1
        do {
            try commitTasks(next)
            recommendationUndo = RecommendationUndo(taskID: id, version: next[index].version,
                                                    previousDay: previous, plannedDay: day)
        } catch {
            storageNotice = String(localized: "无法保存今天的安排。请重试。")
        }
    }

    func undoRecommendation() {
        guard canUndoRecommendation, let undo = recommendationUndo,
              let index = tasks.firstIndex(where: { $0.id == undo.taskID }) else { return }
        var next = tasks
        next[index].plannedDay = undo.previousDay
        next[index].version += 1
        do {
            try commitTasks(next)
            recommendationUndo = nil
        } catch {
            storageNotice = String(localized: "无法撤销今天的安排。请重试。")
        }
    }
    var completedHistory: [CompletedDay] {
        let today = calendar.startOfDay(for: now)
        let records = tasks.compactMap { task -> (task: WorkspaceTask, completedAt: Date)? in
            guard let completedAt = task.completedAt, completedAt < today else { return nil }
            return (task, completedAt)
        }
        let byDay = Dictionary(grouping: records) { calendar.startOfDay(for: $0.completedAt) }
        return byDay.sorted { $0.key > $1.key }.map { day, entries in
            CompletedDay(day: day, tasks: entries.sorted { $0.completedAt > $1.completedAt }.map(\.task))
        }
    }

    func isOnToday(_ task: WorkspaceTask) -> Bool {
        isOnToday(deadline: task.deadline, plannedDay: task.plannedDay)
    }

    private func isOnToday(deadline: Date?, plannedDay: Date?) -> Bool {
        [deadline, plannedDay].contains { day in
            day.map { calendar.isDate($0, inSameDayAs: now) } ?? false
        }
    }

    var canPlanTaskDetailToday: Bool {
        guard let detail = taskDetail, detailTask?.completedAt == nil else { return false }
        return !isOnToday(deadline: detail.fields.deadline, plannedDay: detail.fields.plannedDay)
    }

    func planTaskDetailToday() {
        guard canPlanTaskDetailToday else { return }
        let today = calendar.startOfDay(for: now)
        updateTaskDetail { $0.plannedDay = today }
    }

    private func priority(of task: WorkspaceTask) -> Int {
        (task.tagIDs.contains(TaskTag.importantId) ? 2 : 0) + (task.tagIDs.contains(TaskTag.urgentId) ? 1 : 0)
    }

    func openTaskDetail(_ id: UUID? = nil) {
        pane = .tasks
        guard !storageUnavailable else { return }
        if let taskDetail, taskDetail.taskID == id {
            if id == todayVoiceTaskID { dismissTodayVoiceReceipt() }
            return
        }
        guard commitTaskDetail(navigating: true) else { return }
        let task = tasks.first { $0.id == id }
        guard id == nil || task != nil else { return }
        let fields = WorkspaceTaskFields(task: task, plannedDay: scope == .today ? calendar.startOfDay(for: now) : nil,
                                         tagID: scope == .all ? tagFilterID : nil)
        showTaskDetail(id, fields: fields)
        if id == todayVoiceTaskID { dismissTodayVoiceReceipt() }
    }

    private func showTaskDetail(_ id: UUID?, fields: WorkspaceTaskFields, createdFromVoice: Bool = false) {
        taskTitleIsMissing = false
        taskTitleIsTooLong = false
        taskReminderIsPast = false
        taskDetailSaveError = nil
        taskDetailNeedsReload = false
        taskDetailSaveState = .idle
        taskDetailValidationRequest = nil
        taskDetailComposing = false
        taskDetailConfirmationPending = false
        taskDetailImporting = false
        cancelTaskDetailAutoSave()
        taskDetail = WorkspaceTaskDetail(openedAsNew: id == nil, taskID: id, original: fields, fields: fields,
                                        writeDatasetID: snapshot?.datasetId,
                                        writeRecord: snapshot?.tasks.first { $0.id == id },
                                        createdFromVoice: createdFromVoice)
    }

    func updateTaskDetail(_ edit: (inout WorkspaceTaskFields) -> Void) {
        guard var detail = taskDetail else { return }
        let previousReminder = detail.fields.reminderAt
        edit(&detail.fields)
        guard detail.fields != taskDetail?.fields else { return }
        taskDetail = detail
        let title = detail.fieldsForStorage.title
        if !title.isEmpty { taskTitleIsMissing = false }
        taskTitleIsTooLong = !title.isEmpty && title != detail.original.title
            && !ScopedTaskAssistantCommand.validTitle(title)
        if detail.fields.reminderAt != previousReminder {
            taskReminderIsPast = false
        }
        scheduleTaskDetailAutoSave()
    }

    func setTaskDetailComposing(_ composing: Bool, detailID: UUID) {
        guard taskDetail?.id == detailID, taskDetailComposing != composing else { return }
        taskDetailComposing = composing
        scheduleTaskDetailAutoSave()
    }

    func setTaskDetailConfirmationPending(_ pending: Bool, detailID: UUID) {
        guard taskDetail?.id == detailID, taskDetailConfirmationPending != pending else { return }
        taskDetailConfirmationPending = pending
        scheduleTaskDetailAutoSave()
    }

    func setTaskDetailImporting(_ importing: Bool, detailID: UUID) {
        guard taskDetail?.id == detailID else { return }
        taskDetailImporting = importing
    }

    private func cancelTaskDetailAutoSave() {
        taskDetailAutoSave?.cancel()
        taskDetailAutoSave = nil
    }

    private func scheduleTaskDetailAutoSave() {
        cancelTaskDetailAutoSave()
        guard let detail = taskDetail else { return }
        guard taskDetailHasEdits else {
            if !taskDetailNeedsReload {
                if taskDetailSaveState == .failed {
                    taskDetailSaveError = nil
                }
                taskDetailSaveState = detail.taskID == nil ? .idle : .saved
            }
            return
        }
        guard !taskDetailNeedsReload, taskDetailSaveState != .failed else { return }
        guard !taskDetailConfirmationPending, !taskDetailComposing,
              !detail.fieldsForStorage.title.isEmpty, !taskTitleIsTooLong else {
            taskDetailSaveState = .idle
            return
        }
        taskDetailSaveState = .pending
        let detailID = detail.id
        taskDetailAutoSave = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(650)) } catch { return }
            guard let self, self.taskDetail?.id == detailID else { return }
            self.taskDetailAutoSave = nil
            self.commitTaskDetail()
        }
    }

    func flushTaskDetailForBackground() {
        guard taskDetailHasEdits else { return }
        commitTaskDetail(flushingConfirmedText: true)
    }

    var hasPendingTodayVoiceTask: Bool { todayVoiceDraft != nil }

    func prepareTodayVoice() -> Bool {
        guard scope == .today, taskDetail == nil, !hasPendingTodayVoiceTask,
              !storageUnavailable else { return false }
        guard models?.assistantProvider != nil else {
            todayVoiceResult = .configureModel
            return false
        }
        todayVoiceResult = nil
        todayVoiceTaskID = nil
        return true
    }

    func createTodayTaskFromVoice(_ source: String) async {
        guard !source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              prepareTodayVoice(), let datasetID = snapshot?.datasetId else { return }
        todayVoiceDraft = TodayVoiceDraft(datasetID: datasetID, source: source, recordedAt: now, timeZone: calendar.timeZone)
        await retryTodayVoiceTask()
    }

    func retryTodayVoiceTask() async {
        guard var draft = todayVoiceDraft, !isPreparingTodayVoice else { return }
        isPreparingTodayVoice = true
        defer { isPreparingTodayVoice = false }
        todayVoiceResult = nil

        guard snapshot?.datasetId == draft.datasetID else {
            todayVoiceResult = .replacedLibrary
            return
        }
        if draft.task == nil {
            guard let models, models.assistantProvider != nil else {
                todayVoiceResult = .configureModel
                return
            }
            let connection = models.connectionRevision
            let intake = TaskIntake(now: draft.recordedAt, timeZone: draft.timeZone)
            do {
                let task = try await intake.captureTask(draft.source, using: models.activeModel())
                try Task.checkCancellation()
                guard models.connectionRevision == connection else {
                    todayVoiceResult = models.assistantProvider == nil ? .configureModel : .retryCapture
                    return
                }
                draft.task = task
                todayVoiceDraft = draft
            } catch {
                todayVoiceResult = models.assistantProvider == nil ? .configureModel : .retryCapture
                return
            }
        }
        guard let parsed = draft.task else { return }
        do {
            var (latest, base) = try taskWriteBase(datasetID: draft.datasetID)
            if !latest.tasks.contains(where: { $0.id == draft.id }) {
                let zone = calendar.timeZone
                let title = parsed.title.trimmingCharacters(in: .whitespacesAndNewlines)
                guard ScopedTaskAssistantCommand.validTitle(title) else {
                    todayVoiceDraft?.task = nil
                    todayVoiceResult = .retryCapture
                    return
                }
                var notes = parsed.notes
                if let fullTitle = parsed.fullTitle, !notes.contains(fullTitle) {
                    if !notes.isEmpty { notes += "\n\n" }
                    notes += fullTitle
                }
                let matchedTags = parsed.matchingTagIDs(in: TaskTag.builtIn + (latest.tags ?? []), from: draft.source)
                let task = WorkspaceTask(
                    id: draft.id, title: title, deadline: parsed.dueOn?.date(in: zone),
                    plannedDay: (parsed.plannedOn ?? TaskDay(draft.recordedAt, timeZone: draft.timeZone)).date(in: zone),
                    notes: notes, tagIDs: Set(matchedTags),
                    reminderAt: parsed.reminderAt
                )
                latest.tasks.insert(task.record(previous: nil, timeZone: zone, now: now), at: 0)
                let schedulesReminder = task.reminderAt.map { $0 > now } ?? false
                latest = try writeSnapshot(latest, replacing: base, retryReminder: schedulesReminder ? draft.id : nil)
            }
            installSnapshot(latest)
            savedTaskID = draft.id
            todayVoiceTaskID = draft.id
            todayVoiceDraft = nil
            let reminderExpired = parsed.reminderAt.map { $0 <= now } ?? false
            todayVoiceResult = reminderExpired ? .createdReminderExpired : .created
        } catch is TaskDetailConflict {
            todayVoiceResult = .replacedLibrary
        } catch {
            todayVoiceResult = .retrySave
        }
    }

    func discardTodayVoiceTask() {
        guard !isPreparingTodayVoice else { return }
        todayVoiceDraft = nil
        todayVoiceResult = nil
        todayVoiceTaskID = nil
    }

    func openTodayVoiceReceipt() {
        guard let id = todayVoiceTaskID else { return }
        reloadTasks()
        guard todayVoiceTaskID == id else { return }
        openTaskDetail(id)
    }

    func dismissTodayVoiceReceipt() {
        guard todayVoiceTaskID != nil else { return }
        todayVoiceTaskID = nil
        todayVoiceResult = nil
    }

    func createTaskFromVoice(_ source: String, detailID: UUID) async throws {
        guard let detail = taskDetail, detail.id == detailID, detail.openedAsNew, !detail.createdFromVoice else {
            throw CancellationError()
        }
        guard let models, let provider = models.assistantProvider else {
            throw CloudTaskModelError.keyMissing
        }
        let selection = models.selectedModel(for: provider)
        let intake = TaskIntake(now: now, timeZone: calendar.timeZone)
        let task = try await intake.captureTask(source, using: models.activeModel())
        try Task.checkCancellation()
        guard taskDetail?.id == detailID, taskDetail?.writeDatasetID == detail.writeDatasetID else { throw CancellationError() }
        guard models.assistantProvider == provider, models.selectedModel(for: provider) == selection else {
            throw CloudTaskModelError.keyMissing
        }
        let original = detail.fields
        let tags = task.matchingTagIDs(in: detailTags, from: source)
        let timeZone = calendar.timeZone
        let reminder = task.reminderAt.flatMap { $0 > now ? $0 : nil }
        updateTaskDetail { fields in
            let appliesTitle = original.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && fields.title == original.title
            if appliesTitle {
                fields.title = task.title
            }
            if original.notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && fields.notes == original.notes {
                fields.notes = task.notes
            }
            if appliesTitle, let fullTitle = task.fullTitle, !fields.notes.contains(fullTitle) {
                if !fields.notes.isEmpty { fields.notes += "\n\n" }
                fields.notes += fullTitle
            }
            if original.deadline == nil && fields.deadline == nil { fields.deadline = task.dueOn?.date(in: timeZone) }
            if fields.plannedDay == original.plannedDay, original.plannedDay == detail.original.plannedDay,
               let planned = task.plannedOn?.date(in: timeZone) { fields.plannedDay = planned }
            if original.reminderAt == nil && fields.reminderAt == nil { fields.reminderAt = reminder }
            if fields.tagIDs == original.tagIDs { fields.tagIDs.formUnion(tags) }
        }
        taskDetail?.voiceNeedsSave = true
        saveNewVoiceTask(detailID: detailID)
    }

    func saveNewVoiceTask(detailID: UUID) {
        guard let detail = taskDetail, detail.id == detailID, detail.voiceNeedsSave else { return }
        saveCurrentTaskDetail()
    }

    var taskDetailHasEdits: Bool {
        guard let detail = taskDetail else { return false }
        return detail.fieldsForStorage != detail.original
    }

    var taskDetailReminderDelivery: TaskReminders.Delivery? {
        guard let detail = taskDetail, let id = detail.taskID, !taskDetailHasEdits else { return nil }
        if let reminder = detail.original.reminderAt, reminder <= now { return .expired }
        return reminders?.deliveries[id]
    }

    @discardableResult
    func saveCurrentTaskDetail(recheckReminder: Bool = false) -> Bool {
        guard taskDetail != nil else { return false }
        return commitTaskDetail(requireTitle: true, recheckReminder: recheckReminder)
    }

    @discardableResult
    private func commitTaskDetail(requireTitle: Bool = false, recheckReminder: Bool = false,
                                  navigating: Bool = false, flushingConfirmedText: Bool = false) -> Bool {
        guard var detail = taskDetail else { return true }
        let changed = taskDetailHasEdits
        guard !taskDetailConfirmationPending, !taskDetailComposing || flushingConfirmedText,
              !taskDetailNeedsReload || (!changed && !recheckReminder),
              !navigating || !taskDetailImporting else { return false }
        cancelTaskDetailAutoSave()
        let saved = saveTaskDetail(requireTitle: requireTitle, recheckReminder: recheckReminder)
        guard saved.success else {
            if taskDetailSaveError != nil { taskDetailSaveState = .failed }
            else { taskDetailSaveState = .idle }
            if navigating && (taskTitleIsMissing || taskTitleIsTooLong || taskReminderIsPast) {
                taskDetailValidationRequest = UUID()
            }
            return false
        }
        guard let id = saved.taskID, let task = tasks.first(where: { $0.id == id }) else { return true }
        if changed || recheckReminder {
            let fields = WorkspaceTaskFields(task: task, plannedDay: nil, tagID: nil)
            let currentTitle = detail.fields.title
            detail.taskID = id
            detail.original = fields
            detail.fields = fields
            // Preserve the active editor's caret when storage trims surrounding whitespace.
            detail.fields.title = currentTitle
            detail.writeDatasetID = snapshot?.datasetId
            detail.writeRecord = snapshot?.tasks.first { $0.id == id }
            detail.newTags.removeAll()
            detail.stagedAttachments.removeAll()
            taskDetailSaveState = .saved
        }
        if detail.voiceNeedsSave {
            detail.voiceNeedsSave = false
            detail.createdFromVoice = true
            savedTaskID = id
        }
        taskDetail = detail
        return true
    }

    func saveTaskDetailReminder(_ date: Date?) {
        updateTaskDetail { $0.reminderAt = date }
        saveCurrentTaskDetail(recheckReminder: true)
    }

    func retryTaskDetailReminder() {
        guard taskDetailReminderDelivery?.canRetry == true else { return }
        saveCurrentTaskDetail(recheckReminder: true)
    }

    func discardTaskDetailEdits() {
        guard let detail = taskDetail, taskDetailHasEdits else { return }
        detail.stagedAttachments.forEach { $0.removeStagedCopy() }
        clearTaskDetail()
        pane = assistantRoute == .main ? .tasks : .assistant
    }

    private func clearTaskDetail() {
        cancelTaskDetailAutoSave()
        taskDetail = nil
        taskDetailSaveError = nil
        taskDetailNeedsReload = false
        taskDetailSaveState = .idle
        taskDetailComposing = false
        taskDetailConfirmationPending = false
        taskDetailImporting = false
    }

    func deleteTaskDetail(_ id: UUID) {
        guard let detail = taskDetail, detail.taskID == id else { return }
        do {
            var (latest, base) = try taskDetailWriteBase(detail)
            latest.tasks.removeAll { $0.id == id }
            installSnapshot(try writeSnapshot(latest, replacing: base))
        } catch is TaskDetailConflict {
            showTaskDetailConflict(detail)
            return
        } catch {
            taskDetailSaveError = String(localized: "无法删除任务，请重试。")
            return
        }
        finishDeletingTask(id)
        pane = .tasks
    }

    private func finishDeletingTask(_ id: UUID) {
        if taskDetail?.taskID == id {
            taskDetail?.stagedAttachments.forEach { $0.removeStagedCopy() }
            clearTaskDetail()
        }
        if recommendationUndo?.taskID == id { recommendationUndo = nil }
        if savedTaskID == id { savedTaskID = nil }
        if assistantRoute == .task(id) { assistantRoute = .main }
        if pendingRescheduleTaskID == id { pendingRescheduleTaskID = nil }
    }

    private func showTaskDetailConflict(_ detail: WorkspaceTaskDetail) {
        cancelTaskDetailAutoSave()
        taskDetailNeedsReload = true
        taskDetailSaveState = .failed
        if detail.taskID == nil {
            taskDetailSaveError = String(localized: "任务库已更换。当前表单仍保留。")
        } else {
            taskDetailSaveError = String(localized: "任务或任务库已在别处更新。当前编辑仍保留。")
        }
    }

    func reloadTaskDetail() {
        guard var detail = taskDetail, taskDetailNeedsReload, let store else { return }
        do {
            let loaded = try store.load()
            guard !loaded.recovered else { throw CocoaError(.fileReadCorruptFile) }
            let sameDataset = detail.writeDatasetID == loaded.snapshot.datasetId
            let selectedTags = detailTags.filter { detail.fields.tagIDs.contains($0.id) }
            installSnapshot(loaded.snapshot, isNew: loaded.isNew)
            taskDetailNeedsReload = false
            taskDetailSaveError = nil
            if let id = detail.taskID {
                detail.stagedAttachments.forEach { $0.removeStagedCopy() }
                if sameDataset, let task = tasks.first(where: { $0.id == id }) {
                    showTaskDetail(id, fields: WorkspaceTaskFields(task: task, plannedDay: nil, tagID: nil))
                } else {
                    clearTaskDetail()
                    pane = .tasks
                }
            } else {
                detail.writeDatasetID = snapshot?.datasetId
                detail.newTags = []
                detail.fields.tagIDs = Set(selectedTags.map { selected in
                    if let existing = tags.first(where: { $0.id == selected.id ||
                        $0.name.compare(selected.name, options: [.caseInsensitive, .widthInsensitive]) == .orderedSame }) {
                        return existing.id
                    }
                    detail.newTags.append(selected)
                    return selected.id
                })
                taskDetail = detail
                taskDetailSaveError = String(localized: "已读取最新任务库。请重试保存。")
                taskDetailSaveState = .failed
            }
        } catch {
            taskDetailSaveError = String(localized: "无法读取最新任务，当前编辑仍保留。请重试。")
        }
    }

    func addTaskDetailTag(_ input: String, color: TaskTagColor? = nil) {
        let name = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, var detail = taskDetail else { return }
        let existing = detailTags.first { $0.name.compare(name, options: [.caseInsensitive, .widthInsensitive]) == .orderedSame }
        let colors = TaskTagColor.allCases
        let tag = existing ?? TaskTag(name: name, color: color ?? colors[detailTags.count % colors.count])
        if existing == nil { detail.newTags.append(tag) }
        detail.fields.tagIDs.insert(tag.id)
        taskDetail = detail
        scheduleTaskDetailAutoSave()
    }

    func closeTaskDetail(bringingToAssistant: Bool = false) {
        guard taskDetail != nil, commitTaskDetail(requireTitle: bringingToAssistant, navigating: true) else { return }
        let savedID = taskDetail?.taskID
        clearTaskDetail()
        if bringingToAssistant, let id = savedID {
            assistantRoute = .task(id)
            taskAssistantThread(for: id).recover(snapshot?.scopedAssistantReceipts ?? [])
            pane = .assistant
        } else {
            pane = assistantRoute == .main ? .tasks : .assistant
        }
    }

    var detailAttachments: [WorkspaceAttachmentRow] {
        guard let taskDetail else { return [] }
        let saved = snapshot?.attachments ?? []
        return taskDetail.fields.attachmentIDs.compactMap { id in
            if let draft = taskDetail.stagedAttachments.first(where: { $0.selection.id == id }) { return draft.row }
            guard let attachment = saved.first(where: { $0.id == id }) else { return nil }
            return WorkspaceAttachmentRow(id: id, name: attachment.originalFileName, byteCount: attachment.byteCount)
        }
    }

    func importAttachments(_ urls: [URL], into detailID: UUID) throws {
        guard taskDetail?.id == detailID else { return }
        var imported: [WorkspaceAttachmentDraft] = []
        do {
            for url in urls { imported.append(try WorkspaceAttachmentDraft(source: url)) }
        } catch {
            imported.forEach { $0.removeStagedCopy() }
            throw error
        }
        importAttachmentDrafts(imported, into: detailID)
    }

    func importAttachmentDrafts(_ imported: [WorkspaceAttachmentDraft], into detailID: UUID) {
        guard var detail = taskDetail, detail.id == detailID else {
            imported.forEach { $0.removeStagedCopy() }
            return
        }
        guard !imported.isEmpty else { return }
        detail.stagedAttachments += imported
        detail.fields.attachmentIDs += imported.map(\.selection.id)
        taskDetail = detail
        scheduleTaskDetailAutoSave()
    }

    func removeDetailAttachment(_ id: UUID) {
        guard var detail = taskDetail else { return }
        if let index = detail.stagedAttachments.firstIndex(where: { $0.selection.id == id }) {
            detail.stagedAttachments.remove(at: index).removeStagedCopy()
        }
        detail.fields.attachmentIDs.removeAll { $0 == id }
        taskDetail = detail
        scheduleTaskDetailAutoSave()
    }

    func previewDetailAttachment(_ id: UUID) throws -> WorkspaceAttachmentDraft {
        if let draft = taskDetail?.stagedAttachments.first(where: { $0.selection.id == id }) {
            return try WorkspaceAttachmentDraft(source: draft.selection.url)
        }
        guard let store, let attachment = snapshot?.attachments?.first(where: { $0.id == id }) else {
            throw TaskFileStore.StoreError.invalidAttachment
        }
        return try WorkspaceAttachmentDraft(preview: store.prepareAttachmentPreview(attachment))
    }

    private func saveTaskDetail(requireTitle: Bool = false, recheckReminder: Bool = false) -> (success: Bool, taskID: UUID?) {
        guard let detail = taskDetail else { return (true, nil) }
        let fields = detail.fieldsForStorage
        let original = detail.original
        let changed = fields != original
        guard changed || requireTitle || recheckReminder else { return (true, detail.taskID) }
        guard !fields.title.isEmpty else {
            taskTitleIsMissing = true
            return (false, nil)
        }

        guard fields.title == original.title || ScopedTaskAssistantCommand.validTitle(fields.title) else {
            taskTitleIsTooLong = true
            return (false, nil)
        }

        if let reminder = fields.reminderAt, (reminder != original.reminderAt || recheckReminder), reminder <= now {
            taskReminderIsPast = true
            return (false, nil)
        }

        guard changed || recheckReminder else { return (true, detail.taskID) }
        do {
            var (latest, base) = try taskDetailWriteBase(detail)
            if !changed, let id = detail.taskID {
                if store != nil { installSnapshot(latest) }
                reminders?.update(tasks: latest.tasks, mayAskPermission: fields.reminderAt != nil, retryID: id)
                taskDetailSaveError = nil
                taskDetailNeedsReload = false
                return (true, id)
            }
            let task: WorkspaceTask
            if let id = detail.taskID {
                guard let index = latest.tasks.firstIndex(where: { $0.id == id }) else { throw TaskDetailConflict() }
                let previous = latest.tasks[index]
                var edited = WorkspaceTask(record: previous, timeZone: calendar.timeZone)
                if fields.title != original.title { edited.title = fields.title }
                edited.deadline = fields.deadline
                edited.plannedDay = fields.plannedDay
                if fields.notes != original.notes { edited.notes = fields.notes }
                if fields.tagIDs != original.tagIDs { edited.tagIDs = fields.tagIDs }
                if fields.reminderAt != original.reminderAt { edited.reminderAt = fields.reminderAt }
                if fields.attachmentIDs != original.attachmentIDs { edited.attachmentIDs = fields.attachmentIDs }
                edited.version += 1
                latest.tasks[index] = edited.record(previous: previous, timeZone: calendar.timeZone, now: now)
                task = edited
            } else {
                task = WorkspaceTask(id: detail.id, title: fields.title, deadline: fields.deadline, plannedDay: fields.plannedDay,
                                     notes: fields.notes, tagIDs: fields.tagIDs, reminderAt: fields.reminderAt,
                                     attachmentIDs: fields.attachmentIDs)
                latest.tasks.insert(task.record(previous: nil, timeZone: calendar.timeZone, now: now), at: 0)
            }
            latest.tags = (latest.tags ?? []) + detail.newTags.filter { fields.tagIDs.contains($0.id) }
            let retryReminder = recheckReminder || fields.reminderAt != original.reminderAt ? task.id : nil
            let saved = try writeSnapshot(latest, replacing: base, adding: detail.stagedAttachments.map(\.selection),
                                          retryReminder: retryReminder)
            installSnapshot(saved)
            if let index = tasks.firstIndex(where: { $0.id == task.id }) { tasks[index] = task }
            detail.stagedAttachments.forEach { $0.removeStagedCopy() }
            taskDetailSaveError = nil
            taskDetailNeedsReload = false
            return (true, task.id)
        } catch is TaskDetailConflict {
            showTaskDetailConflict(detail)
            return (false, nil)
        } catch {
            taskDetailSaveError = String(localized: "无法保存任务或附件，编辑仍保留。请重试。")
            return (false, nil)
        }
    }

    func openMainAssistant() {
        if taskDetail != nil {
            closeTaskDetail()
            guard taskDetail == nil else { return }
        }
        assistantRoute = .main
        pane = .assistant
    }

    func returnFromTaskAssistant(_ id: UUID) {
        guard assistantRoute == .task(id) else { return }
        openTaskDetail(id)
        if taskDetail?.taskID == id { assistantRoute = .main }
        else {
            assistantRoute = .main
            pane = .tasks
        }
    }

    func taskAssistantThread(for id: UUID) -> ScopedTaskAssistantThread {
        taskAssistantStore.thread(for: id)
    }

    func assistantDraft(at route: WorkspaceAssistantRoute) -> String {
        switch route {
        case .main: composer
        case let .task(id): taskAssistantThread(for: id).draft
        }
    }

    func setAssistantDraft(_ text: String, at route: WorkspaceAssistantRoute) {
        switch route {
        case .main: composer = text
        case let .task(id): taskAssistantThread(for: id).draft = text
        }
    }

    func canSendAssistantMessage(at route: WorkspaceAssistantRoute) -> Bool {
        guard canUseAssistant else { return false }
        switch route {
        case .main:
            return !isRequestingAssistant
        case let .task(id):
            let thread = taskAssistantThread(for: id)
            return tasks.contains { $0.id == id } && !thread.pending && thread.issue == nil
        }
    }

    @discardableResult
    func sendAssistantMessage(_ text: String, at route: WorkspaceAssistantRoute) -> Bool {
        switch route {
        case .main:
            return send(text)
        case let .task(id):
            return taskAssistantThread(for: id).send(text, task: scopedReader(id), model: scopedModel(), commit: scopedCommitter(id))
        }
    }

    @discardableResult
    func sendAssistantDraft(at route: WorkspaceAssistantRoute) -> Bool {
        guard sendAssistantMessage(assistantDraft(at: route), at: route) else { return false }
        setAssistantDraft("", at: route)
        return true
    }

    func receiveAssistantTranscript(_ text: String, at route: WorkspaceAssistantRoute,
                                    datasetID: UUID?, shouldSend: Bool) {
        guard assistantDatasetID == datasetID else { return }
        let current = assistantDraft(at: route)
        if shouldSend, assistantRoute == route, pane == .assistant,
           current.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           sendAssistantMessage(text, at: route) { return }
        setAssistantDraft(current.isEmpty ? text : current + "\n" + text, at: route)
    }

    func retryTaskAssistant(_ id: UUID) {
        taskAssistantThread(for: id).retry(task: scopedReader(id), model: scopedModel(), commit: scopedCommitter(id))
    }

    func saveTaskAssistantSuggestion(_ messageID: UUID, taskID: UUID) {
        _ = taskAssistantThread(for: taskID).saveSuggestion(messageID, task: scopedReader(taskID),
            model: scopedModel(), commit: scopedCommitter(taskID))
    }

    private func scopedReader(_ taskID: UUID) -> ScopedTaskAssistantThread.ReadTask {
        { [weak self] in self?.snapshot?.tasks.first { $0.id == taskID } }
    }

    private func scopedModel() -> TaskIntake.Model? {
        try? models?.discussionModel()
    }

    private func scopedCommitter(_ taskID: UUID) -> ScopedTaskAssistantThread.Commit {
        { [weak self] command in
            guard let self, command.taskID == taskID else { throw ScopedTaskAssistantError.unavailable }
            return try self.commitTaskAssistant(command)
        }
    }

    private func commitTaskAssistant(_ command: ScopedTaskAssistantCommand) throws -> ScopedTaskAssistantReceipt {
        guard var next = snapshot else { throw ScopedTaskAssistantError.unavailable }
        var writeBase: TaskFileStore.WriteBase?
        if let store {
            let loaded = try store.load()
            guard !loaded.recovered else { throw CocoaError(.fileReadCorruptFile) }
            let disk = loaded.snapshot
            writeBase = .persisted(disk)
            guard disk.datasetId == next.datasetId else {
                installSnapshot(disk)
                throw ScopedTaskAssistantError.unavailable
            }
            if disk.snapshotId != next.snapshotId {
                let previous = next.tasks.first { $0.id == command.taskID }
                let current = disk.tasks.first { $0.id == command.taskID }
                installSnapshot(disk)
                next = disk
                if next.scopedAssistantReceipts?.contains(where: { $0.id == command.id }) != true,
                   let previous, let current,
                   (previous.revision ?? 0) == (current.revision ?? 0), previous != current {
                    throw ScopedTaskAssistantError.staleTask
                }
            }
        }
        let isReplay = next.scopedAssistantReceipts?.contains(where: { $0.id == command.id }) == true
        if !isReplay, let detail = taskDetail, detail.taskID == command.taskID, detail.original != detail.fieldsForStorage {
            throw ScopedTaskAssistantError.unsavedEdits
        }
        let result = try command.apply(to: &next)
        if !isReplay, let store {
            next.snapshotId = UUID()
            try store.save(next, replacing: writeBase)
            let readback = try store.load()
            guard !readback.recovered, readback.snapshot.snapshotId == next.snapshotId,
                  readback.snapshot.scopedAssistantReceipts?.contains(result) == true
            else { throw CocoaError(.fileReadCorruptFile) }
            next = readback.snapshot
        }
        snapshot = next
        guard let index = tasks.firstIndex(where: { $0.id == command.taskID }),
              let record = next.tasks.first(where: { $0.id == command.taskID }) else { return result }
        var task = tasks[index]
        task.title = record.title
        task.notes = record.notes
        if task.deadline.map({ TaskDay($0, timeZone: calendar.timeZone) }) != record.dueOn {
            task.deadline = record.dueOn?.date(in: calendar.timeZone).map { calendar.startOfDay(for: $0) }
        }
        task.version = record.revision ?? 0
        tasks[index] = task
        if var detail = taskDetail, detail.taskID == task.id, detail.original == detail.fieldsForStorage {
            let fields = WorkspaceTaskFields(task: task, plannedDay: nil, tagID: nil)
            detail.original = fields
            detail.fields = fields
            detail.writeRecord = record
            taskDetail = detail
        }
        storageNotice = nil
        return result
    }

    @discardableResult
    func toggleComplete(_ id: UUID) -> Bool {
        pane = .tasks
        guard let index = tasks.firstIndex(where: { $0.id == id }) else { return false }
        var next = tasks
        next[index].completedAt = next[index].completedAt == nil ? now : nil
        next[index].version += 1
        do {
            try commitTasks(next)
            return true
        } catch {
            storageNotice = String(localized: "无法保存完成状态。请重试。")
            return false
        }
    }

    func draft(_ id: UUID) -> TaskConversationDraft? { drafts.proposals[id] }

    func openDraft(_ id: UUID) {
        guard canUseAssistant, draft(id) != nil else { return }
        pane = .assistant
        reviewID = id
        draftError = nil
    }

    func returnToConversation() {
        reviewID = nil
        draftError = nil
    }

    func updateDraft(_ id: UUID, _ edit: (inout TaskConversationDraft) -> Void) {
        drafts.update(id, edit)
        draftError = nil
    }

    func confirm(_ id: UUID, version: Int) {
        guard canUseAssistant, reviewID == id else { return }
        if let current = draft(id), current.version == version {
            if current.intent == .add && !current.cleanTitle.isEmpty && !ScopedTaskAssistantCommand.validTitle(current.cleanTitle) {
                draftError = String(localized: "标题最多 20 个字。")
                return
            }
            if let reminder = current.reminderAt, reminder <= now {
                draftError = String(localized: "提醒时间已过。请修改时间或清除提醒。")
                return
            }
        }
        var updatedTasks = tasks
        var proposals = drafts
        var savedID: UUID?
        do {
            try proposals.confirm(id, version: version, taskVersion: { id in
                updatedTasks.first { $0.id == id }?.version
            }, save: { draft in
                switch draft.intent {
                case .add:
                    let task = WorkspaceTask(title: draft.cleanTitle, deadline: draft.deadline, plannedDay: draft.plannedDay,
                                             notes: draft.notes, suggestions: draft.selectedSuggestions,
                                             tagIDs: draft.tagIDs, reminderAt: draft.reminderAt)
                    updatedTasks.insert(task, at: 0)
                    savedID = task.id
                case let .reschedule(taskID, _, _):
                    guard let index = updatedTasks.firstIndex(where: { $0.id == taskID }) else {
                        throw TaskConversationDrafts.ConfirmationError.staleTask
                    }
                    updatedTasks[index].deadline = draft.deadline
                    updatedTasks[index].version += 1
                    savedID = taskID
                }
                try commitTasks(updatedTasks, retryReminder: draft.reminderAt == nil ? nil : savedID)
            })
        } catch TaskConversationDrafts.ConfirmationError.staleTask {
            draftError = "任务在核对期间发生了变化。请返回对话，重新提出修改。"
            return
        } catch {
            draftError = "草稿无法确认，请核对内容后重试。"
            return
        }

        drafts = proposals
        savedTaskID = savedID
        returnToConversation()
        if let task = tasks.first(where: { $0.id == savedID }) {
            scope = isOnToday(task) ? .today : .all
            if scope == .all, let tagFilterID, !task.tagIDs.contains(tagFilterID) { self.tagFilterID = nil }
            messages.append(ConversationMessage(text: "已保存「\(task.title)」。"))
        }
    }

    var canUseAssistant: Bool { models == nil || models?.assistantProvider != nil }

    @discardableResult
    func sendComposer() -> Bool {
        guard send(composer) else { return false }
        composer = ""
        return true
    }

    @discardableResult
    func send(_ input: String) -> Bool {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard canUseAssistant, !text.isEmpty, !isRequestingAssistant else { return false }
        if models == nil {
            postUserMessage(text)
            present(localTurn(text))
            return true
        }
        let targetIsKnown = pendingRescheduleTaskID != nil || tasks.contains { text.contains($0.title) }
        let asksAboutDate = pendingRescheduleTaskID != nil || text.contains("截止") || text.contains("改到")
        if targetIsKnown, asksAboutDate, let turn = localRescheduleTurn(text) {
            postUserMessage(text)
            present(turn)
            return true
        }
        guard requestAssistant(appending: text) else { return false }
        postUserMessage(text)
        activeQuestionID = nil
        pendingRescheduleTaskID = nil
        return true
    }

    private func postUserMessage(_ text: String) {
        pane = .assistant
        returnToConversation()
        messages.append(ConversationMessage(text: text, isUser: true))
    }

    func summarizeToday() {
        guard canUseAssistant, !isRequestingAssistant else { return }
        postUserMessage(String(localized: "总结一下今天的进展。"))
        present(todaySummary())
    }

    func choose(_ choice: TaskConversationChoice, in messageID: UUID) {
        guard canUseAssistant, activeQuestionID == messageID,
              messages.last(where: { $0.id == messageID })?.choices.contains(choice) == true else { return }
        if models != nil {
            send(choice.title)
            return
        }
        pane = .assistant
        messages.append(ConversationMessage(text: choice.title, isUser: true))
        present(releaseResponse(choice.id))
    }

    var canRetryAssistant: Bool { canUseAssistant && failedRequest != nil && !isRequestingAssistant }

    func assistantConfigurationChanged() {
        if failedRequest == nil { assistantProblem = nil }
        if models?.assistantProvider != nil, todayVoiceResult == .configureModel, !hasPendingTodayVoiceTask {
            todayVoiceResult = nil
        }
    }

    func retryAssistant() {
        guard canRetryAssistant else { return }
        requestAssistant()
    }

    @discardableResult
    private func requestAssistant(appending text: String? = nil) -> Bool {
        guard let models, let provider = models.assistantProvider, let model = try? models.activeModel() else {
            assistantProblem = .init(text: String(localized: "请检查默认模型与密钥。原文已保留。"), offersSettings: true)
            return false
        }
        let request: AssistantRequest
        if let text {
            assistantHistory.append(.init(role: .user, text: text))
            let recent = assistantHistory.suffix(24).drop(while: { $0.role != .user })
            request = .init(intake: TaskIntake(now: now, timeZone: calendar.timeZone), messages: Array(recent))
        } else if let failedRequest {
            request = failedRequest
        } else {
            return false
        }
        assistantHistory = request.messages
        failedRequest = nil
        assistantProblem = nil
        isRequestingAssistant = true
        Task { [weak self] in
            do {
                let turn = try await request.intake.assistantConversation(request.messages, using: model)
                guard let self else { return }
                guard self.models?.assistantProvider == provider else {
                    self.recordAssistantFailure(request, error: CloudTaskModelError.keyMissing)
                    return
                }
                self.isRequestingAssistant = false
                self.receiveAssistant(turn, request: request.messages)
            } catch {
                self?.recordAssistantFailure(request, error: error)
            }
        }
        return true
    }

    private func recordAssistantFailure(_ request: AssistantRequest, error: Error) {
        isRequestingAssistant = false
        failedRequest = request
        switch error as? CloudTaskModelError {
        case .keyMissing, .keyStorage, .invalidKey, .rejectedKey:
            assistantProblem = .init(text: String(localized: "请检查默认模型与密钥。原文已保留。"), offersSettings: true)
        case .quota:
            assistantProblem = .init(text: String(localized: "模型额度或请求频率受限。原文已保留，可以稍后重试。"))
        case .invalidResponse, .unclear:
            assistantProblem = .init(text: String(localized: "模型暂未返回可用的结果。原文已保留。"))
        default:
            assistantProblem = .init(text: String(localized: "模型请求失败。原文已保留，请检查网络后重试。"))
        }
    }

    private func receiveAssistant(_ response: TaskIntake.AssistantTurn, request: [TaskIntake.ConversationMessage]) {
        let turn: Turn
        switch response {
        case .reply(let text):
            assistantHistory.append(.init(role: .assistant, text: text))
            turn = .reply(text)
        case .task(.draft(let task)):
            let receipt = String(localized: "待办草稿已准备好：\(task.title)")
            assistantHistory.append(.init(role: .assistant, text: receipt))
            turn = .draft(nil, assistantDraft(task, request: request))
        case let .task(.question(text, replies, proposal)):
            assistantHistory.append(.init(role: .assistant, text: text))
            let choices = replies.enumerated().map { TaskConversationChoice(id: String($0.offset), title: $0.element) }
            turn = .question(text: text, choices: choices, draft: proposal.map { assistantDraft($0, request: request) })
        case let .task(.advice(nextStep, checks, task)):
            let advice = [nextStep] + checks
            assistantHistory.append(.init(role: .assistant, text: advice.joined(separator: "\n"), advice: advice))
            turn = .advice(nextStep: nextStep, checks: checks, draft: assistantDraft(task, request: request))
        }
        present(turn)
    }

    private func assistantDraft(_ task: TaskIntake.NewTask, request: [TaskIntake.ConversationMessage]) -> TaskConversationDraft {
        let timeZone = calendar.timeZone
        let source = request.filter { $0.role == .user }.map(\.text).joined(separator: "\n")
        return TaskConversationDraft(intent: .add, title: task.title, deadline: task.dueOn?.date(in: timeZone),
                                     notes: task.notes, suggestions: task.executionSuggestions.map { .init(text: $0) },
                                     plannedDay: task.plannedOn?.date(in: timeZone), reminderAt: task.reminderAt,
                                     tagIDs: Set(task.matchingTagIDs(in: tags, from: source)))
    }

    private func present(_ turn: Turn) {
        switch turn {
        case .reply(let text):
            messages.append(ConversationMessage(text: text))
        case let .question(text, choices, draft):
            if let draft { drafts.insert(draft) }
            let message = ConversationMessage(text: text, choices: choices, draftID: draft?.id)
            activeQuestionID = message.id
            messages.append(message)
        case let .advice(text, checks, draft):
            drafts.insert(draft)
            messages.append(ConversationMessage(text: text, steps: checks, draftID: draft.id))
        case let .draft(text, draft):
            drafts.insert(draft)
            messages.append(ConversationMessage(text: text ?? "待办草稿已准备好。", draftID: draft.id))
        }
    }

    // Used for the model-free workspace fixture.
    private func localTurn(_ text: String) -> Turn {
        if text.contains("总结") {
            return todaySummary()
        }

        if text.contains("Mac") && text.contains("发布") && (text.contains("准备") || text.contains("梳理")) {
            releaseDeadline = mentionedDate(text)
            return .question(text: "发布前，手上已经有可试装的安装包了吗？这会决定先打包还是先试装。", choices: [
                .init(id: "ready", title: "已有试装包"),
                .init(id: "missing", title: "还没打包"),
                .init(id: "direct", title: "直接记下来")
            ])
        }

        if activeQuestionID != nil {
            if text.contains("还没打包") || text.contains("没有试装包") || text.contains("没有安装包") {
                return releaseResponse("missing")
            }
            if ["已有试装包", "已经有试装包", "已有安装包", "已经有安装包"].contains(where: text.hasPrefix) {
                return releaseResponse("ready")
            }
            if text.contains("直接记") { return releaseResponse("direct") }
        }

        if let turn = localRescheduleTurn(text) { return turn }

        if text.hasPrefix("添加") || text.hasPrefix("记一下") || text.contains("回电话") {
            let detail = text.replacing(#/^(添加|记一下)[：:、，\s]*/#, with: "")
            let title = detail.replacing(#/^(今天|明天|后天|周四)[，、\s]*|[。！]+$/#, with: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty else { return .reply("你想记下哪件事？") }
            return .draft("已整理成待办草稿。核对后可以添加。", .init(intent: .add, title: title, deadline: mentionedDate(detail)))
        }

        return .reply("可以试试「明天给供应商回电话」，或点「梳理发布」体验多轮对话。")
    }

    private func todaySummary() -> Turn {
        let count = tasks.filter { $0.completedAt == nil && isOnToday($0) }.count
        let status = String(localized: "今天已完成 \(completedToday.count) 项，还有 \(count) 项待办。")
        return .reply(status)
    }

    private func localRescheduleTurn(_ text: String) -> Turn? {
        if text.contains("改到") || text.contains("改为") || text.contains("截止改") {
            let names = tasks.filter { text.contains($0.title) }
            let explicitTitle = text.firstMatch(of: #/「([^」]+)」/#)?.1
            let target: WorkspaceTask?
            if let explicitTitle {
                let matching = tasks.filter { $0.title == String(explicitTitle) }
                target = matching.count == 1 ? matching.first : nil
            } else if names.count == 1 {
                target = names.first
            } else {
                target = nil
            }
            guard let target else {
                pendingRescheduleTaskID = nil
                return .reply("要改哪一项？可以在任务详情里点「聊聊这个任务」，再告诉我新的截止日。")
            }
            if let day = mentionedDate(text) { return reschedule(target, to: day) }
            pendingRescheduleTaskID = target.id
            return .reply("「\(target.title)」要改到哪天？")
        }

        if let id = pendingRescheduleTaskID, let task = tasks.first(where: { $0.id == id }),
           ["今天", "明天", "后天", "周四"].contains(text), let day = mentionedDate(text) {
            return reschedule(task, to: day)
        }

        return nil
    }

    private func reschedule(_ task: WorkspaceTask, to day: Date) -> Turn {
        pendingRescheduleTaskID = nil
        return .draft("我准备了「\(task.title)」的截止日修改。", .init(
            intent: .reschedule(taskID: task.id, taskVersion: task.version, previousDeadline: task.deadline),
            title: task.title, deadline: day
        ))
    }

    private func mentionedDate(_ text: String) -> Date? {
        let today = calendar.startOfDay(for: now)
        let thursday = (5 - calendar.component(.weekday, from: today) + 7) % 7
        let matches = [("今天", 0), ("明天", 1), ("后天", 2), ("周四", thursday)]
            .filter { text.contains($0.0) }
        guard matches.count == 1, let (_, offset) = matches.first else { return nil }
        return calendar.date(byAdding: .day, value: offset, to: today)
    }

    private func releaseResponse(_ choice: String) -> Turn {
        activeQuestionID = nil
        var draft = TaskConversationDraft(intent: .add, title: "准备发布 Mac 版", deadline: releaseDeadline)
        if choice == "direct" {
            return .draft("已把明确的发布事项记到草稿。", draft)
        }
        let ready = choice == "ready"
        draft.notes = ready ? "已确认有试装包。" : "已确认还没有试装包。"
        let steps = ready ? [
            "用一台干净的 Mac 试装并首次启动。",
            "走一遍添加、修改和完成任务，记录会挡住发布的问题。",
            "核对分发入口指向通过试装的版本。"
        ] : [
            "先产出一个版本号明确的候选安装包。",
            "拿到候选包后，在干净的 Mac 上试装并首次启动。",
            "安装通过后核对版本说明与分发入口。"
        ]
        draft.suggestions = steps.map { .init(text: $0) }
        return .advice(nextStep: ready ? "先试装，给修复发布阻塞留时间。" : "先产出候选包，后续试装才有明确对象。",
                       checks: steps, draft: draft)
    }
}
