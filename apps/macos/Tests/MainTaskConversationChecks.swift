import Foundation
import os
import SwiftUI

@main
struct MainTaskConversationChecks {
    @MainActor
    static func main() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "mac-assistant-checks-\(UUID())")
        let defaultsName = "mac-assistant-checks-\(UUID())"
        let defaults = UserDefaults(suiteName: defaultsName)!
        defer {
            try? FileManager.default.removeItem(at: folder)
            defaults.removePersistentDomain(forName: defaultsName)
        }
        let store = TaskFileStore(directory: folder)
        let seed = TaskRecord(title: "不应发给模型的本机任务", plannedOn: TaskDay(.now))
        try store.save(TaskSnapshot(tasks: [seed]))
        let memoryStore = UserMemoryStore(directory: folder)
        let memory = UserMemoryAgent(store: memoryStore, model: .init(isAvailable: { false }, propose: { _ in [] }))
        let workspace = TaskWorkspace(store: store, memory: memory)
        let keys = TestKeys()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [TestModelProtocol.self]
        let models = TaskModelSettings(keyStore: keys, defaults: defaults,
                                       client: CloudTaskModelClient(configuration: configuration))
        try checkSettings(models, keys: keys)

        let assistant = MainTaskConversation(workspace: workspace, models: models)
        try await checkReadOnly(assistant, workspace: workspace, store: store, memory: memoryStore, seed: seed)
        try await checkPlannedDates(assistant, store: store)
        try checkDeadlineConfirmation(workspace: workspace, models: models, store: store)
        try await checkChangedConnection(workspace: workspace, models: models, store: store, keys: keys)
        checkThemes()
        checkSpeechLevel()
    }

    @MainActor
    private static func checkSettings(_ models: TaskModelSettings, keys: TestKeys) throws {
        let original = models.connectionRevision
        try models.saveKey("synthetic-a", for: .deepSeek)
        precondition(models.assistantProvider == nil && models.connectionRevision == original)
        try models.useDefault(.deepSeek)
        let deepSeek = models.connectionRevision
        precondition(deepSeek != original && models.permitsEdits(for: .deepSeek))
        try models.saveKey("synthetic-b", for: .bigModel)
        models.selectModel(.glmFlashX, for: .bigModel)
        precondition(models.connectionRevision == deepSeek && models.selectedModel(for: .bigModel) == .glmFlashX)

        keys.failSave = true
        do {
            try models.saveKeyAndUse("synthetic-rejected", for: .bigModel)
            preconditionFailure("Expected simulated write failure")
        } catch CloudTaskModelError.keyStorage {}
        let savedKey = try keys.key(for: .bigModel)
        precondition(savedKey == "synthetic-b")
        precondition(models.assistantProvider == .deepSeek && models.connectionRevision == deepSeek)
        keys.failSave = false

        try models.saveKeyAndUse("synthetic-active", for: .bigModel)
        let bigModel = models.connectionRevision
        precondition(bigModel != deepSeek && models.assistantProvider == .bigModel && models.permitsEdits(for: .bigModel))
        models.selectModel(.glmFlashX, for: .bigModel)
        precondition(models.connectionRevision == bigModel)
        try models.removeKey(for: .bigModel)
        precondition(models.connectionRevision != bigModel && models.assistantProvider == nil)
        try models.useDefault(.deepSeek)
        print("通过：只保存、显式默认、保存并使用、写入失败和移除密钥")
    }

    @MainActor
    private static func checkReadOnly(_ assistant: MainTaskConversation, workspace: TaskWorkspace, store: TaskFileStore,
                                      memory: UserMemoryStore, seed: TaskRecord) async throws {
        let before = try store.load().snapshot
        precondition(assistant.send("什么是安排日期？"))
        assistant.reply = "尚未发送的下一条"
        await until { !assistant.pending }
        precondition(assistant.messages.last?.text == "安排日期是计划做这件事的日期。")
        precondition(assistant.reply == "尚未发送的下一条")
        assistant.openDraft(for: assistant.actionID, directly: true)
        precondition(!assistant.showsDraft && assistant.draft == nil && !assistant.canViewDraft)
        precondition(assistant.reviewSummary == nil && assistant.latestSavedReceiptID == nil)

        precondition(assistant.send("把这段回复改成英文"))
        await until { !assistant.pending }
        precondition(assistant.messages.last?.text == "A planned date is when you intend to do the task.")
        precondition(assistant.deadlineReview == nil && assistant.deadlineChoices.isEmpty && assistant.draft == nil)

        let requestsBeforeSummary = TestModelProtocol.requests.count
        assistant.summarizeToday()
        precondition(assistant.messages.last?.text == "今天已完成 0 项，还有 1 项待办。")
        let afterFirstSummary = try store.load().snapshot
        let interactions = try memory.interactions()
        precondition(afterFirstSummary.snapshotId == before.snapshotId && interactions.isEmpty)
        workspace.setCompleted(seed, completed: true)
        let afterCompletion = try store.load().snapshot
        assistant.summarizeToday()
        precondition(assistant.messages.last?.text == "今天已完成 1 项，还有 0 项待办。")
        let afterSecondSummary = try store.load().snapshot
        precondition(afterSecondSummary.snapshotId == afterCompletion.snapshotId)
        precondition(TestModelProtocol.requests.count == requestsBeforeSummary)
        let cloudText = TestModelProtocol.requests.last!.text
        precondition(!cloudText.contains(seed.title) && !cloudText.contains(assistant.reply))
        print("通过：通用问答和本机总结只读，待发送输入保留，任务库不进入请求")
    }

    @MainActor
    private static func checkPlannedDates(_ assistant: MainTaskConversation, store: TaskFileStore) async throws {
        let utc = ISO8601DateFormatter().date(from: "2026-11-21T07:30:00Z")!
        let intake = TaskIntake(now: utc, timeZone: TimeZone(identifier: "America/Los_Angeles")!)
        let plannedPrompt = "本周六去买露营用品"
        let before = try store.load().snapshot
        precondition(assistant.send(plannedPrompt, intake: intake))
        await until { !assistant.pending }
        let request = TestModelProtocol.requests.last!
        precondition(request.text.hasPrefix("日期参考（从今天开始）：2026-11-20"))
        precondition(request.text.contains("2026-11-21") && !request.text.contains("总结一下"))
        let draft = assistant.draft!
        precondition(assistant.showsDraft && draft.record.title == "去买露营用品")
        precondition(draft.record.plannedOn?.iso8601 == "2026-11-21" && draft.record.dueOn == nil && draft.record.reminderAt == nil)
        let unconfirmed = try store.load().snapshot
        precondition(unconfirmed.snapshotId == before.snapshotId)

        draft.record.plannedOn = TaskDay(iso8601: "2026-11-23")
        assistant.returnToConversation()
        precondition(assistant.reviewSummary?.title == draft.record.title)
        precondition(assistant.reviewSummary?.plannedOn?.iso8601 == "2026-11-23")
        precondition(assistant.reviewSummary?.dueOn == nil && assistant.reviewSummary?.reminderAt == nil)
        precondition(assistant.latestSavedReceiptID == nil)
        assistant.openDraft(for: assistant.actionID)
        precondition(assistant.draft === draft && draft.record.plannedOn?.iso8601 == "2026-11-23")
        let oldAction = assistant.actionID
        assistant.reply = "保存后继续输入"
        precondition(assistant.confirm(draft) && !assistant.confirm(draft))
        precondition(assistant.messages.contains { $0.text == plannedPrompt })
        precondition(assistant.messages.last?.text == "已保存「去买露营用品」。" && assistant.reply == "保存后继续输入")
        precondition(assistant.latestSavedReceiptID == assistant.messages.last?.id && assistant.reviewSummary == nil)
        assistant.openDraft(for: oldAction, directly: true)
        precondition(assistant.canStartFromToday && assistant.draft == nil && assistant.quickReplies.isEmpty)
        let persisted = try store.load().snapshot
        let stored = persisted.tasks.first { $0.id == draft.record.id }
        precondition(stored?.plannedOn?.iso8601 == "2026-11-23" && stored?.dueOn == nil && stored?.reminderAt == nil)
        precondition(stored?.isInToday(TaskDay(iso8601: "2026-11-22")!) == false)
        precondition(stored?.isInToday(TaskDay(iso8601: "2026-11-23")!) == true)

        precondition(assistant.send("记录另一项无日期任务", intake: intake))
        await until { assistant.showsDraft }
        let another = assistant.draft!
        precondition(another.record.title == "整理备用电池" && another.record.plannedOn?.iso8601 == "2026-11-20")
        let newRequest = TestModelProtocol.requests.last!
        precondition(!newRequest.text.contains("露营用品") && !newRequest.text.contains("已保存"))
        another.record.plannedOn = nil
        precondition(assistant.confirm(another))
        let cleared = try store.load().snapshot.tasks.first { $0.id == another.record.id }
        precondition(cleared != nil && cleared?.plannedOn == nil)
        print("通过：按请求时区解析，安排日期与截止、提醒独立，未确认不写盘，修改和清除可读回")
    }

    @MainActor
    private static func checkDeadlineConfirmation(workspace: TaskWorkspace, models: TaskModelSettings, store: TaskFileStore) throws {
        let originalPlan = TaskDay(iso8601: "2026-11-24")!
        let firstDeadline = TaskDay(iso8601: "2026-11-22")!
        let secondDeadline = TaskDay(iso8601: "2026-11-25")!
        let first = TaskRecord(title: "核对项目预算", notes: "北区", dueOn: firstDeadline, plannedOn: originalPlan)
        let second = TaskRecord(title: first.title, notes: "南区", dueOn: secondDeadline)
        let third = TaskRecord(title: "寄出备忘录")
        var before = try store.load().snapshot
        before.tasks.append(contentsOf: [first, second, third])
        try store.save(before)
        workspace.reload()
        let calendarTime = ISO8601DateFormatter().date(from: "2026-11-20T11:00:00Z")!
        let intake = TaskIntake(now: calendarTime, timeZone: TimeZone(identifier: "Asia/Shanghai")!)
        let assistant = MainTaskConversation(workspace: workspace, models: models)
        let networkCalls = TestModelProtocol.requests.count

        precondition(assistant.send("把「核对项目预算」的截止日改到后天", intake: intake))
        precondition(assistant.deadlineChoices.map(\.id) == [first.id, second.id] && !assistant.showsDeadlineReview)
        precondition(assistant.draft == nil && workspace.taskRecord(first.id)?.dueOn == firstDeadline)
        let oldAction = assistant.actionID
        assistant.chooseDeadlineTask(first.id, for: oldAction)
        let review = assistant.deadlineReview!
        precondition(assistant.showsDeadlineReview && review.original.id == first.id && review.day == firstDeadline)
        assistant.updateDeadline(TaskDay(iso8601: "2026-11-27")!, for: review.id)
        assistant.returnToConversation()
        assistant.openDeadlineReview(for: assistant.actionID)
        precondition(assistant.deadlineReview?.day.iso8601 == "2026-11-27")
        precondition(assistant.reviewSummary?.dueOn?.iso8601 == "2026-11-27" && assistant.reviewSummary?.plannedOn == nil)

        let twoWorkspaces = TaskWorkspace(store: store)
        twoWorkspaces.beginEditing(twoWorkspaces.taskRecord(first.id)!)
        twoWorkspaces.editor?.record.notes = "另一入口已保存"
        precondition(twoWorkspaces.saveEditor())
        precondition(!assistant.confirmDeadline(review.id) && assistant.issue == .deadlineChanged)
        precondition(assistant.deadlineReview == nil && workspace.taskRecord(first.id)?.dueOn == firstDeadline)
        precondition(assistant.latestSavedReceiptID == nil && assistant.reviewSummary == nil)

        precondition(assistant.send("把「核对项目预算」的截止日改到后天", intake: intake))
        assistant.chooseDeadlineTask(first.id, for: oldAction)
        precondition(assistant.deadlineReview == nil)
        assistant.chooseDeadlineTask(first.id, for: assistant.actionID)
        let currentReview = assistant.deadlineReview!
        assistant.updateDeadline(TaskDay(iso8601: "2026-11-27")!, for: currentReview.id)
        precondition(assistant.confirmDeadline(currentReview.id) && !assistant.confirmDeadline(currentReview.id))
        precondition(assistant.messages.last?.text == "已保存「核对项目预算」。")
        let saved = try store.load().snapshot
        precondition(saved.tasks.count == before.tasks.count)
        let updated = saved.tasks.first { $0.id == first.id }
        precondition(updated?.dueOn?.iso8601 == "2026-11-27" && updated?.plannedOn == originalPlan)
        precondition(updated?.notes == "另一入口已保存" && saved.tasks.first { $0.id == second.id }?.dueOn == secondDeadline)

        precondition(assistant.send("把「寄出备忘录」的截止日期改到", intake: intake))
        precondition(!assistant.showsDeadlineReview && assistant.messages.last?.text.contains("要改到哪天") == true)
        precondition(assistant.send("下个月底左右", intake: intake))
        precondition(!assistant.showsDeadlineReview && assistant.messages.last?.text.contains("要改到哪天") == true)
        precondition(assistant.send("明天", intake: intake))
        precondition(assistant.deadlineReview?.original.id == third.id && assistant.deadlineReview?.day.iso8601 == "2026-11-21")
        precondition(TestModelProtocol.requests.count == networkCalls)
        print("通过：已有任务改截止由本机澄清并确认，同名可选，陈旧版本拒绝写入，安排日期与任务总数不变")
    }

    @MainActor
    private static func checkChangedConnection(workspace: TaskWorkspace, models: TaskModelSettings, store: TaskFileStore,
                                               keys: TestKeys) async throws {
        let assistant = MainTaskConversation(workspace: workspace, models: models)
        let before = try store.load().snapshot
        precondition(assistant.send("待冷却的旧模型回复"))
        assistant.reply = "输入保留"
        await until { TestModelProtocol.requests.last?.text.contains("待冷却的旧模型回复") == true }
        models.selectModel(.deepSeekPro, for: .deepSeek)
        assistant.synchronizeConnection()
        precondition(!assistant.pending && assistant.issue == .configurationChanged && assistant.reply == "输入保留")
        assistant.retry()
        await until { !assistant.pending }
        try await Task.sleep(for: .milliseconds(300))
        precondition(assistant.messages.last?.text == "新模型已经回答。" && assistant.draft == nil)
        precondition(!assistant.messages.contains { $0.text.contains("旧模型草稿") })

        precondition(assistant.send("请帮我梳理发布步骤"))
        await until { !assistant.pending }
        let obsoleteAction = assistant.actionID
        assistant.openDraft(for: obsoleteAction)
        let obsoleteDraft = assistant.draft!
        precondition(obsoleteDraft.record.notes.contains("旧建议先核对下载入口"))
        precondition(!obsoleteDraft.record.notesForContext.contains("旧建议"))

        keys.failSave = true
        do {
            try models.saveKeyAndUse("synthetic-rejected", for: .bigModel)
            preconditionFailure("Expected simulated write failure")
        } catch CloudTaskModelError.keyStorage {}
        keys.failSave = false
        assistant.synchronizeConnection()
        precondition(assistant.draft === obsoleteDraft && assistant.showsDraft && assistant.issue == nil)

        assistant.returnToConversation()
        precondition(assistant.send("把上面的建议留在备注"))
        await until { TestModelProtocol.requests.last?.text.contains("把上面的建议留在备注") == true }
        try models.saveKey("synthetic-replacement", for: .deepSeek)
        precondition(!assistant.confirm(obsoleteDraft))
        assistant.openDraft(for: obsoleteAction, directly: true)
        precondition(assistant.draft == nil && assistant.canRetry)
        assistant.retry()
        await until { !assistant.pending }
        precondition(assistant.showsDraft && !assistant.draft!.record.notes.contains("旧建议"))
        let retry = TestModelProtocol.requests.last!
        precondition(retry.credential == "Bearer synthetic-replacement")
        precondition(!retry.text.contains("旧建议") && retry.text.contains("把上面的建议留在备注"))

        let wrongProviderDraft = assistant.draft!
        try models.saveKeyAndUse("synthetic-new-provider", for: .bigModel)
        precondition(!assistant.confirm(wrongProviderDraft))
        assistant.retry()
        await until { !assistant.pending }
        precondition(TestModelProtocol.requests.last?.model == CloudTaskModel.glmFlashX.rawValue)
        let unchanged = try store.load().snapshot
        precondition(unchanged.snapshotId == before.snapshotId)

        let beforeRemoval = assistant.draft!
        try models.removeKey(for: .bigModel)
        precondition(!assistant.confirm(beforeRemoval) && !assistant.canRetry)
        let manual = MainTaskConversation(workspace: workspace, models: models)
        manual.reply = "保留尚未发送的文字"
        precondition(!manual.send(manual.reply) && manual.reply == "保留尚未发送的文字")
        manual.startManualDraft("离线手动草稿")
        let manualDraft = manual.draft!
        try models.useDefault(.deepSeek)
        manual.synchronizeConnection()
        precondition(manual.draft === manualDraft && manual.confirm(manualDraft))
        print("通过：模型、密钥、供应商换用后废弃迟到结果与旧草稿，重试剔除旧建议，手动草稿可保存")
    }

    @MainActor
    private static func checkThemes() {
        precondition(AppTheme.allCases.count == 6)
        precondition(AppTheme(preference: "unrecognized", systemScheme: .light) == .blue)
        precondition(AppTheme(preference: "purple", systemScheme: .light) == .lightPurple)
        precondition(AppTheme(preference: "purple", systemScheme: .dark) == .darkPurple)
        precondition(AppTheme(preference: AppTheme.darkPurple.rawValue, systemScheme: .light).preferredScheme == .dark)
        precondition(AppTheme(preference: AppTheme.lightPurple.rawValue, systemScheme: .dark).preferredScheme == .light)
        for theme in [AppTheme.blue, .green] {
            precondition(AppTheme(preference: theme.rawValue, systemScheme: .dark) == theme)
            precondition(theme.preferredScheme == nil && theme.palette(in: .light).paper != theme.palette(in: .dark).paper)
        }
        let fixed: [(AppTheme, ColorScheme)] = [(.pearlWhite, .light), (.midnightBlack, .dark)]
        for (theme, preferred) in fixed {
            precondition(AppTheme(preference: theme.rawValue, systemScheme: .dark) == theme)
            precondition(AppTheme(preference: theme.rawValue, systemScheme: .light).preferredScheme == preferred)
            let light = theme.palette(in: .light)
            let dark = theme.palette(in: .dark)
            precondition(light.paper == dark.paper && light.voiceStart == dark.voiceStart)
        }
        precondition(Set(AppTheme.allCases.map { $0.palette(in: .light).voiceStart }).count == 6)
        print("通过：六主题，旧紫迁移，白黑固定，蓝绿保留系统外观，语音使用对应配色")
    }

    private static func checkSpeechLevel() {
        precondition(SpeechLevel.normalized(rms: 0) == 0)
        precondition(SpeechLevel.normalized(rms: .nan) == 0)
        precondition(SpeechLevel.normalized(rms: 0.0001) == 0)
        precondition(SpeechLevel.normalized(rms: 0.03) < SpeechLevel.normalized(rms: 0.3))
        precondition(SpeechLevel.normalized(rms: 2) == 1)
        let attack = SpeechLevel.smooth(previous: 0, measured: 1)
        let decay = SpeechLevel.smooth(previous: attack, measured: 0)
        precondition(attack > decay && decay > 0)
        print("通过：录音声压静音、输入范围、强度增长与回落")
    }

    @MainActor
    private static func until(_ condition: () -> Bool) async {
        for _ in 0..<400 {
            if condition() { return }
            try? await Task.sleep(for: .milliseconds(5))
        }
        preconditionFailure("Timed out while waiting for the synthetic assistant")
    }
}

private final class TestKeys: TaskModelKeyStore {
    var failSave = false
    private var keys: [CloudTaskModelProvider: String] = [:]

    func configuredProviders() throws -> Set<CloudTaskModelProvider> { Set(keys.keys) }

    func key(for provider: CloudTaskModelProvider) throws -> String {
        guard let key = keys[provider] else { throw CloudTaskModelError.keyMissing }
        return key
    }

    func save(_ entered: String, for provider: CloudTaskModelProvider) throws {
        guard !failSave else { throw CloudTaskModelError.keyStorage }
        keys[provider] = entered
    }

    func removeKey(for provider: CloudTaskModelProvider) throws { keys.removeValue(forKey: provider) }
}

private final class TestModelProtocol: URLProtocol, @unchecked Sendable {
    struct ModelRequest: Sendable {
        let text: String
        let model: String
        let credential: String
    }

    private static let requestsLock = OSAllocatedUnfairLock(initialState: [ModelRequest]())
    private var delayed: DispatchWorkItem?

    static var requests: [ModelRequest] { requestsLock.withLock { $0 } }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let data: Data
        if let body = request.httpBody {
            data = body
        } else if let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var bytes = Data()
            var buffer = [UInt8](repeating: 0, count: 1024)
            while stream.hasBytesAvailable {
                let count = stream.read(&buffer, maxLength: buffer.count)
                if count <= 0 { break }
                bytes.append(contentsOf: buffer.prefix(count))
            }
            data = bytes
        } else {
            preconditionFailure("Expected model request body")
        }
        let body = try! JSONSerialization.jsonObject(with: data) as! [String: Any]
        let messages = body["messages"] as! [[String: String]]
        let model = body["model"] as! String
        let prompt = messages.last!["content"]!
        let transcript = prompt.split(separator: "\n", maxSplits: 1).last!.dropFirst("本次待办对话：".count)
        let history = try! JSONSerialization.jsonObject(with: Data(transcript.utf8)) as! [[String: String]]
        let text = history.last!["text"]!
        let credential = request.value(forHTTPHeaderField: "Authorization")!
        let fullRequest = ModelRequest(text: prompt, model: model, credential: credential)
        Self.requestsLock.withLock { $0.append(fullRequest) }

        let payload: String
        let delay: DispatchTimeInterval
        switch true {
        case text.contains("把上面的建议留在备注"):
            payload = #"{"kind":"draft","keepPreviousAdvice":true,"draft":{"title":"核对发布","unclear":false}}"#
            delay = credential == "Bearer synthetic-a" ? .milliseconds(250) : .milliseconds(0)
        case text.contains("请帮我梳理发布步骤"):
            payload = #"{"kind":"advice","nextStep":"旧建议先核对下载入口","checks":[],"draft":{"title":"准备发布","unclear":false}}"#
            delay = .milliseconds(0)
        case text.contains("待冷却的旧模型回复") && model == CloudTaskModel.deepSeekFlash.rawValue:
            payload = #"{"kind":"draft","draft":{"title":"旧模型草稿","unclear":false}}"#
            delay = .milliseconds(250)
        case text.contains("待冷却的旧模型回复"):
            payload = #"{"kind":"reply","reply":"新模型已经回答。"}"#
            delay = .milliseconds(0)
        case text.contains("把这段回复改成英文"):
            payload = #"{"kind":"reply","reply":"A planned date is when you intend to do the task."}"#
            delay = .milliseconds(0)
        case text.contains("记录另一项无日期任务"):
            payload = #"{"kind":"draft","draft":{"title":"整理备用电池","unclear":false}}"#
            delay = .milliseconds(0)
        case text.contains("本周六去买露营用品"):
            payload = #"{"kind":"draft","draft":{"title":"去买露营用品","plannedOn":"2026-11-21","unclear":false}}"#
            delay = .milliseconds(0)
        default:
            payload = #"{"kind":"reply","reply":"安排日期是计划做这件事的日期。"}"#
            delay = .milliseconds(25)
        }
        let complete = DispatchWorkItem { [weak self] in
            guard let self else { return }
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
            let body = try! JSONSerialization.data(withJSONObject: [
                "choices": [["message": ["content": payload], "finish_reason": "stop"]]
            ])
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: body)
            client?.urlProtocolDidFinishLoading(self)
        }
        delayed = complete
        DispatchQueue.global().asyncAfter(deadline: .now() + delay, execute: complete)
    }

    override func stopLoading() { delayed?.cancel() }
}
