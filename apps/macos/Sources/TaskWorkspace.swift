import Foundation
import Observation

@MainActor
@Observable
final class TaskWorkspace {
    struct CompletedDay: Identifiable {
        let day: TaskDay
        let tasks: [TaskRecord]

        var id: TaskDay { day }
    }

    enum ListGroup: CaseIterable {
        case overdue, pending, future, completed
    }

    enum TodayVoiceState {
        case idle
        case organizing
        case retry(String, Editor.VoiceIssue)
        case savePending
        case created(UUID)
    }

    struct ListTarget: Identifiable {
        let datasetID: UUID
        let record: TaskRecord
        var id: UUID { record.id }
    }

    private struct ListOrder: Codable, Equatable {
        let datasetID: UUID
        let revision: UUID
        let taskIDs: [UUID]

        init(datasetID: UUID, taskIDs: [UUID]) {
            self.datasetID = datasetID
            self.taskIDs = taskIDs
            revision = UUID()
        }
    }

    @Observable
    final class Editor {
        enum VoiceIssue {
            case unclear, configuration, quota, invalidResponse, requestFailed, network
        }

        enum VoiceCreation {
            case idle
            case organizing
            case retry(String, VoiceIssue)
            case savePending
            case created

            var isSavePending: Bool {
                if case .savePending = self { return true }
                return false
            }
        }

        private enum Field: Hashable {
            case title, notes, due, plan, reminder, tags
        }

        var record: TaskRecord {
            didSet {
                if record != oldValue { editID = UUID() }
                guard isManualNew else { return }
                if record.title != oldValue.title { manualFields.insert(.title) }
                if record.notes != oldValue.notes { manualFields.insert(.notes) }
                if record.dueOn != oldValue.dueOn { manualFields.insert(.due) }
                if record.plannedOn != oldValue.plannedOn { manualFields.insert(.plan) }
                if record.reminderAt != oldValue.reminderAt { manualFields.insert(.reminder) }
                if record.tagIds != oldValue.tagIds { manualFields.insert(.tags) }
            }
        }
        private(set) var original: TaskRecord
        private(set) var isNew: Bool
        let datasetID: UUID?
        private let isManualEntry: Bool
        var isManualNew: Bool { isNew && isManualEntry }
        private var manualFields: Set<Field> = []
        fileprivate var voiceCreation: VoiceCreation = .idle
        private(set) var editID = UUID()
        fileprivate(set) var savedEdit = false
        var isOrganizingVoice: Bool {
            if case .organizing = voiceCreation { return true }
            return false
        }
        var rawIntake: String?
        private var confirmedReminder = false
        private(set) var newTags: [TaskTag] = []
        private(set) var pendingAttachments: [AttachmentSelection] = []

        init(record: TaskRecord, isNew: Bool = false, rawIntake: String? = nil,
             datasetID: UUID? = nil, isManualEntry: Bool = false) {
            self.record = record
            original = record
            self.isNew = isNew
            self.rawIntake = rawIntake
            self.datasetID = datasetID
            self.isManualEntry = isManualEntry
        }

        private var hasEdits: Bool { record != original || newTags.contains { (record.tagIds ?? []).contains($0.id) } }
        var hasChanges: Bool { isNew || hasEdits }
        var isDirty: Bool { (isManualNew ? hasEdits : hasChanges) || confirmedReminder }
        var voiceState: VoiceCreation { voiceCreation }
        var rechecksReminder: Bool { confirmedReminder }
        var trimmedTitle: String { record.title.trimmingCharacters(in: .whitespacesAndNewlines) }
        private var needsTitleValidation: Bool { isNew || record.title != original.title }
        var exceedsTitleLimit: Bool {
            needsTitleValidation && !trimmedTitle.isEmpty
                && !ScopedTaskAssistantCommand.validTitle(trimmedTitle)
        }
        var canSave: Bool { !trimmedTitle.isEmpty && !exceedsTitleLimit }

        func confirmReminder(_ date: Date?) {
            record.reminderAt = date
            manualFields.insert(.reminder)
            confirmedReminder = true
        }

        fileprivate func applyVoice(_ task: TaskIntake.NewTask, source: String, tags: [TaskTag], now: Date,
                                    keepsExpiredReminder: Bool = false) {
            var merged = record
            if !manualFields.contains(.notes), merged.notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                merged.notes = task.notes
            }
            if !manualFields.contains(.title), trimmedTitle.isEmpty {
                merged.title = task.title
                if let full = task.fullTitle, !merged.notes.contains(full) {
                    if !merged.notes.isEmpty { merged.notes += "\n\n" }
                    merged.notes += full
                }
            }
            if !manualFields.contains(.due), merged.dueOn == nil { merged.dueOn = task.dueOn }
            if !manualFields.contains(.plan), let plan = task.plannedOn { merged.plannedOn = plan }
            if !manualFields.contains(.reminder), merged.reminderAt == nil,
               let reminder = task.reminderAt, keepsExpiredReminder || reminder > now {
                merged.reminderAt = reminder
            }
            if !manualFields.contains(.tags) {
                let selected = merged.tagIds ?? []
                merged.tagIds = selected + task.matchingTagIDs(in: tags, from: source).filter { !selected.contains($0) }
            }
            record = merged
            rawIntake = source
            voiceCreation = .savePending
        }

        fileprivate func finishVoiceCreation(to saved: TaskRecord) {
            isNew = false
            rawIntake = nil
            reset(to: saved)
            voiceCreation = .created
        }

        fileprivate func finishManualSave(to saved: TaskRecord) {
            isNew = false
            rawIntake = nil
            reset(to: saved)
            savedEdit = true
        }

        func reset(to saved: TaskRecord) {
            record = saved
            original = saved
            newTags = []
            pendingAttachments = []
            confirmedReminder = false
        }

        func toggleTag(_ tag: TaskTag) {
            var ids = record.tagIds ?? []
            if ids.contains(tag.id) {
                ids.removeAll { $0 == tag.id }
            } else {
                ids.append(tag.id)
            }
            record.tagIds = ids
        }

        func addTag(name: String, available: [TaskTag]) {
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return }
            let all = available + newTags
            let tag: TaskTag
            if let existing = all.first(where: { $0.name.compare(trimmed, options: [.caseInsensitive, .widthInsensitive]) == .orderedSame }) {
                tag = existing
            } else {
                let colors = TaskTagColor.allCases
                tag = TaskTag(name: trimmed, color: colors[all.count % colors.count])
                newTags.append(tag)
            }
            if !(record.tagIds ?? []).contains(tag.id) { toggleTag(tag) }
        }

        func addAttachments(_ urls: [URL]) throws {
            let selections = try urls.map(AttachmentSelection.init(url:))
            pendingAttachments.append(contentsOf: selections)
            record.attachmentIds = (record.attachmentIds ?? []) + selections.map(\.id)
        }

        func removeAttachment(_ id: UUID) {
            pendingAttachments.removeAll { $0.id == id }
            record.attachmentIds?.removeAll { $0 == id }
        }
    }

    private let store: TaskFileStore
    let reminders: TaskReminders?
    let memory: UserMemoryAgent?
    let taskAssistant = ScopedTaskAssistantStore()
    private var snapshot: TaskSnapshot?
    private var previousSnapshot: TaskSnapshot?
    private var loadFailed = false
    private var listOrder: ListOrder?
    private var listOrderFile: URL { store.directory.appending(path: "macos-task-order.json") }
    private struct RecommendationUndo {
        let id: UUID
        let day: TaskDay
        let previousDay: TaskDay?
        let adoptedRecord: TaskRecord
    }
    private var recommendationUndo: RecommendationUndo?

    private var rechecksUndoBase = false
    private var isNewDataset = false
    private var voiceRequest: (id: UUID, draftID: UUID, source: String, task: Task<Void, Never>)?
    private var todayVoiceRequest: Task<Void, Never>?
    private var todayVoiceDraft: Editor?
    private(set) var todayVoiceState: TodayVoiceState = .idle
    var todayVoiceReference: Date? { todayVoiceDraft?.record.createdAt }

    var editor: Editor? {
        didSet {
            if oldValue !== editor {
                cancelVoiceCreation(in: oldValue)
                detailNotice = nil
                detailConflicted = false
            }
        }
    }
    private(set) var detailConflicted = false
    private(set) var detailNotice: String?
    var notice: String?
    private(set) var today = TaskDay(.now)

    init(store: TaskFileStore, reminders: TaskReminders? = nil, memory: UserMemoryAgent? = nil) {
        self.store = store
        self.reminders = reminders
        self.memory = memory
        reload()
    }

    var taskDatasetID: UUID? { snapshot?.datasetId }
    var canEdit: Bool { snapshot != nil && !needsRecovery }
    var showsFirstTaskGuide: Bool { !loadFailed && snapshot?.tasks.isEmpty == true }
    var canUndoRecommendation: Bool {
        guard let undo = recommendationUndo, undo.day == today,
              taskRecord(undo.id) == undo.adoptedRecord else { return false }
        return undo.adoptedRecord.plannedOn == today
    }
    var canUndo: Bool { previousSnapshot != nil }
    var tags: [TaskTag] { TaskTag.builtIn + (snapshot?.tags ?? []) }
    var attachments: [TaskAttachment] { snapshot?.attachments ?? [] }
    var unfinished: [TaskRecord] { tasks.filter { $0.completedAt == nil } }
    var todayTasks: [TaskRecord] {
        unfinished.filter { $0.isInToday(today) }.sorted { $0.todayPriority > $1.todayPriority }
    }
    var todayRecommendations: [TodayRecommendation] {
        TodayRecommendation.items(for: tasks, today: today, memory: memory?.contextForToday ?? [])
    }
    var completedToday: [TaskRecord] {
        tasks.filter { $0.completedOn == today }
    }
    var completedHistory: [CompletedDay] {
        var byDay: [TaskDay: [TaskRecord]] = [:]
        for task in tasks {
            if let day = task.completedOn, day != today, task.completedAt != nil {
                byDay[day, default: []].append(task)
            }
        }
        return byDay.keys.sorted(by: >).map { day in
            let completed = byDay[day, default: []].sorted {
                ($0.completedAt ?? .distantPast) > ($1.completedAt ?? .distantPast)
            }
            return CompletedDay(day: day, tasks: completed)
        }
    }

    var backupStore: TaskFileStore { store }
    private(set) var needsRecovery = false
    var weeklyReview: String? { snapshot?.weeklyReview(through: today) }

    func restorePrevious() {
        guard needsRecovery, let snapshot else { return }
        do {
            try store.restorePrevious(matching: snapshot)
            reload()
        } catch {
            notice = String(localized: "无法恢复，请检查备份和附件。原件已保留。")
        }
    }

    func reload() {
        do {
            let result = try store.load()
            needsRecovery = result.recovered
            if snapshot?.datasetId != result.snapshot.datasetId {
                recommendationUndo = nil
                cancelTodayVoiceCreation()
            } else if case .created(let id) = todayVoiceState,
                      !result.snapshot.tasks.contains(where: { $0.id == id }) {
                cancelTodayVoiceCreation()
            }
            snapshot = result.snapshot
            listOrder = try? readListOrder(for: result.snapshot.datasetId)
            loadFailed = false
            isNewDataset = result.isNew
            taskAssistant.setScope(datasetID: result.snapshot.datasetId, directory: store.directory)
            reminders?.update(tasks: result.snapshot.tasks, mayAskPermission: false)
            memory?.observe(tasks: result.snapshot.tasks)
            notice = result.recovered ? String(localized: "当前显示上一版，请确认恢复后再编辑。") : nil
        } catch {
            loadFailed = true
            notice = String(localized: "无法读取本地任务。原来的数据已保留。")
        }
    }

    func refreshToday() {
        today = TaskDay(.now)
    }

    func reconcileReminders() {
        reminders?.update(tasks: tasks, mayAskPermission: false, reconcilePending: true)
    }

    func makeNewDraft(_ draft: TaskIntake.NewTask, from input: String) -> Editor {
        var notes = draft.notes
        if let first = draft.executionSuggestions.first {
            let heading = first.range(of: #"\p{Han}"#, options: .regularExpression) == nil
                ? TaskRecord.suggestedChecksEnglishHeading : TaskRecord.suggestedChecksHeading
            let list = draft.executionSuggestions.map { "- " + $0 }.joined(separator: "\n")
            notes = ([notes, heading + "\n" + list].filter { !$0.isEmpty }).joined(separator: "\n\n")
        }
        return Editor(
            record: TaskRecord(title: draft.title, notes: notes, dueOn: draft.dueOn,
                               plannedOn: draft.plannedOn, reminderAt: draft.reminderAt,
                               tagIds: draft.matchingTagIDs(in: tags, from: input)),
            isNew: true,
            rawIntake: input,
            datasetID: taskDatasetID
        )
    }

    private func readListOrder(for datasetID: UUID) throws -> ListOrder? {
        do {
            let data = try Data(contentsOf: listOrderFile)
            guard let order = try? JSONDecoder().decode(ListOrder.self, from: data),
                  order.datasetID == datasetID, Set(order.taskIDs).count == order.taskIDs.count else { return nil }
            return order
        } catch CocoaError.fileReadNoSuchFile {
            return nil
        }
    }

    private var orderedListRecords: [TaskRecord] {
        guard let listOrder else { return tasks }
        let orderedIDs = Set(listOrder.taskIDs)
        let records = Dictionary(tasks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return tasks.filter { !orderedIDs.contains($0.id) } + listOrder.taskIDs.compactMap { records[$0] }
    }

    private func listGroup(for record: TaskRecord) -> ListGroup {
        if record.completedAt != nil { return .completed }
        if let due = record.dueOn, due < today { return .overdue }
        if record.isInToday(today) { return .pending }
        return [record.dueOn, record.plannedOn].compactMap { $0 }.contains { $0 > today } ? .future : .pending
    }

    func listTasks(in group: ListGroup, tagID: String? = nil) -> [TaskRecord] {
        let records = group == .completed ? tasks : orderedListRecords
        return records.filter { record in
            listGroup(for: record) == group && (tagID.map { (record.tagIds ?? []).contains($0) } ?? true)
        }
    }

    @discardableResult
    func moveListTask(_ id: UUID, to targetID: UUID, in group: ListGroup, tagID: String?, expectedIDs: [UUID]) -> Bool {
        refreshToday()
        guard let snapshot, group != .completed, id != targetID,
              let from = expectedIDs.firstIndex(of: id), let to = expectedIDs.firstIndex(of: targetID) else { return false }
        do {
            guard listTasks(in: group, tagID: tagID).map(\.id) == expectedIDs else {
                throw TaskFileStore.StoreError.staleSnapshot
            }
            var updated = expectedIDs
            updated.remove(at: from)
            updated.insert(id, at: to)
            let replacement = Dictionary(uniqueKeysWithValues: zip(expectedIDs, updated))
            let order = ListOrder(datasetID: snapshot.datasetId, taskIDs: orderedListRecords.map { replacement[$0.id] ?? $0.id })
            try store.withManifestLock {
                let (latest, _) = try latestSnapshot(for: snapshot.datasetId)
                guard try equalWhenPersisted(latest, snapshot),
                      try readListOrder(for: snapshot.datasetId) == listOrder else {
                    throw TaskFileStore.StoreError.staleSnapshot
                }
                try JSONEncoder().encode(order).write(to: listOrderFile, options: .atomic)
            }
            listOrder = order
            notice = nil
            return true
        } catch TaskFileStore.StoreError.staleSnapshot {
            reload()
            notice = String(localized: "清单已在别处更新。请重新排序。")
        } catch {
            notice = String(localized: "无法保存清单顺序。请重试。")
        }
        return false
    }

    func beginEditing(_ record: TaskRecord) {
        editor = Editor(record: record, datasetID: snapshot?.datasetId)
    }

    func beginManualTask(plannedOn: TaskDay? = nil, tagID: String? = nil) {
        guard let datasetID = snapshot?.datasetId else { return }
        editor = Editor(record: TaskRecord(title: "", plannedOn: plannedOn, tagIds: tagID.map { [$0] }),
                        isNew: true, datasetID: datasetID, isManualEntry: true)
    }

    func startVoiceCreation(
        _ source: String, in draft: Editor, capture: @escaping @MainActor (String) async throws -> TaskIntake.NewTask
    ) {
        guard editor === draft, draft.isManualNew, voiceRequest == nil,
              !draft.voiceState.isSavePending else { return }
        let id = UUID()
        detailNotice = nil
        draft.voiceCreation = .organizing
        let task = Task { [weak self, weak draft] in
            do {
                let result = try await capture(source)
                try Task.checkCancellation()
                guard let self, let draft, self.voiceRequest?.id == id, self.editor === draft else { return }
                self.voiceRequest = nil
                draft.applyVoice(result, source: source, tags: self.tags + draft.newTags, now: .now)
                self.retryVoiceSave(in: draft)
            } catch {
                guard let self, let draft, self.voiceRequest?.id == id, self.editor === draft else { return }
                self.voiceRequest = nil
                draft.voiceCreation = .retry(source, Self.voiceIssue(for: error))
            }
        }
        voiceRequest = (id, draft.record.id, source, task)
    }

    func cancelVoiceCreation(in draft: Editor?) {
        guard let draft, let voiceRequest, voiceRequest.draftID == draft.record.id else { return }
        self.voiceRequest = nil
        voiceRequest.task.cancel()
        draft.voiceCreation = .idle
    }

    func voiceConfigurationChanged(in draft: Editor) {
        guard editor === draft, let source = voiceRequest?.source else { return }
        cancelVoiceCreation(in: draft)
        draft.voiceCreation = .retry(source, .configuration)
    }

    func voiceConnectionFailed(_ source: String, in draft: Editor, error: any Error) {
        guard editor === draft, draft.isManualNew else { return }
        draft.voiceCreation = .retry(source, Self.voiceIssue(for: error))
    }

    func startTodayVoiceCreation(
        _ source: String, capture: @escaping @MainActor (String) async throws -> TaskIntake.NewTask
    ) {
        let text = source.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, editor == nil, todayVoiceRequest == nil, let datasetID = taskDatasetID else { return }
        if case .savePending = todayVoiceState { return }
        do {
            _ = try latestSnapshot(for: datasetID, allowEmpty: true)
        } catch TaskFileStore.StoreError.staleSnapshot {
            reload()
            cancelTodayVoiceCreation()
            notice = String(localized: "本地任务数据已更新。请核对后重试。")
            return
        } catch {
            notice = String(localized: "无法读取本地任务。原来的数据已保留。")
            return
        }
        let draft: Editor
        if case .retry(let previous, _) = todayVoiceState, previous == text, let held = todayVoiceDraft,
           held.datasetID == datasetID {
            draft = held
        } else {
            refreshToday()
            draft = Editor(record: TaskRecord(title: "", plannedOn: today),
                           isNew: true, datasetID: datasetID, isManualEntry: true)
        }
        todayVoiceDraft = draft
        todayVoiceState = .organizing
        todayVoiceRequest = Task { [weak self, weak draft] in
            do {
                let task = try await capture(text)
                try Task.checkCancellation()
                guard let self, let draft, self.todayVoiceDraft === draft else { return }
                self.todayVoiceRequest = nil
                draft.applyVoice(task, source: text, tags: self.tags, now: .now, keepsExpiredReminder: true)
                self.todayVoiceState = .savePending
                self.retryTodayVoiceSave()
            } catch {
                guard let self, let draft, self.todayVoiceDraft === draft else { return }
                self.todayVoiceRequest = nil
                self.todayVoiceState = .retry(text, Self.voiceIssue(for: error))
            }
        }
    }

    func retryTodayVoiceSave() {
        guard case .savePending = todayVoiceState, let draft = todayVoiceDraft,
              let datasetID = draft.datasetID, editor == nil else { return }
        do {
            let (current, expected) = try latestSnapshot(for: datasetID, allowEmpty: true)
            guard !current.tasks.contains(where: { $0.id == draft.record.id }) else {
                throw TaskFileStore.StoreError.staleSnapshot
            }
            guard save(draft, in: current, replacing: expected) else { return }
            todayVoiceDraft = nil
            todayVoiceState = .created(draft.record.id)
        } catch TaskFileStore.StoreError.staleSnapshot {
            reload()
            cancelTodayVoiceCreation()
            notice = String(localized: "本地任务数据已更新。请核对后重试。")
        } catch {
            notice = String(localized: "无法保存任务。请重试。")
        }
    }

    func cancelTodayVoiceCreation() {
        todayVoiceRequest?.cancel()
        todayVoiceRequest = nil
        todayVoiceDraft = nil
        todayVoiceState = .idle
    }

    private static func voiceIssue(for error: any Error) -> Editor.VoiceIssue {
        switch error as? CloudTaskModelError {
        case .unclear: .unclear
        case .invalidKey, .keyMissing, .keyStorage, .rejectedKey: .configuration
        case .quota: .quota
        case .invalidResponse: .invalidResponse
        case .requestFailed: .requestFailed
        default: .network
        }
    }

    @discardableResult
    func saveManualEditor(_ draft: Editor, keepingOpen: Bool = false) -> Bool {
        guard editor === draft, draft.isManualNew else { return false }
        guard draft.canSave else {
            detailNotice = String(localized: "请输入任务标题后再保存。")
            return false
        }
        cancelVoiceCreation(in: draft)
        detailNotice = nil
        guard saveManualDraft(draft), let saved = taskRecord(draft.record.id) else { return false }
        draft.finishManualSave(to: saved)
        if !keepingOpen { editor = nil }
        return true
    }

    func retryVoiceSave(in draft: Editor) {
        guard editor === draft, draft.isManualNew, draft.voiceState.isSavePending else { return }
        guard draft.canSave else {
            detailNotice = draft.exceedsTitleLimit
                ? String(localized: "请将标题改为 20 个字以内后再保存。")
                : String(localized: "请输入任务标题后再保存。")
            return
        }
        detailNotice = nil
        guard saveManualDraft(draft), let saved = taskRecord(draft.record.id) else { return }
        draft.finishVoiceCreation(to: saved)
    }

    private func saveManualDraft(_ draft: Editor) -> Bool {
        guard let datasetID = draft.datasetID else { return false }
        do {
            let (current, expected) = try latestSnapshot(for: datasetID, allowEmpty: true)
            guard !current.tasks.contains(where: { $0.id == draft.record.id }) else {
                throw TaskFileStore.StoreError.staleSnapshot
            }
            let saved = save(draft, in: current, replacing: expected)
            if !saved { detailNotice = notice }
            return saved
        } catch TaskFileStore.StoreError.staleSnapshot {
            reload()
            detailConflicted = true
            detailNotice = String(localized: "本地任务数据已更改。请重新打开新建任务。")
        } catch {
            detailNotice = String(localized: "无法保存任务。编辑内容已保留，请重试。")
        }
        return false
    }

    @discardableResult
    func deleteEditor(_ draft: Editor) -> Bool {
        guard editor === draft, !draft.isNew, let datasetID = draft.datasetID else { return false }
        detailNotice = nil
        do {
            let (current, expected) = try latestSnapshot(for: datasetID)
            guard let index = current.tasks.firstIndex(where: { $0.id == draft.original.id }),
                  try equalWhenPersisted(current.tasks[index], draft.original) else {
                throw TaskFileStore.StoreError.staleSnapshot
            }
            var next = current
            next.tasks.remove(at: index)
            guard commit(next, basedOn: current, replacing: expected) else {
                reload()
                detailNotice = String(localized: "无法删除任务。请核对任务状态后重试。")
                return false
            }
            editor = nil
            return true
        } catch TaskFileStore.StoreError.staleSnapshot {
            reload()
            detailNotice = String(localized: "任务或本地数据已更新。请重新打开任务后再删除。")
        } catch {
            detailNotice = String(localized: "无法删除任务，请重试。")
        }
        return false
    }

    private func latestSnapshot(for datasetID: UUID, allowEmpty: Bool = false) throws -> (TaskSnapshot, TaskFileStore.WriteBase) {
        guard let snapshot, snapshot.datasetId == datasetID else { throw TaskFileStore.StoreError.staleSnapshot }
        let loaded = try store.load()
        if loaded.isNew, isNewDataset, allowEmpty { return (snapshot, .empty) }
        guard !loaded.isNew, !loaded.recovered, loaded.snapshot.datasetId == datasetID else {
            throw TaskFileStore.StoreError.staleSnapshot
        }
        return (loaded.snapshot, .persisted(loaded.snapshot))
    }

    private func equalWhenPersisted<Value: Encodable>(_ first: Value, _ second: Value) throws -> Bool {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(first) == encoder.encode(second)
    }

    func prepareAttachmentPreview(_ attachment: TaskAttachment) throws -> URL {
        try store.prepareAttachmentPreview(attachment)
    }

    func prepareAttachmentPreview(_ selection: AttachmentSelection) throws -> URL {
        try store.prepareAttachmentPreview(selection)
    }

    @discardableResult
    func saveEditor(keepingOpen: Bool = false) -> Bool {
        guard let editor else { return false }
        if editor.isManualNew {
            guard editor.voiceState.isSavePending else { return saveManualEditor(editor, keepingOpen: keepingOpen) }
            retryVoiceSave(in: editor)
            guard !editor.isNew else { return false }
        } else {
            guard !editor.isNew, saveExistingEditor(editor) else { return false }
        }
        if !keepingOpen { self.editor = nil }
        return true
    }

    private func saveExistingEditor(_ editor: Editor) -> Bool {
        detailNotice = nil
        guard let datasetID = editor.datasetID else { return false }
        let edited = editor.isDirty
        guard !edited || editor.canSave else {
            if !editor.exceedsTitleLimit {
                detailNotice = String(localized: "请输入任务标题后再保存。")
            }
            return false
        }
        do {
            let (current, expected) = try latestSnapshot(for: datasetID)
            guard let latest = current.tasks.first(where: { $0.id == editor.record.id }) else {
                throw TaskFileStore.StoreError.staleSnapshot
            }
            if edited {
                guard try equalWhenPersisted(latest, editor.original) else {
                    throw TaskFileStore.StoreError.staleSnapshot
                }
                guard save(editor, in: current, replacing: expected) else {
                    detailNotice = notice
                    return false
                }
            } else if try !equalWhenPersisted(current, snapshot) {
                reload()
            }
            if let saved = taskRecord(editor.record.id) { editor.reset(to: saved) }
            if edited { editor.savedEdit = true }
            detailConflicted = false
            return true
        } catch TaskFileStore.StoreError.staleSnapshot {
            reload()
            detailConflicted = true
            detailNotice = String(localized: "任务已更新。编辑内容已保留，请比较后重试。")
        } catch {
            detailNotice = String(localized: "无法保存任务。编辑内容已保留，请重试。")
        }
        return false
    }

    func discardEditorChanges() {
        reload()
        guard !loadFailed else {
            detailNotice = notice
            return
        }
        guard let editor, !editor.isNew, editor.datasetID == taskDatasetID,
              let record = taskRecord(editor.record.id) else {
            editor = nil
            return
        }
        editor.reset(to: record)
        editor.savedEdit = false
        detailNotice = nil
        detailConflicted = false
    }

    func resetEditor() {
        discardEditorChanges()
        notice = nil
    }

    func reminderDelivery(for draft: Editor, now: Date) -> TaskReminders.Delivery? {
        guard editor === draft, !draft.isNew, draft.record.completedAt == nil,
              !draft.isDirty, draft.original.reminderAt == draft.record.reminderAt else { return nil }
        if let date = draft.record.reminderAt, date <= now { return .expired }
        return reminders?.deliveries[draft.record.id]
    }

    func retryReminder(for draft: Editor) {
        guard editor === draft, !draft.isDirty, !draft.isNew, !detailConflicted,
              !loadFailed, draft.datasetID == taskDatasetID else { return }
        reminders?.update(tasks: tasks, mayAskPermission: true, retryID: draft.record.id)
    }

    func taskRecord(_ id: UUID) -> TaskRecord? {
        tasks.first { $0.id == id }
    }

    func taskRecords(named title: String) -> [TaskRecord] {
        tasks.filter { $0.title.localizedCaseInsensitiveCompare(title) == .orderedSame }
    }

    func confirmMainAssistantDeadline(_ command: ScopedTaskAssistantCommand, expectedTask: TaskRecord) throws {
        let (current, expected) = try latestSnapshot(for: command.datasetID)
        if let receipt = current.scopedAssistantReceipts?.first(where: { $0.id == command.id }) {
            guard receipt.command == command else { throw ScopedTaskAssistantError.staleTask }
            return
        }
        guard let task = current.tasks.first(where: { $0.id == command.taskID }),
              try equalWhenPersisted(task, expectedTask) else {
            throw ScopedTaskAssistantError.staleTask
        }
        var next = current
        _ = try command.apply(to: &next)
        guard commit(next, readBack: true, basedOn: current, replacing: expected) else {
            throw CocoaError(.fileWriteUnknown)
        }
    }

    func recoverTaskAssistant(_ id: UUID) {
        taskAssistant.thread(for: id).recover(snapshot?.scopedAssistantReceipts ?? [])
    }

    func commitAssistantCommand(_ command: ScopedTaskAssistantCommand) throws -> ScopedTaskAssistantReceipt {
        guard let snapshot else { throw ScopedTaskAssistantError.unavailable }
        let loaded = try store.load()
        guard !loaded.isNew, !loaded.recovered, loaded.snapshot.datasetId == snapshot.datasetId else {
            throw ScopedTaskAssistantError.unavailable
        }

        let snapshotChanged = loaded.snapshot.snapshotId != snapshot.snapshotId
        if snapshotChanged {
            self.snapshot = loaded.snapshot
            previousSnapshot = nil
            refreshCleanEditor()
        }

        if let receipt = loaded.snapshot.scopedAssistantReceipts?.first(where: { $0.id == command.id }) {
            guard receipt.command == command else { throw ScopedTaskAssistantError.invalidChange }
            return receipt
        }
        if snapshotChanged,
           let previous = snapshot.tasks.first(where: { $0.id == command.taskID }),
           var current = taskRecord(command.taskID),
           (previous.revision ?? 0) == (current.revision ?? 0) {
            current.revision = previous.revision
            current.createdAt = previous.createdAt
            current.updatedAt = previous.updatedAt
            guard current == previous else { throw ScopedTaskAssistantError.staleTask }
        }
        if editor?.record.id == command.taskID, editor?.isDirty == true {
            throw ScopedTaskAssistantError.unsavedEdits
        }
        var next = loaded.snapshot
        let receipt = try command.apply(to: &next)
        guard commit(next, readBack: true) else { throw CocoaError(.fileWriteUnknown) }
        refreshCleanEditor()
        return receipt
    }

    private func refreshCleanEditor() {
        if let editor, !editor.isDirty, let record = taskRecord(editor.record.id), editor.record != record {
            editor.reset(to: record)
        }
    }

    @discardableResult
    func confirmNewTask(_ draft: Editor) -> Bool {
        guard draft.isNew, let datasetID = draft.datasetID else { return false }
        if let reminder = draft.record.reminderAt, reminder <= .now {
            notice = String(localized: "提醒时间已过。请修改时间或清除提醒。")
            return false
        }
        do {
            let (current, expected) = try latestSnapshot(for: datasetID, allowEmpty: true)
            guard !current.tasks.contains(where: { $0.id == draft.record.id }),
                  save(draft, in: current, replacing: expected) else { return false }
            if editor === draft { editor = nil }
            return true
        } catch {
            notice = String(localized: "无法保存任务。请核对本机数据后重试。")
            return false
        }
    }

    private func save(_ editor: Editor, in current: TaskSnapshot? = nil,
                      replacing expected: TaskFileStore.WriteBase? = nil) -> Bool {
        guard editor.canSave, var next = current ?? snapshot else { return false }
        var record = editor.record
        if editor.isNew || record.title != editor.original.title { record.title = editor.trimmedTitle }
        if record.notes != editor.original.notes {
            record.assistantSuggestedNotes = record.assistantSuggestedNotes?.filter { record.notes.contains($0) }
        }
        let enteredReminder = editor.rechecksReminder || (!editor.voiceState.isSavePending
            && (editor.isNew || record.reminderAt != editor.original.reminderAt))
        if let reminder = record.reminderAt, reminder <= .now, enteredReminder {
            notice = String(localized: "提醒时间已过。请修改时间或清除提醒。")
            return false
        }
        let retryReminder = editor.rechecksReminder ? record.id : nil
        if editor.isNew {
            next.tasks.append(record)
        } else if editor.hasChanges {
            record.updatedAt = .now
            next.tasks = next.tasks.map { $0.id == record.id ? record : $0 }
        }
        if editor.hasChanges {
            let selected = record.tagIds ?? []
            next.tags = (next.tags ?? []) + editor.newTags.filter { selected.contains($0.id) }
            let interaction = editor.rawIntake.flatMap { text in
                text == record.title ? nil : MemoryInteraction(kind: .taskInput, text: text, taskID: record.id)
            }
            guard commit(next, adding: editor.pendingAttachments, retryReminder: retryReminder,
                         interaction: interaction, basedOn: current, replacing: expected) else { return false }
        } else if let retryReminder {
            reminders?.update(tasks: next.tasks, mayAskPermission: true, retryID: retryReminder)
        }
        return true
    }

    func listTarget(for record: TaskRecord) -> ListTarget? {
        taskDatasetID.map { ListTarget(datasetID: $0, record: record) }
    }

    @discardableResult
    func setCompleted(_ record: TaskRecord, completed: Bool) -> Bool {
        guard let target = listTarget(for: record), (record.completedAt != nil) != completed else { return false }
        let now = Date.now
        refreshToday()
        return updateListTarget(target) { task in
            task.completedAt = completed ? now : nil
            task.completedOn = completed ? TaskDay(now) : nil
        }
    }

    @discardableResult
    func planListTaskToday(_ target: ListTarget) -> Bool {
        refreshToday()
        guard target.record.completedAt == nil, !target.record.isInToday(today) else { return false }
        return updateListTarget(target) { $0.plannedOn = self.today }
    }

    @discardableResult
    func deleteListTask(_ target: ListTarget) -> Bool {
        updateListTarget(target, change: nil)
    }

    private func updateListTarget(_ target: ListTarget, change: ((inout TaskRecord) -> Void)?) -> Bool {
        guard editor?.isDirty != true else { return false }
        do {
            let (current, expected) = try latestSnapshot(for: target.datasetID)
            guard let index = current.tasks.firstIndex(where: { $0.id == target.id }),
                  try equalWhenPersisted(current.tasks[index], target.record) else {
                throw TaskFileStore.StoreError.staleSnapshot
            }
            var next = current
            if let change {
                change(&next.tasks[index])
                next.tasks[index].updatedAt = .now
            } else {
                next.tasks.remove(at: index)
            }
            guard commit(next, basedOn: current, replacing: expected) else { return false }
            if change == nil, editor?.record.id == target.id { editor = nil }
            refreshCleanEditor()
            return true
        } catch TaskFileStore.StoreError.staleSnapshot {
            reload()
            notice = String(localized: "任务或本地数据已更新。请重新打开任务后再操作。")
        } catch {
            notice = String(localized: "无法保存任务。请重试。")
        }
        return false
    }

    @discardableResult
    func acceptRecommendation(_ id: UUID) -> Bool {
        refreshToday()
        guard let datasetID = snapshot?.datasetId, let presented = taskRecord(id),
              todayRecommendations.contains(where: { $0.id == id }) else { return false }
        do {
            let (current, expected) = try latestSnapshot(for: datasetID)
            let recommendations = TodayRecommendation.items(for: current.tasks, today: today,
                                                             memory: memory?.contextForToday ?? [])
            guard recommendations.contains(where: { $0.id == id }),
                  let index = current.tasks.firstIndex(where: { $0.id == id }),
                  try equalWhenPersisted(current.tasks[index], presented) else {
                reload()
                notice = String(localized: "任务已更新，请核对推荐后再加入 Today。")
                return false
            }

            var next = current
            let previousDay = next.tasks[index].plannedOn
            next.tasks[index].plannedOn = today
            next.tasks[index].updatedAt = .now
            guard commit(next, basedOn: current, replacing: expected), let record = taskRecord(id) else { return false }
            recommendationUndo = RecommendationUndo(id: id, day: today, previousDay: previousDay, adoptedRecord: record)
            return true
        } catch {
            notice = String(localized: "无法保存今天的安排。请重新读取任务后重试。")
            return false
        }
    }

    func undoRecommendation() {
        refreshToday()
        guard canUndoRecommendation, let undo = recommendationUndo, let datasetID = snapshot?.datasetId else { return }
        do {
            let (current, expected) = try latestSnapshot(for: datasetID)
            guard let index = current.tasks.firstIndex(where: { $0.id == undo.id }),
                  try equalWhenPersisted(current.tasks[index], undo.adoptedRecord) else {
                recommendationUndo = nil
                notice = String(localized: "任务已更新，不能撤销这个安排。")
                return
            }
            var next = current
            next.tasks[index].plannedOn = undo.previousDay
            next.tasks[index].updatedAt = .now
            if commit(next, basedOn: current, replacing: expected) {
                recommendationUndo = nil
                previousSnapshot = nil
            }
        } catch {
            notice = String(localized: "无法撤销今天的安排。请重新读取任务后重试。")
        }
    }

    func undo() {
        guard var previousSnapshot else { return }
        previousSnapshot.scopedAssistantReceipts = snapshot?.scopedAssistantReceipts
        if rechecksUndoBase, let snapshot {
            do {
                let (current, expected) = try latestSnapshot(for: snapshot.datasetId)
                guard try equalWhenPersisted(current, snapshot) else {
                    throw TaskFileStore.StoreError.staleSnapshot
                }
                guard commit(previousSnapshot, basedOn: current, replacing: expected) else { return }
            } catch {
                notice = String(localized: "本地任务数据已更新，无法撤销这次更改。")
                return
            }
        } else if !commit(previousSnapshot) {
            return
        }
        self.previousSnapshot = nil
        if let editor, !editor.isNew, taskRecord(editor.record.id) == nil { self.editor = nil }
        refreshCleanEditor()
    }

    private var tasks: [TaskRecord] { snapshot?.tasks ?? [] }

    @discardableResult
    private func commit(
        _ pending: TaskSnapshot, adding attachments: [AttachmentSelection] = [],
        retryReminder: UUID? = nil, interaction: MemoryInteraction? = nil, readBack: Bool = false,
        basedOn current: TaskSnapshot? = nil, replacing expected: TaskFileStore.WriteBase? = nil
    ) -> Bool {
        guard !needsRecovery else { return false }
        var next = pending
        next.snapshotId = UUID()
        do {
            try advanceTaskRevisions(in: &next, from: current?.tasks ?? tasks)
            var saved = try store.save(next, adding: attachments, replacing: expected)
            if readBack {
                let loaded = try store.load()
                guard !loaded.recovered, loaded.snapshot.snapshotId == saved.snapshotId else {
                    throw CocoaError(.fileReadUnknown)
                }
                saved = loaded.snapshot
            }
            previousSnapshot = current ?? snapshot
            rechecksUndoBase = expected != nil
            snapshot = saved
            isNewDataset = false
            reminders?.update(tasks: saved.tasks, mayAskPermission: true, retryID: retryReminder)
            memory?.observe(tasks: saved.tasks, newInteraction: interaction)
            notice = nil
            return true
        } catch TaskFileStore.StoreError.staleSnapshot {
            notice = String(localized: "本地任务数据已更新。请核对后重试。")
            return false
        } catch {
            notice = attachments.isEmpty
                ? String(localized: "无法保存任务。请重试。")
                : String(localized: "无法保存任务或附件。请确认附件可访问后重试。")
            return false
        }
    }

    private func advanceTaskRevisions(in next: inout TaskSnapshot, from previous: [TaskRecord]) throws {
        let previousTasks = Dictionary(previous.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for index in next.tasks.indices {
            guard let previous = previousTasks[next.tasks[index].id] else { continue }
            var current = next.tasks[index]
            current.revision = previous.revision
            if current == previous {
                next.tasks[index].revision = previous.revision
            } else {
                let revision = previous.revision ?? 0
                guard revision < Int.max else { throw ScopedTaskAssistantError.invalidChange }
                next.tasks[index].revision = max(revision + 1, next.tasks[index].revision ?? 0)
            }
        }
    }
}
