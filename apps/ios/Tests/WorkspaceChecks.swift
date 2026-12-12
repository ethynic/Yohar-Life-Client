import Foundation
import os
import UserNotifications

@main
struct WorkspaceChecks {
    @MainActor
    static func main() async throws {
        let calendar = Calendar(identifier: .gregorian)
        let monday = calendar.date(from: DateComponents(year: 2026, month: 11, day: 23))!
        let workspace = Workspace(clock: { monday }, calendar: calendar)
        let initialCount = workspace.tasks.count

        workspace.send("周四要发布 Mac 版，帮我看看怎么准备。")
        let question = workspace.messages.last!
        precondition(question.choices.count == 3)
        workspace.composer = "保留这段未发送文字"
        workspace.pane = .tasks
        workspace.scope = .all
        workspace.pane = .assistant
        precondition(workspace.composer == "保留这段未发送文字")
        precondition(workspace.activeQuestionID == question.id && workspace.scope == .all)

        workspace.choose(question.choices[0], in: question.id)
        let advice = workspace.messages.last!
        precondition(advice.steps.first?.contains("试装") == true)
        workspace.choose(question.choices[1], in: question.id)
        precondition(workspace.messages.last?.id == advice.id)
        let draftID = advice.draftID!
        workspace.openDraft(draftID)
        workspace.updateDraft(draftID) {
            $0.title = "  发布准备  "
            $0.suggestions[1].isSelected = false
        }
        workspace.pane = .tasks
        workspace.pane = .assistant
        workspace.returnToConversation()
        workspace.openDraft(draftID)
        let edited = workspace.review!
        precondition(edited.cleanTitle == "发布准备" && edited.selectedSuggestions.count == 2)
        precondition(workspace.tasks.count == initialCount)
        workspace.confirm(draftID, version: edited.version - 1)
        precondition(workspace.tasks.count == initialCount && workspace.reviewID == draftID)
        workspace.confirm(draftID, version: edited.version)
        workspace.confirm(draftID, version: edited.version)
        precondition(workspace.tasks.count == initialCount + 1 && workspace.scope == .all)
        precondition(workspace.tasks.first?.suggestions.count == 2 && workspace.draft(draftID) == nil)

        workspace.send("帮我准备 Mac 版发布。")
        workspace.send("还没打包")
        let secondAdvice = workspace.messages.last!
        precondition(secondAdvice.steps.first?.contains("先产出") == true)
        precondition(workspace.draft(secondAdvice.draftID!)?.deadline == nil)

        workspace.send("明天给供应商回电话")
        let quickCard = workspace.draft(workspace.messages.last!.draftID!)!
        precondition(workspace.review == nil)
        workspace.confirm(quickCard.id, version: quickCard.version)
        precondition(workspace.tasks.count == initialCount + 1 && workspace.draft(quickCard.id) != nil)
        workspace.openDraft(quickCard.id)
        let quick = workspace.review!
        precondition(quick.title == "给供应商回电话" && quick.suggestions.isEmpty)
        precondition(quick.deadline == calendar.date(byAdding: .day, value: 1, to: monday))
        workspace.returnToConversation()
        precondition(workspace.tasks.count == initialCount + 1)

        let budget = workspace.tasks.first { $0.title == "核对项目预算" }!
        workspace.send("把「不存在」的截止改到明天")
        precondition(workspace.review == nil)
        workspace.send("把「核对项目预算」的截止改到明天")
        precondition(workspace.review == nil)
        workspace.openDraft(workspace.messages.last!.draftID!)
        let reschedule = workspace.review!
        workspace.toggleComplete(budget.id)
        workspace.confirm(reschedule.id, version: reschedule.version)
        precondition(workspace.draftError != nil && workspace.reviewID == reschedule.id)
        precondition(workspace.tasks.first { $0.id == budget.id }?.deadline == budget.deadline)
        workspace.send("把「核对项目预算」的截止改到明天")
        precondition(workspace.review == nil)
        workspace.openDraft(workspace.messages.last!.draftID!)
        let current = workspace.review!
        workspace.confirm(current.id, version: current.version)
        let updatedBudget = workspace.tasks.first { $0.id == budget.id }!
        precondition(updatedBudget.completedAt != nil && updatedBudget.deadline == quick.deadline)
        precondition(workspace.draft(quick.id) != nil && workspace.composer == "保留这段未发送文字")

        try checkSaveRetry()
        checkCompletedHistory(from: monday, calendar: calendar)
        checkManualTaskDetails(from: monday, calendar: calendar)
        checkRecommendationsAndTaskActions(from: monday, calendar: calendar)
        try checkTaskPersistence(from: monday, calendar: calendar)
        try checkConcurrentTaskDetails(from: monday, calendar: calendar)
        try await checkImmediateReminderSave(from: monday, calendar: calendar)
        try checkLegacyRecommendations(from: monday, calendar: calendar)
        try await checkAssistantModel()
        try await checkScopedAssistant(from: monday, calendar: calendar)
        try await checkNewTaskVoice()
        try await checkTodayVoice()
        try await checkTaskList()
        try await checkTaskDetailAutoSave()
        print("通过：任务确认、详情自动保存、推荐撤销、标签配色、新任务续聊、附件导入和重启读回")
    }

    @MainActor
    private static func checkTodayVoice() async throws {
        let suite = "workspace-today-voice-\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [WorkspaceModelProtocol.self]
        let models = TaskModelSettings(keyStore: WorkspaceModelKeys(), defaults: defaults,
                                       client: CloudTaskModelClient(configuration: config))
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        let recordedAt = calendar.date(from: .init(year: 2026, month: 11, day: 25, hour: 9))!
        var now = recordedAt
        let fm = FileManager.default
        let directory = fm.temporaryDirectory.appending(path: "today-voice-\(UUID())", directoryHint: .isDirectory)
        let backup = directory.appendingPathExtension("backup")
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? fm.removeItem(at: directory)
            try? fm.removeItem(at: backup)
        }
        let store = TaskFileStore(directory: directory)
        let system = ReminderTestNotifications()
        system.status = .authorized
        let reminders = TaskReminders(notifications: system, clock: { now })
        let workspace = Workspace(clock: { now }, calendar: calendar, store: store, reminders: reminders, models: models)
        precondition(!workspace.prepareTodayVoice() && workspace.todayVoiceResult == .configureModel)
        try models.saveKey("offline-test-placeholder", for: .deepSeek)
        try models.useDefault(.deepSeek)
        models.selectModel(.deepSeekFlash, for: .deepSeek)
        workspace.assistantConfigurationChanged()
        precondition(workspace.todayVoiceResult == nil)
        workspace.composer = "保留助理未发文字"
        workspace.openTaskDetail()
        workspace.updateTaskDetail { $0.notes = "保留手填表单" }
        await workspace.createTodayTaskFromVoice("测试 Today 直录")
        precondition(workspace.taskDetail?.fields.notes == "保留手填表单" && workspace.tasks.isEmpty)
        workspace.discardTaskDetailEdits()

        await workspace.createTodayTaskFromVoice("测试 Today 直录")
        precondition(workspace.todayVoiceResult == .retryCapture && workspace.hasPendingTodayVoiceTask)
        await workspace.createTodayTaskFromVoice("测试超长语音标题")
        precondition(workspace.tasks.isEmpty)
        await workspace.retryTodayVoiceTask()
        await reminders.finishPendingUpdates()
        let first = workspace.tasks.first!
        precondition(workspace.todayVoiceResult == .created && workspace.todayVoiceTaskID == first.id)
        precondition(workspace.scope == .today && workspace.pane == .tasks && workspace.taskDetail == nil)
        precondition(workspace.composer == "保留助理未发文字" && workspace.messages.isEmpty)
        precondition(workspace.openTasks.map(\.id) == [first.id])
        precondition(workspace.reminderNotice == nil && reminders.deliveries[first.id] == nil && system.requests.isEmpty)
        workspace.dismissTodayVoiceReceipt()
        precondition(workspace.todayVoiceResult == nil && workspace.todayVoiceTaskID == nil)

        await workspace.createTodayTaskFromVoice("测试超长语音标题")
        let futureID = workspace.todayVoiceTaskID!
        precondition(workspace.todayVoiceResult == .created && !workspace.openTasks.contains { $0.id == futureID })
        workspace.openTodayVoiceReceipt()
        precondition(workspace.taskDetail?.fields.title == String(WorkspaceModelProtocol.longVoiceTitle.prefix(19)) + "…")
        precondition(workspace.taskDetail?.fields.notes == WorkspaceModelProtocol.longVoiceTitle)
        precondition(workspace.todayVoiceResult == nil && workspace.taskDetail?.taskID == futureID)
        workspace.closeTaskDetail()
        precondition(workspace.toggleComplete(first.id))
        precondition(workspace.completedToday.contains { $0.id == first.id })
        precondition(workspace.toggleComplete(first.id))

        try fm.moveItem(at: directory, to: backup)
        try Data().write(to: directory)
        precondition(!workspace.toggleComplete(first.id) && workspace.openTasks.contains { $0.id == first.id })
        let reminderSource = "明天下午三点提醒我联系供应商，确认交付日期，加上重要标签"
        await workspace.createTodayTaskFromVoice(reminderSource)
        precondition(workspace.todayVoiceResult == .retrySave && workspace.hasPendingTodayVoiceTask && workspace.tasks.count == 2)
        try fm.removeItem(at: directory)
        try fm.moveItem(at: backup, to: directory)
        let other = Workspace(clock: { now }, calendar: calendar, store: store)
        other.openTaskDetail(first.id)
        other.updateTaskDetail { $0.notes = "并发工作区的修改" }
        other.closeTaskDetail()
        now = calendar.date(from: .init(year: 2026, month: 11, day: 26, hour: 15, minute: 1))!
        await workspace.retryTodayVoiceTask()
        await workspace.retryTodayVoiceTask()
        await reminders.finishPendingUpdates()
        let expiredID = workspace.todayVoiceTaskID!
        precondition(workspace.todayVoiceResult == .createdReminderExpired && workspace.tasks.count == 3)
        precondition(workspace.tasks.first(where: { $0.id == first.id })?.notes == "并发工作区的修改")
        precondition(system.requests.isEmpty && workspace.reminderNotice == nil)
        workspace.openTodayVoiceReceipt()
        precondition(workspace.taskDetailReminderDelivery == .expired && workspace.taskDetail?.taskID == expiredID)
        workspace.closeTaskDetail()

        let outdatedModel = Task { await workspace.createTodayTaskFromVoice("测试 Today 迟到返回") }
        let respondToOutdatedModel = try await takeDelayedTodayResponse()
        models.selectModel(.deepSeekPro, for: .deepSeek)
        respondToOutdatedModel()
        await outdatedModel.value
        precondition(workspace.todayVoiceResult == .retryCapture && workspace.tasks.count == 3)
        workspace.discardTodayVoiceTask()

        let oldLibrary = Task { await workspace.createTodayTaskFromVoice("测试 Today 迟到返回") }
        let respondToOldLibrary = try await takeDelayedTodayResponse()
        let replacement = try store.save(TaskSnapshot())
        respondToOldLibrary()
        await oldLibrary.value
        precondition(workspace.todayVoiceResult == .replacedLibrary && workspace.hasPendingTodayVoiceTask)
        await workspace.retryTodayVoiceTask()
        let afterReplacement = try store.load().snapshot
        precondition(afterReplacement == replacement && afterReplacement.tasks.isEmpty)
        print("通过：Today 原地直录、草稿隔离、失败重试、跨日过期提醒、回执定位、完成返回值及晚回保护")
    }

    private static func takeDelayedTodayResponse() async throws -> @Sendable () -> Void {
        for _ in 0..<200 {
            let response = WorkspaceModelProtocol.heldTodayResponse.withLock {
                let pending = $0
                $0 = nil
                return pending
            }
            if let response { return response }
            try await Task.sleep(for: .milliseconds(5))
        }
        throw URLError(.timedOut)
    }

    @MainActor
    private static func checkTaskList() async throws {
        let fm = FileManager.default
        let directory = fm.temporaryDirectory.appending(path: "task-list-\(UUID())", directoryHint: .isDirectory)
        let backup = directory.appendingPathExtension("backup")
        defer {
            try? fm.removeItem(at: directory)
            try? fm.removeItem(at: backup)
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        let now = calendar.date(from: .init(year: 2026, month: 11, day: 25, hour: 10))!.addingTimeInterval(0.6)
        let today = TaskDay(now, timeZone: .gmt)
        let yesterday = today.addingDays(-1)!
        let tomorrow = today.addingDays(1)!
        let futureAlarm = tomorrow.date(in: .gmt)!.addingTimeInterval(6 * 3_600)
        let important = TaskTag.importantId
        let first = TaskRecord(title: "今日一", plannedOn: today, tagIds: [important], createdAt: now, updatedAt: now)
        let hidden = TaskRecord(title: "其他标签", dueOn: today, createdAt: now, updatedAt: now)
        let second = TaskRecord(title: "今日二", dueOn: today, tagIds: [important], createdAt: now, updatedAt: now)
        let third = TaskRecord(title: "今日三", dueOn: today, tagIds: [important], createdAt: now, updatedAt: now)
        let overdue = TaskRecord(title: "逾期", dueOn: yesterday, plannedOn: today, createdAt: now, updatedAt: now)
        let oldPlan = TaskRecord(title: "以前安排", plannedOn: yesterday, createdAt: now, updatedAt: now)
        let upcoming = TaskRecord(title: "未来截止", dueOn: tomorrow, reminderAt: futureAlarm, tagIds: [important],
                                  createdAt: now, updatedAt: now)
        let completed = TaskRecord(title: "已完成", dueOn: yesterday, completedAt: now, createdAt: now, updatedAt: now)
        let store = TaskFileStore(directory: directory)
        let rows = [first, hidden, second, third, overdue, oldPlan, upcoming, completed]
        try store.save(TaskSnapshot(tasks: rows))
        let original = try store.load().snapshot
        let system = ReminderTestNotifications()
        system.status = .authorized
        let reminders = TaskReminders(notifications: system, clock: { now })
        let workspace = Workspace(clock: { now }, calendar: calendar, store: store, reminders: reminders)
        let other = Workspace(clock: { now }, calendar: calendar, store: store)
        let todayOrder = workspace.openTasks.map(\.id)
        workspace.scope = .all
        other.scope = .all
        precondition(workspace.taskListTasks(in: .overdue).map(\.id) == [overdue.id])
        precondition(workspace.taskListTasks(in: .completed).map(\.id) == [completed.id])
        precondition(workspace.taskListTasks(in: .future).map(\.id) == [upcoming.id])
        let unfiltered = [first.id, hidden.id, second.id, third.id, oldPlan.id]
        precondition(workspace.taskListTasks(in: .pending).map(\.id) == unfiltered)

        workspace.tagFilterID = important
        let filtered = [first.id, second.id, third.id]
        precondition(workspace.taskListTasks(in: .pending).map(\.id) == filtered)
        precondition(workspace.moveTaskListTasks(in: .pending, from: [0], to: 3, expectedIDs: filtered, expectedFilter: important))
        precondition(!other.moveTaskListTasks(in: .pending, from: [0], to: 5, expectedIDs: unfiltered, expectedFilter: nil))
        precondition(other.storageNotice != nil)
        let secondOrder = [second.id, third.id, first.id]
        precondition(workspace.taskListTasks(in: .pending).map(\.id) == secondOrder)
        precondition(workspace.moveTaskListTasks(in: .pending, from: [0], to: 2, expectedIDs: secondOrder, expectedFilter: important))
        let thirdOrder = [third.id, second.id, first.id]
        precondition(workspace.moveTaskListTasks(in: .pending, from: [0], to: 3, expectedIDs: thirdOrder, expectedFilter: important))
        let finalPending = [second.id, hidden.id, first.id, third.id, oldPlan.id]
        let reopened = Workspace(clock: { now }, calendar: calendar, store: store)
        reopened.scope = .all
        precondition(reopened.taskListTasks(in: .pending).map(\.id) == finalPending)
        reopened.scope = .today
        precondition(reopened.openTasks.map(\.id) == todayOrder)
        let afterOrder = try store.load().snapshot
        precondition(afterOrder == original)

        workspace.tagFilterID = nil
        precondition(!workspace.moveTaskListTasks(in: .pending, from: [0], to: 1, expectedIDs: thirdOrder, expectedFilter: important))
        precondition(!workspace.moveTaskListTasks(in: .completed, from: [0], to: 1, expectedIDs: [completed.id], expectedFilter: nil))
        try fm.moveItem(at: directory, to: backup)
        try Data().write(to: directory)
        precondition(!workspace.moveTaskListTasks(in: .pending, from: [0], to: 5, expectedIDs: finalPending, expectedFilter: nil))
        try fm.removeItem(at: directory)
        try fm.moveItem(at: backup, to: directory)
        precondition(workspace.taskListTasks(in: .pending).map(\.id) == finalPending)

        let staleTarget = workspace.taskListTarget(upcoming.id)!
        let staleOrder = workspace.taskListTasks(in: .pending).map(\.id)
        other.openTaskDetail(upcoming.id)
        other.updateTaskDetail { $0.notes = "另一窗口更新了备注" }
        other.closeTaskDetail()
        precondition(!workspace.moveTaskListTasks(in: .pending, from: [0], to: 3, expectedIDs: staleOrder, expectedFilter: nil))
        workspace.planListTaskToday(staleTarget)
        workspace.deleteListTask(staleTarget)
        precondition(workspace.openListTaskReminder(staleTarget) == nil)
        let fresh = workspace.taskListTarget(upcoming.id)!
        precondition(fresh.record.plannedOn == nil && fresh.record.notes == "另一窗口更新了备注")
        workspace.openTaskDetail(upcoming.id)
        workspace.updateTaskDetail { $0.notes = "同一任务在右侧未保存" }
        workspace.planListTaskToday(fresh)
        workspace.deleteListTask(fresh)
        precondition(workspace.taskListTarget(upcoming.id)?.record == fresh.record &&
                     workspace.taskDetail?.fields.notes == "同一任务在右侧未保存" && workspace.storageNotice != nil)
        workspace.discardTaskDetailEdits()
        workspace.planListTaskToday(fresh)
        let planned = workspace.taskListTarget(upcoming.id)!
        precondition(planned.record.plannedOn == today && planned.record.dueOn == tomorrow && planned.record.reminderAt == futureAlarm)
        precondition(planned.record.revision == (fresh.record.revision ?? 0) + 1 && planned.record.tagIds == [important])
        await reminders.finishPendingUpdates()
        precondition(!system.requests.isEmpty)

        let afterPlan = try store.load().snapshot
        precondition(workspace.openListTaskReminder(planned) == workspace.taskDetail?.id && workspace.taskDetail?.taskID == upcoming.id)
        let whileReminderOpen = try store.load().snapshot
        precondition(whileReminderOpen == afterPlan)
        workspace.closeTaskDetail()
        other.openTaskDetail(hidden.id)
        other.updateTaskDetail { $0.notes = "删除别的任务时保留我" }
        other.closeTaskDetail()
        workspace.deleteListTask(planned)
        await reminders.finishPendingUpdates()
        precondition(workspace.taskListTarget(upcoming.id) == nil && system.requests.isEmpty)
        precondition(workspace.taskListTarget(hidden.id)?.record.notes == "删除别的任务时保留我")
        // The successful edit immediately before this move retained subsecond timestamps in memory.
        let pendingAfterWrite = workspace.taskListTasks(in: .pending).map(\.id)
        workspace.openTaskDetail(hidden.id)
        workspace.updateTaskDetail { $0.notes = "本地立即排序" }
        workspace.closeTaskDetail()
        precondition(workspace.moveTaskListTasks(in: .pending, from: [0], to: 5, expectedIDs: pendingAfterWrite, expectedFilter: nil))

        let previousLibrary = workspace.taskListTarget(first.id)!
        try store.save(TaskSnapshot(tasks: rows))
        workspace.reloadTasks()
        precondition(workspace.taskListTasks(in: .pending).map(\.id) == unfiltered)
        workspace.deleteListTask(previousLibrary)
        precondition(workspace.taskListTarget(first.id) != nil && workspace.storageNotice != nil)
        print("通过：清单分组、过滤槽位、连续排序、重启、并发防护、提醒复用和删除排程")
    }

    @MainActor
    private static func checkAssistantModel() async throws {
        let suite = "workspace-assistant-check-\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [WorkspaceModelProtocol.self]
        let keys = WorkspaceModelKeys()
        let models = TaskModelSettings(keyStore: keys, defaults: defaults,
                                       client: CloudTaskModelClient(configuration: config))
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        let start = calendar.date(from: .init(year: 2026, month: 11, day: 25))!
        let saturday = calendar.date(byAdding: .day, value: 3, to: start)!
        var clock = start
        let workspace = Workspace(clock: { clock }, calendar: calendar, models: models)
        let initialCount = workspace.tasks.count
        workspace.composer = "测试只读答复"
        precondition(!workspace.canUseAssistant)
        precondition(!workspace.sendComposer() && workspace.composer == "测试只读答复")
        workspace.summarizeToday()
        precondition(!workspace.send("把核对项目预算改到明天"))
        precondition(workspace.messages.isEmpty && WorkspaceModelProtocol.requests.withLock(\.isEmpty))

        try models.saveKey("offline-test-placeholder", for: .deepSeek)
        precondition(!workspace.canUseAssistant)
        try models.useDefault(.deepSeek)
        models.selectModel(.deepSeekPro, for: .deepSeek)
        precondition(workspace.canUseAssistant)
        precondition(workspace.sendComposer() && workspace.composer.isEmpty)
        precondition(!workspace.send("不应发送的重复消息"))
        try await waitForModel(workspace)
        precondition(workspace.messages.last?.text == "这是只读答复。" && workspace.review == nil)

        precondition(workspace.send("本周六去买露营用品"))
        try await waitForModel(workspace)
        precondition(workspace.canRetryAssistant && workspace.review == nil)
        precondition(workspace.messages.filter { $0.text == "本周六去买露营用品" }.count == 1)
        clock = calendar.date(byAdding: .day, value: 1, to: start)!
        workspace.retryAssistant()
        try await waitForModel(workspace)
        clock = start
        precondition(workspace.review == nil && workspace.tasks.count == initialCount)
        workspace.openDraft(workspace.messages.last!.draftID!)
        let scheduled = workspace.review!
        precondition(scheduled.plannedDay.map { calendar.isDate($0, inSameDayAs: saturday) } == true)
        precondition(scheduled.deadline == nil && scheduled.reminderAt == nil)
        precondition(workspace.tasks.count == initialCount)
        precondition(workspace.messages.filter { $0.text == "本周六去买露营用品" }.count == 1)
        workspace.confirm(scheduled.id, version: scheduled.version)
        let receipt = workspace.messages.last?.id
        workspace.openDraft(scheduled.id)
        workspace.confirm(scheduled.id, version: scheduled.version)
        precondition(workspace.tasks.count == initialCount + 1 && workspace.tasks.first?.plannedDay == scheduled.plannedDay)
        precondition(workspace.review == nil && workspace.draft(scheduled.id) == nil && workspace.messages.last?.id == receipt)

        precondition(workspace.send("帮我准备测试审核"))
        try await waitForModel(workspace)
        let question = workspace.messages.last!
        precondition(question.choices.count == 2)
        workspace.choose(question.choices[0], in: question.id)
        try await waitForModel(workspace)
        let advice = workspace.messages.last!
        let proposed = workspace.draft(advice.draftID!)!
        precondition(proposed.suggestions.map(\.text) == ["先核对样本。", "用测试表记录差异。"])
        precondition(proposed.notes == "已有样本")

        precondition(workspace.send("明天下午三点提醒我拿测试样品，加上重要标签"))
        try await waitForModel(workspace)
        precondition(workspace.review == nil)
        workspace.openDraft(workspace.messages.last!.draftID!)
        let reminder = workspace.review!
        precondition(reminder.deadline == nil && reminder.tagIDs == [TaskTag.importantId])
        precondition(reminder.reminderAt == calendar.date(from: .init(year: 2026, month: 11, day: 26, hour: 15)))
        workspace.confirm(reminder.id, version: reminder.version)
        precondition(workspace.tasks.first?.reminderAt == reminder.reminderAt)
        precondition(workspace.tasks.first?.tagIDs == reminder.tagIDs)

        let requests = WorkspaceModelProtocol.requests.withLock { $0 }
        precondition(requests.count == 6 && requests.allSatisfy { !$0.contains("核对项目预算") })
        precondition(requests[1] == requests[2])
        try models.saveKey("offline-test-placeholder", for: .bigModel)
        try models.useDefault(.bigModel)
        precondition(models.assistantProvider == .bigModel && workspace.canUseAssistant)
        try models.useDefault(.deepSeek)
        defaults.set(CloudTaskModelProvider.bigModel.rawValue, forKey: "iosAssistantConsentProvider.v1")
        let restored = TaskModelSettings(keyStore: keys, defaults: defaults)
        precondition(restored.assistantProvider == .deepSeek && restored.selectedModel(for: .deepSeek) == .deepSeekPro)

        workspace.openDraft(proposed.id)
        workspace.updateDraft(proposed.id) { $0.title = "保留修改的审核草稿" }
        workspace.composer = "保留输入框里的文字"
        let history = workspace.messages.map(\.id)
        try models.removeKey(for: .deepSeek)
        precondition(!workspace.canUseAssistant && workspace.review?.title == "保留修改的审核草稿")
        workspace.confirm(proposed.id, version: workspace.review!.version)
        workspace.summarizeToday()
        precondition(!workspace.sendComposer() && workspace.composer == "保留输入框里的文字")
        precondition(workspace.messages.map(\.id) == history && workspace.draft(proposed.id) != nil)
        precondition(WorkspaceModelProtocol.requests.withLock(\.count) == 6)

        defaults.set(CloudTaskModelProvider.deepSeek.rawValue, forKey: "taskIntakeProvider")
        let missingKey = TaskModelSettings(keyStore: keys, defaults: defaults)
        precondition(missingKey.defaultProvider == .deepSeek && missingKey.assistantProvider == nil)
        print("通过：未配置拦截、保存即用、旧配置恢复、移除后保留草稿、模型答复与任务确认")
    }

    @MainActor
    private static func checkScopedAssistant(from day: Date, calendar: Calendar) async throws {
        let files = FileManager.default
        let directory = files.temporaryDirectory.appending(path: "scoped-ios-check-\(UUID())")
        defer { try? files.removeItem(at: directory) }
        let suite = "scoped-ios-model-check-\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [WorkspaceModelProtocol.self]
        let models = TaskModelSettings(keyStore: WorkspaceModelKeys(), defaults: defaults,
                                       client: CloudTaskModelClient(configuration: config))
        let store = TaskFileStore(directory: directory)
        let seed = Workspace(clock: { day }, calendar: calendar)
        let a = seed.tasks[0].id
        let b = seed.tasks[1].id
        let legacyTitle = " " + String(repeating: "旧", count: 21) + " "
        var snapshot = TaskSnapshot(tasks: seed.tasks.map {
            $0.record(previous: nil, timeZone: calendar.timeZone, now: day)
        }, tags: seed.tags.filter { !$0.id.hasPrefix("builtin:") })
        snapshot.tasks[1].title = legacyTitle
        snapshot.tasks[1].notes = "另一项任务才有的资料"
        try store.save(snapshot)

        let workspace = Workspace(clock: { day }, calendar: calendar, store: store, models: models)
        let routeA = WorkspaceAssistantRoute.task(a)
        let routeB = WorkspaceAssistantRoute.task(b)
        workspace.composer = "主会话的草稿"
        workspace.openTaskDetail(a)
        workspace.closeTaskDetail(bringingToAssistant: true)
        let thread = workspace.taskAssistantThread(for: a)
        precondition(workspace.assistantRoute == routeA && workspace.messages.isEmpty)
        workspace.setAssistantDraft("备注加上以原批复为准", at: routeA)
        precondition(!workspace.sendAssistantDraft(at: routeA) && thread.issue == .modelRequired)
        precondition(thread.messages.isEmpty && thread.draft == "备注加上以原批复为准")

        try models.saveKey("offline-test-placeholder", for: .deepSeek)
        try models.useDefault(.deepSeek)
        models.selectModel(.deepSeekPro, for: .deepSeek)
        workspace.retryTaskAssistant(a)
        precondition(workspace.canSendAssistantMessage(at: routeA))
        precondition(workspace.sendAssistantDraft(at: routeA))
        precondition(thread.messages.map(\.role) == [.user, .assistant] && thread.draft.isEmpty)
        let firstSave = try store.load().snapshot
        precondition(firstSave.tasks[0].notes == "以原批复为准" && firstSave.tasks[0].revision == 1)
        precondition(thread.messages.last?.text == firstSave.scopedAssistantReceipts?.last?.message)
        workspace.setAssistantDraft("预算会话的草稿", at: routeA)

        precondition(!models.allowsDiscussion)
        precondition(workspace.sendAssistantMessage("测试这个任务怎么推进？", at: routeA))
        try await waitForTaskAssistant(thread, expected: .needsPermission)
        models.allowsDiscussion = true
        precondition(!models.includesNotes)
        models.includesNotes = true
        workspace.retryTaskAssistant(a)
        workspace.openTaskDetail(b)
        workspace.updateTaskDetail { $0.notes += "，已手动更新" }
        workspace.closeTaskDetail(bringingToAssistant: true)
        precondition(workspace.assistantRoute == routeB && workspace.canSendAssistantMessage(at: routeB))
        workspace.setAssistantDraft("评审会话的草稿", at: routeB)
        precondition(workspace.taskAssistantThread(for: b).messages.isEmpty)
        try await waitForTaskAssistant(thread)
        let question = thread.messages.last!
        precondition(question.choices == ["有已核对的样表", "还没有样表"])
        precondition(workspace.assistantRoute == routeB)
        workspace.receiveAssistantTranscript("预算的部分转写", at: routeA,
                                             datasetID: workspace.assistantDatasetID, shouldSend: true)
        workspace.receiveAssistantTranscript("已切换数据集的转写", at: routeB, datasetID: UUID(), shouldSend: true)
        precondition(workspace.assistantDraft(at: routeA) == "预算会话的草稿\n预算的部分转写")
        precondition(workspace.assistantDraft(at: routeB) == "评审会话的草稿")
        let legacy = try store.load().snapshot.tasks[1]
        precondition(legacy.title == legacyTitle && legacy.notes == "另一项任务才有的资料，已手动更新")

        workspace.openTaskDetail(a)
        workspace.closeTaskDetail(bringingToAssistant: true)
        precondition(workspace.sendAssistantMessage(question.choices[0], at: routeA))
        try await waitForTaskAssistant(thread)
        let advice = thread.messages.last!
        precondition(advice.suggestedNote == "用样表核对本期差异。")
        precondition(workspace.conversationTask?.notes == "以原批复为准")
        workspace.saveTaskAssistantSuggestion(advice.id, taskID: a)
        workspace.saveTaskAssistantSuggestion(advice.id, taskID: a)
        precondition(workspace.conversationTask?.notes == "以原批复为准\n用样表核对本期差异。")
        precondition(workspace.conversationTask?.version == 2)
        precondition(thread.messages.filter { $0.role == .assistant }.count == 4)

        workspace.returnFromTaskAssistant(a)
        precondition(workspace.taskDetail?.taskID == a && workspace.pane == .tasks)
        let character = "👩🏽‍💻"
        let validTitle = String(repeating: character, count: 20)
        workspace.updateTaskDetail { $0.title = validTitle + character }
        workspace.closeTaskDetail(bringingToAssistant: true)
        precondition(workspace.taskTitleIsTooLong && workspace.taskDetail?.fields.title == validTitle + character)
        workspace.updateTaskDetail { $0.title = validTitle }
        workspace.closeTaskDetail(bringingToAssistant: true)
        precondition(workspace.conversationTask?.title == validTitle)

        let manifest = directory.appending(path: "manifest.json")
        let manifestBytes = try Data(contentsOf: manifest)
        try Data("damaged".utf8).write(to: manifest, options: .atomic)
        precondition(workspace.sendAssistantMessage("备注加上等待最终签字", at: routeA))
        precondition(thread.issue == .writeFailed && workspace.conversationTask?.version == 3)
        let recovered = try store.load()
        precondition(recovered.recovered)
        try manifestBytes.write(to: manifest, options: .atomic)
        workspace.retryTaskAssistant(a)
        let saved = try store.load().snapshot
        precondition(saved.tasks[0].revision == 4 && saved.tasks[0].notes.hasSuffix("等待最终签字"))
        precondition(saved.scopedAssistantReceipts?.count == 3 && thread.issue == nil)

        workspace.openMainAssistant()
        precondition(workspace.assistantRoute == .main && workspace.composer == "主会话的草稿" && workspace.messages.isEmpty)
        let restored = Workspace(clock: { day }, calendar: calendar, store: store, models: models)
        restored.openTaskDetail(a)
        restored.closeTaskDetail(bringingToAssistant: true)
        precondition(restored.taskAssistantThread(for: a).messages == thread.messages)
        precondition(restored.assistantDraft(at: routeA) == "预算会话的草稿\n预算的部分转写")
        precondition(restored.assistantDraft(at: routeB) == "评审会话的草稿")
        precondition(restored.conversationTask?.version == 4)
        print("通过：iOS 任务会话隔离、模型配置恢复、条件追问与建议确认、写入失败重试、标题校验与重启读回")
    }

    @MainActor
    private static func waitForTaskAssistant(_ thread: ScopedTaskAssistantThread, expected: ScopedTaskAssistantIssue? = nil) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while thread.pending && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        precondition(!thread.pending && thread.issue == expected)
    }

    @MainActor
    private static func waitForModel(_ workspace: Workspace) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while workspace.isRequestingAssistant && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        precondition(!workspace.isRequestingAssistant)
    }

    @MainActor
    private static func checkNewTaskVoice() async throws {
        let suite = "workspace-voice-task-\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [WorkspaceModelProtocol.self]
        let models = TaskModelSettings(keyStore: WorkspaceModelKeys(), defaults: defaults,
                                       client: CloudTaskModelClient(configuration: config))
        try models.saveKey("offline-test-placeholder", for: .deepSeek)
        try models.useDefault(.deepSeek)
        models.selectModel(.deepSeekFlash, for: .deepSeek)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        let now = calendar.date(from: .init(year: 2026, month: 11, day: 25, hour: 9))!
        let fm = FileManager.default
        let directory = fm.temporaryDirectory.appending(path: "voice-create-\(UUID())", directoryHint: .isDirectory)
        let backup = directory.appendingPathExtension("backup")
        defer {
            try? fm.removeItem(at: directory)
            try? fm.removeItem(at: backup)
        }
        let store = TaskFileStore(directory: directory)
        let workspace = Workspace(clock: { now }, calendar: calendar, store: store, models: models)
        let utterance = "明天下午三点提醒我联系供应商，确认交付日期，加上重要标签"
        workspace.openTaskDetail()
        workspace.updateTaskDetail { $0.notes = "手动保留备注" }
        let id = workspace.taskDetail!.id
        do {
            try await workspace.createTaskFromVoice("还没想好", detailID: id)
            preconditionFailure("不清楚的语音不能填充字段")
        } catch CloudTaskModelError.unclear {
            precondition(workspace.tasks.isEmpty && workspace.taskDetail?.fields.notes == "手动保留备注")
        }
        try await workspace.createTaskFromVoice(utterance, detailID: id)
        let fields = workspace.taskDetail!.fields
        let created = try store.load().snapshot.tasks
        precondition(created.count == 1 && workspace.taskDetail?.taskID == created[0].id)
        precondition(workspace.taskDetail?.createdFromVoice == true && workspace.messages.isEmpty)
        precondition(fields.title == "联系供应商" && fields.notes == "手动保留备注")
        precondition(fields.reminderAt == calendar.date(from: .init(year: 2026, month: 11, day: 26, hour: 15)))
        precondition(fields.tagIDs == [TaskTag.importantId] && fields.deadline == nil)
        workspace.closeTaskDetail()
        precondition(workspace.tasks.count == 1 && workspace.tasks.first?.id == created[0].id)

        workspace.openTaskDetail()
        do {
            try await workspace.createTaskFromVoice(utterance, detailID: id)
            preconditionFailure("过期请求不能填充新表单")
        } catch is CancellationError {
            precondition(workspace.taskDetail?.fields.title.isEmpty == true)
        }
        let pending = workspace.taskDetail!.id
        let other = Workspace(clock: { now }, calendar: calendar, store: store)
        other.openTaskDetail(created[0].id)
        other.updateTaskDetail { $0.notes = "另一工作区更新的备注" }
        other.closeTaskDetail()
        try fm.moveItem(at: directory, to: backup)
        try Data().write(to: directory)
        try await workspace.createTaskFromVoice(utterance, detailID: pending)
        precondition(workspace.tasks.count == 1 && workspace.taskDetail?.voiceNeedsSave == true)
        precondition(workspace.taskDetail?.fields.notes == "确认交付日期" && workspace.taskDetailSaveError != nil)
        try fm.removeItem(at: directory)
        try fm.moveItem(at: backup, to: directory)
        workspace.saveNewVoiceTask(detailID: pending)
        workspace.saveNewVoiceTask(detailID: pending)
        precondition(workspace.tasks.count == 2 && workspace.taskDetail?.createdFromVoice == true)
        precondition(workspace.tasks.first(where: { $0.id == created[0].id })?.notes == "另一工作区更新的备注")

        let second = workspace.taskDetail!.taskID!
        try fm.moveItem(at: directory, to: backup)
        try Data().write(to: directory)
        workspace.deleteTaskDetail(second)
        precondition(workspace.tasks.count == 2 && workspace.taskDetail?.taskID == second && workspace.taskDetailSaveError != nil)
        try fm.removeItem(at: directory)
        try fm.moveItem(at: backup, to: directory)
        workspace.deleteTaskDetail(second)
        let remaining = try store.load().snapshot.tasks
        precondition(workspace.taskDetail == nil && workspace.tasks.count == 1 && remaining.map(\.id) == [created[0].id])

        workspace.openTaskDetail()
        workspace.updateTaskDetail { $0.notes = "保留手填备注" }
        try await workspace.createTaskFromVoice("测试超长语音标题", detailID: workspace.taskDetail!.id)
        let savedLongTitle = try store.load().snapshot.tasks.first { $0.id == workspace.taskDetail?.taskID }!
        let fullTitle = WorkspaceModelProtocol.longVoiceTitle
        precondition(fullTitle.count == 27 && savedLongTitle.title == String(fullTitle.prefix(19)) + "…")
        precondition(savedLongTitle.notes == "保留手填备注\n\n" + fullTitle)
        precondition(savedLongTitle.dueOn == TaskDay(iso8601: "2026-11-27"))
        precondition(savedLongTitle.plannedOn == TaskDay(iso8601: "2026-11-26"))
        precondition(workspace.taskDetail?.createdFromVoice == true)
        workspace.closeTaskDetail()
        precondition(workspace.tasks.count == 2)
        print("通过：模型返回 27 字标题仍即时保存，完整原标题与手填备注、日期保留")
        print("通过：语音即时写入、手填保留、保存失败重试且不重复、删除失败保留和重启读回")
    }

    @MainActor
    private static func checkRecommendationsAndTaskActions(from start: Date, calendar: Calendar) {
        let workspace = Workspace(clock: { start }, calendar: calendar)
        let suggestion = workspace.recommendations.first!
        let original = suggestion.task
        precondition(original.title == "合同发给法务审核" && !workspace.isOnToday(original))
        precondition(suggestion.reason.contains("给法务留出审核时间"))
        workspace.openTaskDetail(original.id)
        workspace.updateTaskDetail { $0.notes = "无需再请法务审核。" }
        workspace.closeTaskDetail()
        precondition(workspace.recommendations.first?.reason == "明天截止，今天可以先推进。")
        workspace.acceptRecommendation(suggestion.id)
        precondition(workspace.openTasks.contains { $0.id == original.id })
        precondition(workspace.canUndoRecommendation && !workspace.recommendations.contains { $0.id == original.id })
        workspace.undoRecommendation()
        precondition(workspace.recommendations.first?.task.deadline == original.deadline && !workspace.canUndoRecommendation)

        workspace.openTaskDetail(original.id)
        precondition(workspace.canPlanTaskDetailToday)
        workspace.planTaskDetailToday()
        precondition(!workspace.canPlanTaskDetailToday && workspace.recommendations.first?.id == original.id)
        workspace.closeTaskDetail(bringingToAssistant: true)
        precondition(workspace.conversationTask?.id == original.id && workspace.conversationTask?.deadline == original.deadline)
        precondition(workspace.openTasks.contains { $0.id == original.id })

        workspace.scope = .all
        workspace.composer = "未发送文字"
        workspace.openTaskDetail()
        workspace.closeTaskDetail(bringingToAssistant: true)
        precondition(workspace.taskTitleIsMissing && workspace.taskDetail != nil)
        workspace.updateTaskDetail {
            $0.title = "整理素材"
            $0.notes = "分两批"
        }
        workspace.addTaskDetailTag(" 预算 ")
        workspace.addTaskDetailTag("预算")
        precondition(workspace.taskDetail?.newTags.count == 1 && workspace.taskDetail?.newTags.first?.color == .purple)
        workspace.closeTaskDetail(bringingToAssistant: true)
        precondition(workspace.taskDetail == nil && workspace.pane == .assistant)
        precondition(workspace.conversationTask?.title == "整理素材" && workspace.conversationTask?.notes == "分两批")
        precondition(workspace.composer == "未发送文字" && workspace.tags.count(where: { $0.name == "预算" }) == 1)

        let another = Workspace(clock: { start }, calendar: calendar)
        let recommendation = another.recommendations.first!
        another.acceptRecommendation(recommendation.id)
        another.toggleComplete(recommendation.id)
        another.undoRecommendation()
        precondition(!another.canUndoRecommendation)
        precondition(another.tasks.first { $0.id == recommendation.id }?.completedAt == start)
    }

    @MainActor
    private static func checkTaskPersistence(from start: Date, calendar: Calendar) throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appending(path: "workspace-check-\(UUID())", directoryHint: .isDirectory)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let store = TaskFileStore(directory: root.appending(path: "workspace", directoryHint: .isDirectory))
        let workspace = Workspace(clock: { start }, calendar: calendar, store: store)
        precondition(!workspace.storageUnavailable && workspace.tasks.isEmpty)
        precondition(workspace.tags.map(\.id) == TaskTag.builtIn.map(\.id) && workspace.recommendations.isEmpty)
        workspace.openTaskDetail()
        workspace.closeTaskDetail()
        precondition(workspace.taskDetail == nil && workspace.tasks.isEmpty)
        let emptyRestart = Workspace(clock: { start }, calendar: calendar, store: store)
        precondition(emptyRestart.tasks.isEmpty && emptyRestart.recommendations.isEmpty)
        let firstLoad = try store.load()
        precondition(firstLoad.isNew)
        workspace.openTaskDetail()
        workspace.updateTaskDetail { $0.title = "第一项真实任务" }
        workspace.closeTaskDetail()
        precondition(workspace.openTasks.map(\.title) == ["第一项真实任务"])
        precondition(workspace.recommendations.isEmpty)
        let baseline = workspace.tasks
        let id = baseline[0].id
        let fixture = root.appending(path: "qa-attachment.txt")
        let fixtureBytes = Data("本机附件测试".utf8)
        try fixtureBytes.write(to: fixture)
        workspace.openTaskDetail(id)
        workspace.updateTaskDetail { $0.reminderAt = start.addingTimeInterval(-120) }
        workspace.closeTaskDetail()
        precondition(workspace.taskDetail?.taskID == id && workspace.taskReminderIsPast)
        precondition(workspace.tasks[0].reminderAt == nil)

        let reminder = start.addingTimeInterval(3600)
        workspace.updateTaskDetail {
            $0.notes = "保存并读回这段备注"
            $0.reminderAt = reminder
        }
        workspace.addTaskDetailTag("法务", color: .purple)
        let draftID = workspace.taskDetail!.id
        do {
            try workspace.importAttachments([fixture, root], into: draftID)
            preconditionFailure("文件夹不可导入为附件")
        } catch {
            precondition(workspace.detailAttachments.isEmpty)
        }
        try workspace.importAttachments([fixture], into: draftID)
        let attachment = workspace.detailAttachments[0]
        let pendingPreview = try workspace.previewDetailAttachment(attachment.id)
        let pendingBytes = try Data(contentsOf: pendingPreview.selection.url)
        precondition(pendingBytes == fixtureBytes && attachment.name == fixture.lastPathComponent)
        pendingPreview.removeStagedCopy()
        let outdated = try WorkspaceAttachmentDraft(source: fixture)
        workspace.importAttachmentDrafts([outdated], into: UUID())
        precondition(!fm.fileExists(atPath: outdated.selection.url.path))
        precondition(workspace.detailAttachments.count == 1)

        let hold = root.appending(path: "workspace-copy", directoryHint: .isDirectory)
        try fm.moveItem(at: store.directory, to: hold)
        try Data().write(to: store.directory)
        workspace.closeTaskDetail()
        precondition(workspace.taskDetailSaveError != nil && workspace.taskDetail?.id == draftID)
        precondition(workspace.detailAttachments.first?.id == attachment.id && workspace.tasks[0].notes.isEmpty)
        try fm.removeItem(at: store.directory)
        try fm.moveItem(at: hold, to: store.directory)
        workspace.closeTaskDetail()
        precondition(workspace.taskDetail == nil)
        precondition(workspace.tasks[0].version == 1)

        let reloaded = Workspace(clock: { start }, calendar: calendar, store: store)
        precondition(reloaded.tasks.map(\.id) == baseline.map(\.id))
        precondition(reloaded.tasks[0].notes == "保存并读回这段备注" && reloaded.tasks[0].reminderAt == reminder)
        precondition(reloaded.tags.contains { $0.name == "法务" })
        reloaded.openTaskDetail(id)
        precondition(reloaded.detailAttachments.first?.id == attachment.id)
        let savedPreview = try reloaded.previewDetailAttachment(attachment.id)
        let savedBytes = try Data(contentsOf: savedPreview.selection.url)
        precondition(savedBytes == fixtureBytes && savedPreview.selection.fileName == fixture.lastPathComponent)
        savedPreview.removeStagedCopy()
        reloaded.removeDetailAttachment(attachment.id)
        reloaded.updateTaskDetail { $0.reminderAt = nil }
        reloaded.closeTaskDetail()
        reloaded.toggleComplete(id)
        let latest = try store.load().snapshot
        precondition(latest.attachments?.isEmpty == true && fm.fileExists(atPath: fixture.path))
        precondition(latest.tasks[0].attachmentIds?.isEmpty == true && latest.tasks[0].completedAt != nil)
        precondition(latest.tasks[0].reminderAt == nil)

        reloaded.send("帮我准备 Mac 版发布")
        reloaded.choose(reloaded.messages.last!.choices[0], in: reloaded.messages.last!.id)
        reloaded.openDraft(reloaded.messages.last!.draftID!)
        let proposal = reloaded.review!
        try fm.moveItem(at: store.directory, to: hold)
        try Data().write(to: store.directory)
        reloaded.confirm(proposal.id, version: proposal.version)
        precondition(reloaded.review?.id == proposal.id && reloaded.tasks.count == baseline.count)
        try fm.removeItem(at: store.directory)
        try fm.moveItem(at: hold, to: store.directory)
        reloaded.confirm(proposal.id, version: proposal.version)
        reloaded.confirm(proposal.id, version: proposal.version)
        let final = Workspace(clock: { start }, calendar: calendar, store: store)
        precondition(final.tasks.count == baseline.count + 1)
        precondition(final.tasks.first?.suggestions == proposal.selectedSuggestions)

        let badStore = TaskFileStore(directory: root.appending(path: "unreadable", directoryHint: .isDirectory))
        try fm.createDirectory(at: badStore.directory, withIntermediateDirectories: true)
        let manifest = badStore.directory.appending(path: "manifest.json")
        let invalid = Data("unreadable snapshot".utf8)
        try invalid.write(to: manifest)
        let failedLoad = Workspace(clock: { start }, calendar: calendar, store: badStore)
        failedLoad.openTaskDetail()
        let unchanged = try Data(contentsOf: manifest)
        precondition(failedLoad.storageUnavailable && failedLoad.taskDetail == nil && unchanged == invalid)
    }

    @MainActor
    private static func checkConcurrentTaskDetails(from start: Date, calendar: Calendar) throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "workspace-concurrent-\(UUID())", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = TaskFileStore(directory: root)
        let first = TaskRecord(title: "待删除任务", createdAt: start, updatedAt: start)
        let legacyTitle = String(repeating: "旧", count: 21)
        let second = TaskRecord(title: legacyTitle, createdAt: start, updatedAt: start)
        _ = try store.save(TaskSnapshot(tasks: [first, second]))
        let a = Workspace(clock: { start }, calendar: calendar, store: store)
        let b = Workspace(clock: { start }, calendar: calendar, store: store)

        a.openTaskDetail(first.id)
        a.updateTaskDetail { $0.notes = "A 的详情草稿" }
        let draftID = a.taskDetail?.id
        b.openTaskDetail(first.id)
        b.updateTaskDetail { $0.notes = "B 保存了当前任务" }
        b.closeTaskDetail()
        a.deleteTaskDetail(first.id)
        precondition(a.taskDetail?.id == draftID && a.taskDetail?.fields.notes == "A 的详情草稿")
        precondition(a.taskDetailNeedsReload)
        let conflicted = try store.load()
        precondition(conflicted.snapshot.tasks.first?.notes == "B 保存了当前任务")

        a.reloadTaskDetail()
        precondition(a.taskDetail?.fields.notes == "B 保存了当前任务" && !a.taskDetailNeedsReload)
        b.openTaskDetail(second.id)
        b.updateTaskDetail { $0.notes = "B 另存了不相关任务" }
        b.closeTaskDetail()
        a.deleteTaskDetail(first.id)
        let deleted = try store.load()
        precondition(a.taskDetail == nil && deleted.snapshot.tasks.map(\.id) == [second.id])
        precondition(deleted.snapshot.tasks.first?.notes == "B 另存了不相关任务")
        precondition(deleted.snapshot.tasks.first?.title == legacyTitle)

        a.openTaskDetail()
        a.updateTaskDetail { $0.title = String(repeating: "新", count: 21) }
        a.closeTaskDetail()
        precondition(a.taskTitleIsTooLong && a.taskDetail?.taskID == nil && a.tasks.count == 1)
        a.updateTaskDetail { $0.title = "新库待保存草稿" }
        let replacement = TaskRecord(title: "新库已有任务", createdAt: start, updatedAt: start)
        _ = try store.save(TaskSnapshot(tasks: [replacement]))
        a.closeTaskDetail()
        precondition(a.taskDetailNeedsReload && a.taskDetail?.fields.title == "新库待保存草稿")
        a.reloadTaskDetail()
        precondition(!a.taskDetailNeedsReload && a.taskDetail?.fields.title == "新库待保存草稿")
        a.closeTaskDetail()
        let reloaded = try store.load()
        precondition(reloaded.snapshot.tasks.map(\.title) == ["新库待保存草稿", "新库已有任务"])
        print("通过：两工作区同库无关变动不回滚，同一任务删除冲突保留表单，换库后恢复新建")
    }

    @MainActor
    private static func checkTaskDetailAutoSave() async throws {
        let files = FileManager.default
        let directory = files.temporaryDirectory.appending(path: "detail-autosave-\(UUID())", directoryHint: .isDirectory)
        let store = TaskFileStore(directory: directory.appending(path: "tasks", directoryHint: .isDirectory))
        let heldStore = directory.appending(path: "held-tasks", directoryHint: .isDirectory)
        let attachment = directory.appending(path: "source.txt")
        try files.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data("attachment fixture".utf8).write(to: attachment)
        let suite = "detail-autosave-\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? files.removeItem(at: directory)
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        let clock = calendar.date(from: .init(year: 2026, month: 11, day: 25, hour: 9))!
        let notification = ReminderTestNotifications()
        notification.status = .authorized
        let reminders = TaskReminders(notifications: notification, clock: { clock })
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [WorkspaceModelProtocol.self]
        let models = TaskModelSettings(keyStore: WorkspaceModelKeys(), defaults: defaults,
                                       client: CloudTaskModelClient(configuration: config))
        try models.saveKey("autosave-test-fixture", for: .deepSeek)
        try models.useDefault(.deepSeek)
        let workspace = Workspace(clock: { clock }, calendar: calendar, store: store, reminders: reminders, models: models)

        workspace.openTaskDetail()
        workspace.closeTaskDetail()
        precondition(workspace.taskDetail == nil && workspace.tasks.isEmpty)
        workspace.openTaskDetail()
        workspace.addTaskDetailTag("暂存")
        workspace.importAttachmentDrafts([try WorkspaceAttachmentDraft(source: attachment)], into: workspace.taskDetail!.id)
        workspace.closeTaskDetail()
        precondition(workspace.taskTitleIsMissing && workspace.taskDetail?.taskID == nil && workspace.tasks.isEmpty)
        workspace.discardTaskDetailEdits()

        workspace.openTaskDetail()
        let detailID = workspace.taskDetail!.id
        workspace.setTaskDetailComposing(true, detailID: detailID)
        workspace.updateTaskDetail { $0.notes = "确认的备注" }
        try await Task.sleep(for: .milliseconds(760))
        precondition(workspace.tasks.isEmpty && workspace.taskDetail?.id == detailID)
        workspace.updateTaskDetail { $0.title = "手填标题 " }
        workspace.setTaskDetailComposing(false, detailID: detailID)
        precondition(workspace.taskDetailSaveState == .pending && workspace.tasks.isEmpty)
        let voice = Task { try await workspace.createTaskFromVoice("测试详情自动保存迟到返回，明天下午三点提醒", detailID: detailID) }
        for _ in 0..<100 {
            if WorkspaceModelProtocol.heldDetailResponse.withLock({ $0 != nil }) { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        let response = WorkspaceModelProtocol.heldDetailResponse.withLock {
            let reply = $0
            $0 = nil
            return reply
        }
        precondition(response != nil)
        precondition(workspace.taskDetail?.taskID == nil)
        try await Task.sleep(for: .milliseconds(760))
        let first = try store.load().snapshot.tasks
        precondition(first.count == 1 && first[0].title == "手填标题" && first[0].notes == "确认的备注")
        let id = first[0].id
        precondition(workspace.taskDetail?.id == detailID && workspace.taskDetail?.taskID == id)
        precondition(workspace.taskDetailSaveState == .saved && workspace.taskDetail?.fields.title == "手填标题 ")
        precondition(!workspace.taskDetailHasEdits)

        workspace.updateTaskDetail { $0.notes = "录音期间编辑备注" }
        workspace.flushTaskDetailForBackground()
        let beforeVoice = try store.load().snapshot.tasks
        precondition(beforeVoice.count == 1 && beforeVoice[0].id == id && beforeVoice[0].notes == "录音期间编辑备注")
        response?()
        try await voice.value
        let afterVoice = try store.load().snapshot.tasks
        precondition(afterVoice.count == 1 && afterVoice[0].id == id && workspace.taskDetail?.id == detailID)
        precondition(afterVoice[0].title == "手填标题" && afterVoice[0].notes == "录音期间编辑备注")
        precondition(afterVoice[0].reminderAt != nil && workspace.taskDetail?.createdFromVoice == true)
        await reminders.finishPendingUpdates()
        let addCount = notification.additions
        workspace.flushTaskDetailForBackground()
        workspace.refreshReminders()
        await reminders.finishPendingUpdates()
        precondition(notification.requests.count == 1 && notification.additions == addCount && addCount == 1)

        workspace.updateTaskDetail { $0.notes = "待放弃备注" }
        workspace.setTaskDetailConfirmationPending(true, detailID: detailID)
        workspace.flushTaskDetailForBackground()
        try await Task.sleep(for: .milliseconds(760))
        let whileDiscardPending = try store.load().snapshot.tasks
        precondition(whileDiscardPending[0].notes == "录音期间编辑备注")
        workspace.discardTaskDetailEdits()
        workspace.openTaskDetail(id)
        precondition(workspace.taskDetail?.fields.notes == "录音期间编辑备注")
        workspace.updateTaskDetail { $0.notes = "立即离开前已写入" }
        workspace.closeTaskDetail()
        let afterReturn = try store.load().snapshot.tasks
        precondition(afterReturn[0].id == id && afterReturn[0].notes == "立即离开前已写入")

        workspace.openTaskDetail(id)
        let beforeAttachment = workspace.taskDetail!.id
        workspace.updateTaskDetail { $0.notes = "取消删除后继续保存" }
        workspace.setTaskDetailConfirmationPending(true, detailID: beforeAttachment)
        try await Task.sleep(for: .milliseconds(760))
        let duringDeleteConfirmation = try store.load().snapshot.tasks
        precondition(duringDeleteConfirmation[0].notes == "立即离开前已写入")
        workspace.setTaskDetailConfirmationPending(false, detailID: beforeAttachment)
        try await Task.sleep(for: .milliseconds(760))
        let afterCancelDelete = try store.load().snapshot.tasks
        precondition(afterCancelDelete[0].notes == "取消删除后继续保存")
        workspace.setTaskDetailImporting(true, detailID: beforeAttachment)
        workspace.closeTaskDetail()
        precondition(workspace.taskDetail?.id == beforeAttachment)
        workspace.importAttachmentDrafts([try WorkspaceAttachmentDraft(source: attachment)], into: beforeAttachment)
        workspace.setTaskDetailImporting(false, detailID: beforeAttachment)
        let importedID = workspace.detailAttachments[0].id
        try files.moveItem(at: store.directory, to: heldStore)
        try Data().write(to: store.directory)
        try await Task.sleep(for: .milliseconds(760))
        precondition(workspace.taskDetailSaveState == .failed && workspace.detailAttachments.map(\.id) == [importedID])
        try files.removeItem(at: store.directory)
        try files.moveItem(at: heldStore, to: store.directory)
        precondition(workspace.saveCurrentTaskDetail())
        let afterAttachment = try store.load().snapshot
        precondition(afterAttachment.tasks.count == 1 && afterAttachment.tasks[0].id == id)
        precondition(afterAttachment.tasks[0].attachmentIds == [importedID])
        let preview = try workspace.previewDetailAttachment(importedID)
        defer { preview.removeStagedCopy() }
        let data = try Data(contentsOf: preview.selection.url)
        precondition(data == Data("attachment fixture".utf8))

        let another = Workspace(clock: { clock }, calendar: calendar, store: store)
        another.openTaskDetail()
        another.updateTaskDetail { $0.title = "另一任务" }
        another.closeTaskDetail()
        workspace.updateTaskDetail { $0.notes = "保留其他任务" }
        try await Task.sleep(for: .milliseconds(760))
        let afterOtherTask = try store.load().snapshot.tasks
        precondition(afterOtherTask.count == 2 && afterOtherTask.contains { $0.title == "另一任务" })
        precondition(afterOtherTask.first { $0.id == id }?.notes == "保留其他任务")

        another.reloadTasks()
        another.openTaskDetail(id)
        another.updateTaskDetail { $0.notes = "外部覆盖目标" }
        another.closeTaskDetail()
        workspace.updateTaskDetail { $0.notes = "本地未写修改" }
        try await Task.sleep(for: .milliseconds(760))
        let afterConflict = try store.load().snapshot.tasks
        precondition(workspace.taskDetailNeedsReload && workspace.taskDetailSaveState == .failed)
        precondition(workspace.taskDetail?.fields.notes == "本地未写修改" && !workspace.saveCurrentTaskDetail())
        precondition(afterConflict.first { $0.id == id }?.notes == "外部覆盖目标")
        print("通过：详情停顿保存、输入法暂停、即刻离开、后台、同任务语音、提醒幂等、附件失败保留与并发")
    }

    @MainActor
    private static func checkImmediateReminderSave(from start: Date, calendar: Calendar) async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "reminder-save-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        var clock = start.addingTimeInterval(9 * 3600 + 9 * 60 + 45)
        let target = calendar.dateInterval(of: .minute, for: clock.addingTimeInterval(60))!.start
        let later = target.addingTimeInterval(600)
        let store = TaskFileStore(directory: root)
        let system = ReminderTestNotifications()
        let reminders = TaskReminders(notifications: system, clock: { clock })
        let workspace = Workspace(clock: { clock }, calendar: calendar, store: store, reminders: reminders)

        workspace.openTaskDetail()
        workspace.addTaskDetailTag("准备")
        workspace.saveTaskDetailReminder(target)
        precondition(workspace.taskTitleIsMissing && workspace.taskDetail?.fields.reminderAt == target)
        precondition(system.authorizationRequests == 0 && workspace.tasks.isEmpty)
        workspace.updateTaskDetail { $0.title = String(repeating: "长", count: 21) }
        precondition(!workspace.saveCurrentTaskDetail() && workspace.taskTitleIsTooLong)
        workspace.closeTaskDetail()
        precondition(workspace.taskDetail != nil)
        workspace.discardTaskDetailEdits()
        precondition(workspace.taskDetail == nil && workspace.tasks.isEmpty)

        workspace.openTaskDetail()
        workspace.updateTaskDetail {
            $0.title = "提醒测试"
            $0.notes = "保留备注"
            $0.deadline = target
        }
        workspace.addTaskDetailTag("准备")
        let detailID = workspace.taskDetail?.id
        workspace.saveTaskDetailReminder(target)
        let first = try store.load().snapshot.tasks[0]
        precondition(workspace.taskDetail?.id == detailID && workspace.taskDetail?.taskID == first.id)
        precondition(first.reminderAt == target && first.notes == "保留备注" && first.tagIds?.count == 1)
        precondition(workspace.taskDetailReminderDelivery == .checking)
        await reminders.finishPendingUpdates()
        precondition(workspace.taskDetailReminderDelivery == .permissionRequired)
        precondition(system.authorizationRequests == 1 && system.requests.isEmpty)

        system.status = .authorized
        workspace.refreshReminders()
        await reminders.finishPendingUpdates()
        precondition(workspace.taskDetailReminderDelivery == .scheduled && reminders.notice == nil)
        precondition(system.requests.count == 1)
        workspace.updateTaskDetail { $0.notes = "再次编辑" }
        precondition(workspace.taskDetailReminderDelivery == nil)
        precondition(workspace.saveCurrentTaskDetail())
        precondition(workspace.taskDetail?.taskID == first.id)
        await reminders.finishPendingUpdates()

        system.ignoresAdd = true
        workspace.saveTaskDetailReminder(later)
        await reminders.finishPendingUpdates()
        precondition(workspace.taskDetailReminderDelivery == .unverified) // Same ID, stale time.
        system.ignoresAdd = false
        workspace.retryTaskDetailReminder()
        await reminders.finishPendingUpdates()
        precondition(workspace.taskDetailReminderDelivery == .scheduled && system.requests.count == 1)

        clock = later.addingTimeInterval(1)
        precondition(workspace.taskDetailReminderDelivery == .expired && reminders.notice == nil)
        clock = target.addingTimeInterval(-20)

        system.ignoresRemove = true
        workspace.saveTaskDetailReminder(nil)
        await reminders.finishPendingUpdates()
        precondition(workspace.taskDetailReminderDelivery == .unverified && workspace.taskDetail?.taskID == first.id)
        system.ignoresRemove = false
        workspace.refreshReminders()
        await reminders.finishPendingUpdates()
        precondition(workspace.taskDetailReminderDelivery == .cleared && system.requests.isEmpty)
        workspace.closeTaskDetail()
        let afterClear = try store.load().snapshot.tasks
        precondition(afterClear.map(\.id) == [first.id] && afterClear[0].reminderAt == nil)

        workspace.openTaskDetail(first.id)
        workspace.updateTaskDetail { $0.reminderAt = target }
        clock = target.addingTimeInterval(20)
        workspace.closeTaskDetail()
        precondition(workspace.taskReminderIsPast && workspace.taskDetail?.taskID == first.id)
        workspace.discardTaskDetailEdits()
        precondition(workspace.taskDetail == nil && workspace.tasks.first?.id == first.id)

        workspace.openTaskDetail(first.id)
        let other = Workspace(clock: { clock }, calendar: calendar, store: store)
        other.openTaskDetail(first.id)
        other.updateTaskDetail { $0.notes = "另一窗口" }
        other.closeTaskDetail()
        workspace.saveTaskDetailReminder(later)
        precondition(workspace.taskDetailNeedsReload && workspace.taskDetail?.fields.reminderAt == later)
        let concurrent = try store.load().snapshot.tasks
        precondition(concurrent[0].notes == "另一窗口" && concurrent[0].reminderAt == nil)
        precondition(system.requests.isEmpty)

        let failedStore = root.appending(path: "temporarily-unwritable")
        let blocked = Workspace(clock: { clock }, calendar: calendar, store: TaskFileStore(directory: failedStore), reminders: reminders)
        blocked.openTaskDetail()
        blocked.updateTaskDetail { $0.title = "磁盘重试" }
        try Data().write(to: failedStore)
        blocked.saveTaskDetailReminder(later)
        precondition(blocked.taskDetail?.taskID == nil && blocked.taskDetailSaveError != nil &&
                     blocked.taskDetail?.fields.reminderAt == later)
        precondition(system.requests.isEmpty)
        try FileManager.default.removeItem(at: failedStore)
        precondition(blocked.saveCurrentTaskDetail())
        await reminders.finishPendingUpdates()
        precondition(blocked.taskDetailReminderDelivery == .scheduled && blocked.tasks.count == 1)
        print("通过：提醒即时保存、按任务读回、权限恢复、旧通知校验、清除失败恢复、过期放弃、无重复及并发保护")
    }

    @MainActor
    private static func checkLegacyRecommendations(from start: Date, calendar: Calendar) throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "workspace-examples-\(UUID())", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = TaskFileStore(directory: root)
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: start)!
        let generated = WorkspaceTask(title: "合同发给法务审核", deadline: tomorrow, tagIDs: ["demo:work"])
            .record(previous: nil, timeZone: calendar.timeZone, now: start)
        var edited = generated
        edited.id = UUID()
        edited.notes = "真实会议前发给法务。"
        edited.updatedAt = start.addingTimeInterval(60)
        let real = TaskRecord(title: generated.title, dueOn: generated.dueOn, createdAt: start, updatedAt: start)
        var snapshot = TaskSnapshot()
        snapshot.tasks = [generated, edited, real]
        snapshot.tags = [TaskTag(id: "demo:work", name: "工作", color: .blue)]
        let saved = try store.save(snapshot)

        let workspace = Workspace(clock: { start }, calendar: calendar, store: store)
        precondition(Set(workspace.tasks.map(\.id)) == Set([generated.id, edited.id, real.id]))
        precondition(Set(workspace.recommendations.map(\.id)) == Set([edited.id, real.id]))
        var readerCalendar = calendar
        readerCalendar.timeZone = .gmt
        var oldCalendar = calendar
        oldCalendar.timeZone = TimeZone(secondsFromGMT: 14 * 3_600)!
        let boundary = TaskDay(start, timeZone: .gmt).date(in: .gmt)!
        let historicalDay = TaskDay(boundary, timeZone: oldCalendar.timeZone)
        let readerDay = TaskDay(boundary, timeZone: readerCalendar.timeZone)
        precondition(historicalDay != readerDay)
        let oldTomorrow = historicalDay.addingDays(1)!
        let legacyFromOtherZone = WorkspaceTask(title: generated.title, deadline: oldTomorrow.date(in: oldCalendar.timeZone),
                                                tagIDs: ["demo:work"])
            .record(previous: nil, timeZone: oldCalendar.timeZone, now: boundary)
        let genuineFromOtherZone = TaskRecord(title: generated.title, dueOn: oldTomorrow, createdAt: boundary, updatedAt: boundary)
        let readerClock = oldTomorrow.addingDays(-1)!.date(in: readerCalendar.timeZone)!
        let crossZoneStore = TaskFileStore(directory: root.appending(path: "cross-zone"))
        _ = try crossZoneStore.save(TaskSnapshot(tasks: [legacyFromOtherZone, genuineFromOtherZone], tags: snapshot.tags))
        let crossZone = Workspace(clock: { readerClock }, calendar: readerCalendar, store: crossZoneStore)
        precondition(crossZone.tasks.count == 2 && crossZone.recommendations.map(\.id) == [genuineFromOtherZone.id])
        workspace.acceptRecommendation(real.id)
        precondition(workspace.openTasks.contains { $0.id == real.id })
        workspace.undoRecommendation()
        let loaded = try store.load().snapshot
        precondition(loaded.tasks.first(where: { $0.id == generated.id }) == saved.tasks.first)
        precondition(loaded.tasks.first(where: { $0.id == edited.id }) == saved.tasks[1])
        print("通过：空任务库、真实候选推荐、未修改的旧示例排除及数据保留")
    }

    @MainActor
    private static func checkManualTaskDetails(from start: Date, calendar: Calendar) {
        let workspace = Workspace(clock: { start }, calendar: calendar)
        let budget = workspace.tasks.first!
        let review = workspace.tasks[1]
        let initialCount = workspace.tasks.count

        workspace.openTaskDetail()
        workspace.closeTaskDetail()
        precondition(workspace.taskDetail == nil && workspace.tasks.count == initialCount)

        workspace.send("总结今天")
        let messages = workspace.messages.map(\.id)
        workspace.composer = "未发送"
        workspace.openTaskDetail(budget.id)
        workspace.updateTaskDetail { $0.title = " " }
        workspace.openTaskDetail(review.id)
        precondition(workspace.taskTitleIsMissing && workspace.taskDetail?.taskID == budget.id)
        precondition(workspace.tasks.first?.title == budget.title)

        workspace.updateTaskDetail {
            $0.title = " 核对预算 "
            $0.notes = "检查新增开支"
        }
        workspace.addTaskDetailTag("法务", color: .purple)
        workspace.addTaskDetailTag(" 法务 ", color: .red)
        let tag = workspace.detailTags.last!
        precondition(workspace.detailTags.filter { $0.name == tag.name }.count == 1)
        precondition(workspace.tags.contains(tag) == false)
        workspace.pane = .assistant
        workspace.pane = .tasks
        precondition(workspace.taskDetail?.fields.notes == "检查新增开支" && workspace.tasks.first?.notes == "")
        workspace.toggleComplete(budget.id)
        workspace.openTaskDetail(review.id)
        precondition(workspace.taskDetail?.taskID == review.id)

        let updated = workspace.tasks.first!
        precondition(updated.title == "核对预算" && updated.notes == "检查新增开支")
        precondition(updated.completedAt != nil && updated.version == budget.version + 2)
        precondition(workspace.tags.contains(tag) && updated.tagIDs.contains(tag.id))
        workspace.closeTaskDetail()
        precondition(workspace.tasks[1].version == review.version)
        precondition(workspace.messages.map(\.id) == messages && workspace.composer == "未发送")
        precondition(workspace.conversationTask == nil)

        workspace.scope = .all
        workspace.tagFilterID = tag.id
        workspace.toggleComplete(budget.id)
        precondition(workspace.openTasks.map(\.id) == [budget.id])
        workspace.openTaskDetail()
        workspace.updateTaskDetail { $0.title = "核对附件" }
        workspace.closeTaskDetail()
        precondition(workspace.tasks.count == initialCount + 1)
        precondition(workspace.openTasks.first?.tagIDs == [tag.id])

        workspace.openTaskDetail(budget.id)
        workspace.updateTaskDetail { $0.notes = "已核对" }
        workspace.closeTaskDetail(bringingToAssistant: true)
        precondition(workspace.conversationTask?.id == budget.id && workspace.conversationTask?.notes == "已核对")
        precondition(workspace.pane == .assistant && workspace.taskDetail == nil && workspace.composer == "未发送")
    }

    @MainActor
    private static func checkCompletedHistory(from start: Date, calendar: Calendar) {
        var now = start
        let workspace = Workspace(clock: { now }, calendar: calendar)
        precondition(workspace.completedHistory.isEmpty)
        let baseline = workspace.completedToday[0]

        now = calendar.date(byAdding: .hour, value: 2, to: start)!
        let budget = workspace.tasks.first { $0.title == "核对项目预算" }!
        workspace.toggleComplete(budget.id)
        precondition(workspace.completedHistory.isEmpty)

        let nextDay = calendar.date(byAdding: .day, value: 1, to: start)!
        now = nextDay
        let coffee = workspace.tasks.first { $0.title == "买咖啡豆" }!
        workspace.toggleComplete(coffee.id)
        precondition(workspace.completedHistory.map(\.day) == [start])
        precondition(workspace.completedHistory[0].tasks.map(\.id) == [budget.id, baseline.id])
        precondition(workspace.completedToday.map(\.id) == [coffee.id])

        now = calendar.date(byAdding: .day, value: 2, to: start)!
        precondition(workspace.completedHistory.map(\.day) == [nextDay, start])
        workspace.toggleComplete(budget.id)
        precondition(workspace.completedHistory[1].tasks.map(\.id) == [baseline.id])
    }

    private static func checkSaveRetry() throws {
        enum TestFailure: Error { case unavailable }
        var proposals = TaskConversationDrafts()
        let draft = TaskConversationDraft(intent: .add, title: "待办", deadline: nil)
        proposals.insert(draft)
        do {
            try proposals.confirm(draft.id, version: draft.version, taskVersion: { _ in nil }) { _ in
                throw TestFailure.unavailable
            }
            preconditionFailure("保存错误应由确认方收到")
        } catch TestFailure.unavailable {
            precondition(proposals.proposals[draft.id] != nil)
        }

        try proposals.confirm(draft.id, version: draft.version, taskVersion: { _ in nil }) { saved in
            precondition(saved.id == draft.id)
        }
        precondition(proposals.proposals[draft.id] == nil)
    }
}

@MainActor
private final class ReminderTestNotifications: TaskNotificationScheduling {
    var status: UNAuthorizationStatus = .notDetermined
    var requests: [String: UNNotificationRequest] = [:]
    var authorizationRequests = 0
    var additions = 0
    var ignoresRemove = false
    var ignoresAdd = false

    func authorizationStatus() async -> UNAuthorizationStatus { status }
    func requestAuthorization() async throws {
        authorizationRequests += 1
        status = .denied
    }
    func pendingRequests() async -> [UNNotificationRequest] { Array(requests.values) }
    func remove(ids: [String]) {
        if !ignoresRemove { for id in ids { requests.removeValue(forKey: id) } }
    }
    func add(_ request: UNNotificationRequest) async throws {
        additions += 1
        if !ignoresAdd { requests[request.identifier] = request }
    }
}

private final class WorkspaceModelKeys: TaskModelKeyStore {
    private var keys: [CloudTaskModelProvider: String] = [:]

    func configuredProviders() throws -> Set<CloudTaskModelProvider> { Set(keys.keys) }
    func key(for provider: CloudTaskModelProvider) throws -> String {
        guard let key = keys[provider] else { throw CloudTaskModelError.keyMissing }
        return key
    }
    func save(_ entered: String, for provider: CloudTaskModelProvider) throws { keys[provider] = entered }
    func removeKey(for provider: CloudTaskModelProvider) throws { keys.removeValue(forKey: provider) }
}

private final class WorkspaceModelProtocol: URLProtocol, @unchecked Sendable {
    static let longVoiceTitle = "联系项目供应商确认下个月第一批测试物料的预计交付日期表"
    static let requests = OSAllocatedUnfairLock(initialState: [String]())
    static let heldTodayResponse = OSAllocatedUnfairLock<(@Sendable () -> Void)?>(initialState: nil)
    static let heldDetailResponse = OSAllocatedUnfairLock<(@Sendable () -> Void)?>(initialState: nil)

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        do {
            let data = try bodyData()
            let requestBody = try JSONSerialization.jsonObject(with: data) as! [String: Any]
            precondition(request.url?.host == "api.deepseek.com"
                         && ["deepseek-flash", "deepseek-v4-pro"].contains(requestBody["model"] as? String ?? ""))
            let messages = requestBody["messages"] as! [[String: String]]
            // Replicate the provider rejecting JSON mode if neither message mentions json.
            guard (requestBody["response_format"] as? [String: String])?["type"] == "json_object",
                  messages.contains(where: { $0["content"]?.localizedCaseInsensitiveContains("json") == true }) else {
                respond(status: 400, data: Data())
                return
            }
            let prompt = messages.last!["content"]!
            if let context = try? JSONSerialization.jsonObject(with: Data(prompt.utf8)) as? [String: Any],
               let taskTitle = context["taskTitle"] as? String {
                precondition(taskTitle == "核对项目预算" && context["notes"] as? String == "以原批复为准")
                precondition(!prompt.contains("另一项任务才有的资料") && !prompt.contains("主会话的草稿"))
                let history = context["history"] as! [[String: Any]]
                let payload: String
                switch history.last?["text"] as? String {
                case "测试这个任务怎么推进？":
                    payload = #"{"kind":"question","text":"手里已有核对过的样表吗？","choices":["有已核对的样表","还没有样表"]}"#
                case "有已核对的样表":
                    payload = #"{"kind":"advice","text":"先用已核对的样表作对照。","suggestedNote":"用样表核对本期差异。"}"#
                default:
                    throw CloudTaskModelError.invalidResponse
                }
                let completion = ["choices": [["finish_reason": "stop", "message": ["content": payload]]]]
                respond(status: 200, data: try JSONSerialization.data(withJSONObject: completion))
                return
            }
            let text: String
            let comparablePrompt: String
            if let source = prompt.components(separatedBy: "\n用户消息：").last, source != prompt {
                text = try JSONDecoder().decode(String.self, from: Data(source.utf8))
                comparablePrompt = prompt
            } else {
                let dialogue = prompt.split(separator: "：", maxSplits: 1).last!
                let jsonIndex = dialogue.firstIndex(of: "[")!
                let turns = try JSONDecoder().decode([[String: String]].self, from: Data(dialogue[jsonIndex...].utf8))
                text = turns.last!["text"]!
                let orderedTurns = try JSONSerialization.data(withJSONObject: turns, options: [.sortedKeys])
                comparablePrompt = String(prompt.prefix(prompt.count - dialogue[jsonIndex...].count))
                    + String(decoding: orderedTurns, as: UTF8.self)
            }
            let previousCount = Self.requests.withLock {
                let count = $0.count(where: { $0.contains(text) })
                $0.append(comparablePrompt)
                return count
            }
            if text == "本周六去买露营用品", previousCount == 0 {
                respond(status: 503, data: Data())
                return
            }
            if text == "测试 Today 直录", previousCount == 0 {
                respond(status: 503, data: Data())
                return
            }
            let payload: String
            switch text {
            case "测试只读答复":
                payload = #"{"kind":"reply","reply":"这是只读答复。"}"#
            case "本周六去买露营用品":
                payload = #"{"kind":"draft","draft":{"title":"买露营用品","plannedOn":"2026-11-28","unclear":false}}"#
            case "帮我准备测试审核":
                payload = #"{"kind":"question","question":"已有样本吗？","quickReplies":["已有样本","还没有样本"]}"#
            case "已有样本":
                payload = #"{"kind":"advice","nextStep":"先核对样本。","checks":["用测试表记录差异。"],"draft":{"title":"准备测试审核","noteFacts":["已有样本"],"unclear":false}}"#
            case "明天下午三点提醒我拿测试样品，加上重要标签":
                payload = #"{"kind":"draft","draft":{"title":"拿测试样品","reminder":"2026-11-26 15:00","reminderEvidence":"下午三点","tagNames":["重要"],"unclear":false}}"#
            case "明天下午三点提醒我联系供应商，确认交付日期，加上重要标签":
                payload = #"{"title":"联系供应商","reminder":"2026-11-26 15:00","reminderEvidence":"下午三点","noteFacts":["确认交付日期"],"tagNames":["重要"],"unclear":false}"#
            case "测试详情自动保存迟到返回，明天下午三点提醒":
                payload = #"{"title":"不得覆盖手填标题","reminder":"2026-11-26 15:00","reminderEvidence":"下午三点","noteFacts":["不得覆盖手填备注"],"unclear":false}"#
            case "还没想好":
                payload = #"{"title":"","unclear":true}"#
            case "测试超长语音标题":
                payload = #"{"title":"\#(Self.longVoiceTitle)","deadline":"2026-11-27","plannedOn":"2026-11-26","unclear":false}"#
            case "测试 Today 直录", "测试 Today 迟到返回":
                payload = #"{"title":"录入测试事项","unclear":false}"#
            default:
                throw CloudTaskModelError.invalidResponse
            }
            let completion = ["choices": [["finish_reason": "stop", "message": ["content": payload]]]]
            let response = try JSONSerialization.data(withJSONObject: completion)
            if text == "测试 Today 迟到返回" {
                Self.heldTodayResponse.withLock { $0 = { self.respond(status: 200, data: response) } }
            } else if text.contains("测试详情自动保存迟到返回") {
                Self.heldDetailResponse.withLock { $0 = { self.respond(status: 200, data: response) } }
            } else {
                respond(status: 200, data: response)
            }
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    private func bodyData() throws -> Data {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { throw CloudTaskModelError.invalidResponse }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 1024)
        while stream.hasBytesAvailable {
            let size = stream.read(&buffer, maxLength: buffer.count)
            if size == 0 { break }
            guard size > 0 else { throw CloudTaskModelError.invalidResponse }
            data.append(contentsOf: buffer.prefix(size))
        }
        return data
    }

    private func respond(status: Int, data: Data) {
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil,
                                       headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
}
