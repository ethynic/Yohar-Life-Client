import Foundation

@main
struct ScopedTaskAssistantChecks {
    @MainActor
    static func main() async throws {
        try await directEditsAndAdvice()
        try await persistenceAndConflicts()
        try validation()
        print("Scoped task assistant checks passed")
    }

    @MainActor
    private static func directEditsAndAdvice() async throws {
        let harness = Harness()
        let thread = harness.thread()
        let other = harness.store.thread(for: harness.otherID)
        other.draft = "另一项的草稿"
        thread.draft = "备注加上"
        precondition(harness.send("备注加上", to: thread))
        precondition(thread.draft.isEmpty && thread.messages.last?.text.contains("写什么") == true)
        precondition(harness.send("我还没想好。", to: thread))
        await wait(for: thread)
        precondition(harness.modelCalls == 1 && harness.record.notes == "原始要求")
        let advice = try require(thread.activeSuggestionID)
        precondition(harness.send("就按这个做", to: thread))
        await wait(for: thread)
        precondition(harness.record.notes == "原始要求")
        precondition(!thread.saveSuggestion(advice, task: harness.read, model: harness.model, commit: harness.commit))
        let currentAdvice = try require(thread.activeSuggestionID)
        precondition(thread.saveSuggestion(currentAdvice, task: harness.read, model: harness.model, commit: harness.commit))
        precondition(harness.record.notes == "原始要求\n先试装候选包。")
        precondition(harness.record.notesForContext == "原始要求")
        precondition(thread.messages.last?.role == .assistant && thread.messages.last?.text.contains("加到备注里了") == true)
        precondition(other.messages.isEmpty && other.draft == "另一项的草稿")
        precondition(harness.send("请把标题改成核对发布，截止日改到2026-12-03", to: thread))
        precondition(harness.record.title == "核对发布" && harness.record.dueOn?.iso8601 == "2026-12-03")
        precondition(harness.record.revision == 2)
        precondition(harness.send("把「另一项」的标题改成错误任务", to: thread))
        precondition(harness.record.title == "核对发布")
        precondition(harness.send("备注加上「文字，标题改为仅示例」", to: thread))
        precondition(harness.record.title == "核对发布")
        precondition(harness.record.notes.hasSuffix("文字，标题改为仅示例"))
        precondition(harness.send("帮我标记完成", to: thread))
        precondition(harness.record.completedAt == nil)
        precondition(harness.send("备注加上。清空备注，再把截止日改到2026-12-04", to: thread))
        precondition(harness.record.title == "核对发布")
        precondition(harness.record.dueOn?.iso8601 == "2026-12-03")
    }

    @MainActor
    private static func persistenceAndConflicts() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let storage = TaskFileStore(directory: directory)
        let harness = Harness(storage: storage)
        let thread = harness.thread()
        thread.draft = "还没发送"
        harness.dropAcknowledgment = true
        precondition(harness.send("备注加上已写入", to: thread))
        precondition(thread.issue == .writeFailed)
        precondition(harness.record.notes == "原始要求\n已写入")
        let readback = try storage.load().snapshot
        let recovery = ScopedTaskAssistantStore()
        recovery.setScope(datasetID: readback.datasetId, directory: directory)
        let restored = recovery.thread(for: harness.id)
        precondition(restored.draft == "还没发送")
        restored.recover(readback.scopedAssistantReceipts ?? [])
        precondition(restored.issue == nil)
        precondition(restored.messages.filter { $0.role == .user }.count == 1)
        let receipt = try require(readback.scopedAssistantReceipts?.first)
        precondition(restored.messages.last?.text == receipt.message)
        var replay = readback
        let replayed = try receipt.command.apply(to: &replay)
        precondition(replayed == receipt)
        precondition(replay.tasks == readback.tasks && replay.scopedAssistantReceipts?.count == 1)

        let current = Harness()
        let active = current.thread()
        precondition(current.send("怎么开始？", to: active))
        await wait(for: active)
        let suggestion = try require(active.activeSuggestionID)
        current.snapshot.tasks[0].notes += "\n手动修改"
        current.snapshot.tasks[0].revision = 1
        precondition(active.saveSuggestion(suggestion, task: current.read, model: current.model, commit: current.commit))
        precondition(active.issue == .staleTask && !current.record.notes.contains("候选包"))
        active.retry(task: current.read, model: current.model, commit: current.commit)
        precondition(active.issue == nil && current.record.notes.hasSuffix("手动修改\n先试装候选包。"))
        current.failModel = true
        precondition(current.send("怎么准备？", to: active))
        await wait(for: active)
        precondition(active.issue == .requestFailed)
        active.retry(task: current.read, model: current.model, commit: current.commit)
        await wait(for: active)
        precondition(active.issue == nil && active.messages.filter { $0.text == "怎么准备？" }.count == 1)
        current.store.setScope(datasetID: UUID(), directory: nil)
        precondition(active.issue == .unavailable)
        precondition(current.store.thread(for: current.id).messages.isEmpty)
    }

    @MainActor
    private static func validation() throws {
        precondition(ScopedTaskAssistantCommand.validTitle("👩‍💻" + String(repeating: "字", count: 19)))
        precondition(!ScopedTaskAssistantCommand.validTitle(String(repeating: "字", count: 21)))
        let harness = Harness()
        let command = ScopedTaskAssistantCommand(id: UUID(), conversationID: UUID(),
                                                  datasetID: harness.snapshot.datasetId, taskID: harness.id,
                                                  sourceMessageIDs: [UUID()], baseRevision: 0,
                                                  changes: [.init(field: .notes, operation: .append, value: "不可写入"),
                                                            .init(field: .deadline, operation: .set, value: "2026-02-30")],
                                                  suggestedNote: false)
        do {
            _ = try command.apply(to: &harness.snapshot)
            preconditionFailure("An invalid combined edit was accepted")
        } catch ScopedTaskAssistantError.invalidChange {
            precondition(harness.record.notes == "原始要求" && harness.snapshot.scopedAssistantReceipts == nil)
        }

        let legacy = try JSONDecoder().decode(TaskRecord.self, from: Data("""
            {"title":"旧任务","notes":"","id":"00000000-0000-0000-0000-000000000000",
            "createdAt":0,"updatedAt":0}
            """.utf8))
        precondition(legacy.revision == nil && legacy.assistantSuggestedNotes == nil)
    }

    private static func require<T>(_ value: T?) throws -> T {
        guard let value else { throw CocoaError(.coderValueNotFound) }
        return value
    }

    @MainActor
    private static func wait(for thread: ScopedTaskAssistantThread) async {
        for _ in 0..<100 {
            if !thread.pending { return }
            try? await Task.sleep(for: .milliseconds(10))
        }
        preconditionFailure("Task assistant request timed out")
    }
}

@MainActor
private final class Harness {
    let id = UUID()
    let otherID = UUID()
    var snapshot = TaskSnapshot()
    let store = ScopedTaskAssistantStore()
    let storage: TaskFileStore?
    var modelCalls = 0
    var failModel = false
    var dropAcknowledgment = false

    init(storage: TaskFileStore? = nil) {
        self.storage = storage
        snapshot.tasks = [TaskRecord(id: id, title: "确认发布清单", notes: "原始要求"),
                          TaskRecord(id: otherID, title: "另一项")]
        store.setScope(datasetID: snapshot.datasetId, directory: storage?.directory)
    }

    var record: TaskRecord { snapshot.tasks[0] }
    func thread() -> ScopedTaskAssistantThread { store.thread(for: id) }
    func send(_ text: String, to thread: ScopedTaskAssistantThread) -> Bool {
        thread.send(text, task: read, model: model, commit: commit)
    }
    func read() -> TaskRecord? { record }
    func model(_ instructions: String, _ body: String) async throws -> Data {
        modelCalls += 1
        precondition(body.contains(record.title))
        precondition(!body.contains("另一项的草稿"))
        if failModel {
            failModel = false
            throw CocoaError(.fileReadUnknown)
        }
        return Data("""
            {"kind":"advice","text":"可以先验证安装和启动。","suggestedNote":"先试装候选包。"}
            """.utf8)
    }
    func commit(_ command: ScopedTaskAssistantCommand) throws -> ScopedTaskAssistantReceipt {
        var next = snapshot
        let result = try command.apply(to: &next)
        snapshot = try storage?.save(next) ?? next
        if dropAcknowledgment {
            dropAcknowledgment = false
            throw CocoaError(.fileWriteUnknown)
        }
        return result
    }
}
