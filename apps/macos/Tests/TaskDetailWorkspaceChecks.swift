import Foundation

@main
struct TaskDetailWorkspaceChecks {
    @MainActor
    private final class VoiceResponse {
        private var waiting: CheckedContinuation<TaskIntake.NewTask, Error>?
        private(set) var calls = 0

        func capture(_ source: String) async throws -> TaskIntake.NewTask {
            calls += 1
            return try await withCheckedThrowingContinuation { waiting = $0 }
        }

        func finish(_ result: Result<TaskIntake.NewTask, Error>) {
            precondition(waiting != nil)
            waiting?.resume(with: result)
            waiting = nil
        }
    }

    @MainActor
    static func main() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        try await testInstantSaveAndLongTitle(in: root.appending(path: "instant"))
        try await testManualPriorityAndSaveRetry(in: root.appending(path: "retry"), root: root)
        try await testLateResponses(in: root.appending(path: "late"))
        try testDeletion(in: root.appending(path: "delete"), root: root)
        try testManualAutosavePersistence(in: root.appending(path: "autosave"))
        try testListActionsAndOrdering(in: root.appending(path: "list"))
        try await testTodayVoice(in: root.appending(path: "today-voice"))
        try await testTodayVoiceRetries(in: root.appending(path: "today-voice-retry"))
        try await testTodayVoiceRejectsAnotherDataset(in: root.appending(path: "today-voice-conflict"))
        print("macOS task detail workspace checks passed")
    }

    @MainActor
    private static func testInstantSaveAndLongTitle(in directory: URL) async throws {
        let store = TaskFileStore(directory: directory)
        let workspace = TaskWorkspace(store: store)
        workspace.beginManualTask(plannedOn: workspace.today)
        let draft = workspace.editor!
        let id = draft.record.id
        let fullTitle = "把客户交付清单按照登记信息逐一核对并补齐所有缺少的签收材料"
        let source = fullTitle + "，备注写上核对回执"
        workspace.startVoiceCreation(source, in: draft) { source in
            try await TaskIntake().captureTask(source) { _, _ in
                Data("""
                    {"title":"\(fullTitle)","deadline":null,"plannedOn":null,"reminder":null,
                     "noteFacts":["核对回执"],"tagNames":[],"unclear":false}
                    """.utf8)
            }
        }
        try await waitUntil { !draft.isNew }
        let saved = try store.load().snapshot
        precondition(saved.tasks.map(\.id) == [id])
        precondition(saved.tasks[0].title.count == 20 && saved.tasks[0].title.hasSuffix("…"))
        precondition(saved.tasks[0].notes == "核对回执\n\n" + fullTitle)
        precondition(saved.tasks[0].plannedOn == workspace.today && workspace.editor === draft)
        if case .created = draft.voiceState {} else { preconditionFailure("Missing creation receipt") }

        workspace.retryVoiceSave(in: draft)
        workspace.startVoiceCreation(source, in: draft) { _ in
            preconditionFailure("A saved detail cannot run voice intake a second time")
        }
        workspace.editor = nil
        let reopened = TaskWorkspace(store: store)
        reopened.beginEditing(reopened.taskRecord(id)!)
        precondition(reopened.editor?.record.notes == saved.tasks[0].notes)
        let afterReopen = try store.load().snapshot
        precondition(afterReopen == saved)
    }

    @MainActor
    private static func testManualPriorityAndSaveRetry(in directory: URL, root: URL) async throws {
        let store = TaskFileStore(directory: directory)
        let work = TaskTag(name: "工作", color: .blue)
        try store.save(TaskSnapshot(tags: [work]))
        let workspace = TaskWorkspace(store: store)
        let voice = VoiceResponse()
        let modelPlan = workspace.today.addingDays(2)
        let past = Date.now.addingTimeInterval(-3_600)
        workspace.beginManualTask(plannedOn: workspace.today, tagID: work.id)
        let draft = workspace.editor!
        let id = draft.record.id
        let manualLongTitle = String(repeating: "👩‍💻", count: 21)
        draft.record.title = manualLongTitle
        draft.record.notes = "手写第一行\n手写第二行"
        draft.addTag(name: "  出差 ", available: workspace.tags)
        let travel = draft.newTags[0]
        draft.addTag(name: "出差", available: workspace.tags)
        precondition(draft.newTags == [travel])
        precondition(travel.color == TaskTagColor.allCases[workspace.tags.count % TaskTagColor.allCases.count])
        draft.addTag(name: "工 作", available: workspace.tags)
        draft.toggleTag(draft.newTags[1])

        let file = root.appending(path: "fixture.txt")
        try Data("附件内容".utf8).write(to: file)
        try draft.addAttachments([file])
        let attachment = draft.pendingAttachments[0]
        let pendingPreview = try workspace.prepareAttachmentPreview(attachment)
        let pendingText = try String(contentsOf: pendingPreview, encoding: .utf8)
        precondition(pendingText == "附件内容")
        try FileManager.default.removeItem(at: pendingPreview.deletingLastPathComponent())

        let source = "整理模型材料，加上紧急标签"
        workspace.startVoiceCreation(source, in: draft, capture: voice.capture)
        try await waitUntil { voice.calls == 1 }
        draft.record.dueOn = workspace.today
        draft.record.dueOn = nil
        draft.record.plannedOn = nil
        let modelTask = TaskIntake.NewTask(title: "模型标题", dueOn: modelPlan, plannedOn: modelPlan,
                                           reminderAt: past, notes: "模型备注", tagNames: ["紧急"])
        voice.finish(.success(modelTask))
        try await waitUntil { draft.voiceState.isSavePending }
        precondition(draft.record.title == manualLongTitle && draft.exceedsTitleLimit)
        precondition(draft.record.notes == "手写第一行\n手写第二行")
        precondition(draft.record.dueOn == nil && draft.record.plannedOn == nil && draft.record.reminderAt == nil)
        precondition(draft.record.tagIds == [work.id, travel.id])
        precondition(draft.record.attachmentIds == [attachment.id])
        let afterLongTitle = try store.load().snapshot
        precondition(afterLongTitle.tasks.isEmpty)

        draft.record.title = String(repeating: "👩‍💻", count: 20)
        precondition(draft.canSave)
        try FileManager.default.removeItem(at: file)
        workspace.retryVoiceSave(in: draft)
        precondition(draft.voiceState.isSavePending && workspace.detailNotice != nil)
        let afterWriteFailure = try store.load().snapshot
        precondition(afterWriteFailure == afterLongTitle)

        try Data("附件内容".utf8).write(to: file)
        workspace.retryVoiceSave(in: draft)
        workspace.retryVoiceSave(in: draft)
        precondition(!draft.isNew && voice.calls == 1 && workspace.editor === draft)
        let saved = try store.load().snapshot
        precondition(saved.tasks.map(\.id) == [id] && saved.attachments?.map(\.id) == [attachment.id])
        precondition(saved.tags == [work, travel])
        workspace.editor = nil
        let reopened = TaskWorkspace(store: store)
        precondition(reopened.taskRecord(id)?.notes == draft.record.notes)
        let preview = try reopened.prepareAttachmentPreview(saved.attachments![0])
        let savedText = try String(contentsOf: preview, encoding: .utf8)
        precondition(savedText == "附件内容")
        try FileManager.default.removeItem(at: preview.deletingLastPathComponent())
    }

    @MainActor
    private static func testLateResponses(in directory: URL) async throws {
        let store = TaskFileStore(directory: directory)
        let workspace = TaskWorkspace(store: store)
        let late = TaskIntake.NewTask(title: "过期响应")
        let voice = VoiceResponse()
        workspace.beginManualTask()
        var draft = workspace.editor!
        workspace.startVoiceCreation("网络请求", in: draft, capture: voice.capture)
        try await waitUntil { voice.calls == 1 }
        voice.finish(.failure(URLError(.notConnectedToInternet)))
        try await waitUntil {
            if case .retry("网络请求", .network) = draft.voiceState { true } else { false }
        }
        workspace.startVoiceCreation("网络请求", in: draft, capture: voice.capture)
        try await waitUntil { voice.calls == 2 }
        workspace.cancelVoiceCreation(in: draft)
        let next = VoiceResponse()
        workspace.startVoiceCreation("第二次录音", in: draft, capture: next.capture)
        try await waitUntil { next.calls == 1 }
        voice.finish(.success(late))
        await Task.yield()
        if case .organizing = draft.voiceState {} else { preconditionFailure("Old result changed a later request") }
        workspace.voiceConfigurationChanged(in: draft)
        next.finish(.success(late))
        await Task.yield()
        if case .retry("第二次录音", .configuration) = draft.voiceState {} else {
            preconditionFailure("Changing model should retain the last transcript")
        }
        let beforeCancel = try store.load()
        precondition(beforeCancel.isNew)

        workspace.startVoiceCreation("关窗", in: draft, capture: voice.capture)
        try await waitUntil { voice.calls == 3 }
        workspace.editor = nil
        workspace.beginManualTask()
        draft = workspace.editor!
        voice.finish(.success(late))
        let manualID = draft.record.id
        draft.record.title = "手动添加"
        workspace.startVoiceCreation("手动保存前的请求", in: draft, capture: next.capture)
        try await waitUntil { next.calls == 2 }
        precondition(workspace.saveEditor())
        next.finish(.success(late))
        await Task.yield()
        let saved = try store.load().snapshot
        precondition(saved.tasks.map(\.id) == [manualID] && saved.tasks[0].title == "手动添加")
    }

    @MainActor
    private static func testManualAutosavePersistence(in directory: URL) throws {
        let store = TaskFileStore(directory: directory)
        let workspace = TaskWorkspace(store: store)
        workspace.beginManualTask(plannedOn: workspace.today, tagID: TaskTag.importantId)
        let draft = workspace.editor!
        let id = draft.record.id
        draft.record.notes = "标题尚未提交"
        precondition(!workspace.saveEditor(keepingOpen: true) && workspace.editor === draft)
        let beforeValidInput = try store.load()
        precondition(beforeValidInput.isNew)

        draft.record.title = "独立任务"
        precondition(workspace.saveEditor(keepingOpen: true))
        precondition(workspace.editor === draft && draft.record.id == id && draft.savedEdit && !draft.isDirty)
        draft.record.notes = "保持同一详情"
        precondition(workspace.saveEditor(keepingOpen: true))
        var saved = try store.load().snapshot
        precondition(saved.tasks.map(\.id) == [id] && saved.tasks[0].notes == "保持同一详情")

        let second = TaskRecord(title: "另一个任务")
        saved.tasks.append(second)
        try store.save(saved)
        let otherWindow = TaskWorkspace(store: store)
        otherWindow.beginEditing(otherWindow.taskRecord(second.id)!)
        otherWindow.editor?.record.notes = "别的任务同时写入"
        precondition(otherWindow.saveEditor())
        draft.record.notes = "本任务的写入"
        precondition(workspace.saveEditor(keepingOpen: true))
        let afterOther = try store.load().snapshot
        precondition(afterOther.tasks.map(\.notes) == ["本任务的写入", "别的任务同时写入"])

        otherWindow.reload()
        otherWindow.beginEditing(otherWindow.taskRecord(id)!)
        otherWindow.editor?.record.notes = "第二个窗口更新同一任务"
        precondition(otherWindow.saveEditor())
        draft.record.notes = "在冲突时保留"
        precondition(!workspace.saveEditor(keepingOpen: true) && workspace.detailConflicted)
        precondition(workspace.editor === draft && draft.record.notes == "在冲突时保留")
        workspace.discardEditorChanges()
        precondition(workspace.editor === draft && !workspace.detailConflicted
                     && draft.record.notes == "第二个窗口更新同一任务")
        draft.confirmReminder(.now.addingTimeInterval(-60))
        precondition(!workspace.saveEditor(keepingOpen: true) && draft.record.reminderAt != nil)
        draft.confirmReminder(nil)
        precondition(workspace.saveEditor(keepingOpen: true))

        let lock = directory.appending(path: "manifest.lock")
        try FileManager.default.removeItem(at: lock)
        try FileManager.default.createDirectory(at: lock, withIntermediateDirectories: false)
        draft.record.notes = "失败留原内容"
        precondition(!workspace.saveEditor(keepingOpen: true) && workspace.editor === draft
                     && draft.record.notes == "失败留原内容")
        try FileManager.default.removeItem(at: lock)
        precondition(workspace.saveEditor(keepingOpen: true))
        let final = try store.load().snapshot
        precondition(final.tasks.count == 2 && final.tasks[0].id == id && final.tasks[0].notes == "失败留原内容")
    }

    @MainActor
    private static func testListActionsAndOrdering(in directory: URL) throws {
        let store = TaskFileStore(directory: directory)
        let today = TaskDay(.now)
        let yesterday = today.addingDays(-1)!
        let tomorrow = today.addingDays(1)!
        let tag = TaskTag.importantId
        let first = TaskRecord(title: "甲", plannedOn: today, tagIds: [tag])
        let hidden = TaskRecord(title: "隐藏")
        let second = TaskRecord(title: "乙", tagIds: [tag])
        let overdue = TaskRecord(title: "过期", dueOn: yesterday, plannedOn: today)
        let future = TaskRecord(title: "未来", dueOn: tomorrow, reminderAt: .now.addingTimeInterval(1000))
        let completed = TaskRecord(title: "历史", dueOn: yesterday, completedAt: .now, tagIds: [tag])
        try store.save(TaskSnapshot(tasks: [first, hidden, second, overdue, future, completed]))
        let a = TaskWorkspace(store: store)
        let b = TaskWorkspace(store: store)
        precondition(a.listTasks(in: .overdue).map(\.id) == [overdue.id])
        precondition(a.listTasks(in: .pending).map(\.id) == [first.id, hidden.id, second.id])
        precondition(a.listTasks(in: .future).map(\.id) == [future.id])
        precondition(a.listTasks(in: .completed, tagID: tag).map(\.id) == [completed.id])
        let filtered = [first.id, second.id]
        precondition(!a.moveListTask(first.id, to: overdue.id, in: .pending, tagID: tag, expectedIDs: filtered))
        precondition(a.moveListTask(first.id, to: second.id, in: .pending, tagID: tag, expectedIDs: filtered))
        precondition(!b.moveListTask(first.id, to: second.id, in: .pending, tagID: tag, expectedIDs: filtered))
        precondition(TaskWorkspace(store: store).listTasks(in: .pending).map(\.id) == [second.id, hidden.id, first.id])
        precondition(a.todayTasks.contains { $0.id == first.id })

        let oldTarget = a.listTarget(for: a.taskRecord(future.id)!)!
        b.beginEditing(b.taskRecord(hidden.id)!)
        b.editor?.record.notes = "另一个任务编辑"
        precondition(b.saveEditor())
        precondition(a.planListTaskToday(oldTarget))
        let scheduled = a.taskRecord(future.id)!
        precondition(scheduled.plannedOn == today && scheduled.dueOn == tomorrow && scheduled.reminderAt != nil)
        precondition(a.taskRecord(hidden.id)?.notes == "另一个任务编辑")
        precondition(!a.deleteListTask(oldTarget))
        precondition(!a.setCompleted(future, completed: true))
        precondition(a.setCompleted(scheduled, completed: true))
        precondition(a.completedToday.contains { $0.id == future.id })
        let updatedTarget = a.listTarget(for: a.taskRecord(future.id)!)!
        precondition(a.deleteListTask(updatedTarget) && a.taskRecord(future.id) == nil)
    }

    @MainActor
    private static func testTodayVoice(in directory: URL) async throws {
        let store = TaskFileStore(directory: directory)
        let workspace = TaskWorkspace(store: store)
        let response = VoiceResponse()
        workspace.startTodayVoiceCreation("明天核对发票", capture: response.capture)
        try await waitUntil { response.calls == 1 }
        let original = try store.load()
        precondition(original.isNew && workspace.editor == nil)
        let tomorrow = workspace.today.addingDays(1)!
        let model = TaskIntake.NewTask(title: "核对发票", dueOn: nil, plannedOn: tomorrow, reminderAt: nil)
        response.finish(.success(model))
        try await waitUntil { if case .created = workspace.todayVoiceState { true } else { false } }
        let stored = try store.load().snapshot
        guard case .created(let id) = workspace.todayVoiceState else { preconditionFailure() }
        precondition(stored.tasks.count == 1 && stored.tasks[0].id == id && stored.tasks[0].plannedOn == tomorrow)
        precondition(workspace.todayTasks.isEmpty && workspace.editor == nil)
        workspace.retryTodayVoiceSave()
        let afterRetry = try store.load().snapshot
        precondition(afterRetry == stored)
    }

    @MainActor
    private static func testTodayVoiceRetries(in directory: URL) async throws {
        let store = TaskFileStore(directory: directory)
        try store.save(TaskSnapshot())
        let workspace = TaskWorkspace(store: store)
        let response = VoiceResponse()
        let source = "九点登记提醒"
        workspace.startTodayVoiceCreation(source, capture: response.capture)
        try await waitUntil { response.calls == 1 }
        let reference = workspace.todayVoiceReference
        response.finish(.failure(URLError(.notConnectedToInternet)))
        try await waitUntil {
            if case .retry(source, .network) = workspace.todayVoiceState { return true }
            return false
        }
        workspace.startTodayVoiceCreation(source, capture: response.capture)
        try await waitUntil { response.calls == 2 }
        precondition(workspace.todayVoiceReference == reference)
        let lock = directory.appending(path: "manifest.lock")
        try FileManager.default.removeItem(at: lock)
        try FileManager.default.createDirectory(at: lock, withIntermediateDirectories: false)
        let elapsed = Date.now.addingTimeInterval(-60)
        response.finish(.success(TaskIntake.NewTask(title: "登记提醒", dueOn: nil, plannedOn: nil, reminderAt: elapsed)))
        try await waitUntil { if case .savePending = workspace.todayVoiceState { true } else { false } }
        let failed = try store.load().snapshot
        precondition(failed.tasks.isEmpty && workspace.notice != nil)
        try FileManager.default.removeItem(at: lock)
        workspace.retryTodayVoiceSave()
        guard case .created(let id) = workspace.todayVoiceState else { preconditionFailure("Missing receipt") }
        let saved = try store.load().snapshot
        precondition(saved.tasks.count == 1 && saved.tasks[0].id == id && saved.tasks[0].reminderAt != nil)
        precondition(saved.tasks[0].plannedOn == workspace.today && response.calls == 2)
        workspace.beginEditing(workspace.taskRecord(id)!)
        precondition(workspace.reminderDelivery(for: workspace.editor!, now: .now) == .expired)
        workspace.retryTodayVoiceSave()
        let retried = try store.load().snapshot
        precondition(retried == saved)
    }

    @MainActor
    private static func testTodayVoiceRejectsAnotherDataset(in directory: URL) async throws {
        let store = TaskFileStore(directory: directory)
        try store.save(TaskSnapshot())
        let workspace = TaskWorkspace(store: store)
        let response = VoiceResponse()
        let source = "换库前的请求"
        workspace.startTodayVoiceCreation(source, capture: response.capture)
        try await waitUntil { response.calls == 1 }
        response.finish(.failure(URLError(.notConnectedToInternet)))
        try await waitUntil { if case .retry = workspace.todayVoiceState { true } else { false } }
        let replacement = TaskSnapshot(tasks: [TaskRecord(title: "其他库")])
        try store.save(replacement)
        workspace.startTodayVoiceCreation(source, capture: response.capture)
        if case .idle = workspace.todayVoiceState {} else { preconditionFailure("Cross-library retry not blocked") }
        let after = try store.load().snapshot
        precondition(after.datasetId == replacement.datasetId && after.tasks.map(\.title) == ["其他库"])
        precondition(response.calls == 1)
    }

    @MainActor
    private static func testDeletion(in directory: URL, root: URL) throws {
        let store = TaskFileStore(directory: directory)
        let file = root.appending(path: "deleted-task-attachment.txt")
        try Data("fixture".utf8).write(to: file)
        let attachment = try AttachmentSelection(url: file)
        let task = TaskRecord(title: "任务删除", completedAt: .now, completedOn: TaskDay(.now),
                              attachmentIds: [attachment.id])
        let other = TaskRecord(title: "保留这条")
        try store.save(TaskSnapshot(tasks: [task, other]), adding: [attachment])
        let workspace = TaskWorkspace(store: store)
        workspace.beginEditing(workspace.taskRecord(task.id)!)
        let draft = workspace.editor!
        draft.record.notes = "尚未保存的修改"

        var concurrent = try store.load().snapshot
        concurrent.tasks[0].notes = "同版本旧版写入"
        try store.save(concurrent)
        precondition(!workspace.deleteEditor(draft) && workspace.editor === draft)
        let changedTarget = try store.load().snapshot
        precondition(changedTarget == concurrent)

        precondition(workspace.taskRecord(task.id)?.notes == "同版本旧版写入")
        workspace.beginEditing(workspace.taskRecord(task.id)!)
        let refreshed = workspace.editor!
        var otherUpdate = changedTarget
        otherUpdate.snapshotId = UUID()
        otherUpdate.tasks[1].notes = "其他入口同时写入"
        try store.save(otherUpdate)
        let lock = directory.appending(path: "manifest.lock")
        try FileManager.default.removeItem(at: lock)
        try FileManager.default.createDirectory(at: lock, withIntermediateDirectories: false)
        precondition(!workspace.deleteEditor(refreshed) && workspace.editor === refreshed && workspace.detailNotice != nil)
        let afterDeleteFailure = try store.load().snapshot
        precondition(afterDeleteFailure == otherUpdate)
        try FileManager.default.removeItem(at: lock)
        precondition(workspace.deleteEditor(refreshed) && workspace.editor == nil)
        let deleted = try store.load().snapshot
        precondition(deleted.tasks == [otherUpdate.tasks[1]] && deleted.attachments?.isEmpty == true)
        precondition(workspace.completedToday.isEmpty)
        workspace.undo()
        let restored = try store.load().snapshot
        precondition(restored.tasks == otherUpdate.tasks && restored.attachments == otherUpdate.attachments)

        workspace.beginEditing(workspace.taskRecord(task.id)!)
        let originalDomainEditor = workspace.editor!
        var otherDomain = restored
        otherDomain.datasetId = UUID()
        try store.save(otherDomain)
        workspace.reload()
        precondition(!workspace.deleteEditor(originalDomainEditor))
        let afterRejectedDelete = try store.load().snapshot
        precondition(afterRejectedDelete == otherDomain)

        do {
            try store.save(deleted, replacing: .persisted(restored))
            preconditionFailure("A conditional write accepted a different data domain")
        } catch TaskFileStore.StoreError.staleSnapshot {}
    }

    @MainActor
    private static func waitUntil(_ meetsCondition: () -> Bool) async throws {
        for _ in 0..<300 {
            if meetsCondition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        preconditionFailure("Timed out waiting for an observable task detail state")
    }
}
