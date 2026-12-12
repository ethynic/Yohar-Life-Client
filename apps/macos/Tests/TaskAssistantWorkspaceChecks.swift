import Foundation

@main
struct TaskAssistantWorkspaceChecks {
    @MainActor
    static func main() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = TaskFileStore(directory: folder)
        let legacy = TaskRecord(title: String(repeating: "现", count: 21), notes: "人工备注")
        let other = TaskRecord(title: "另一项任务")
        _ = try store.save(TaskSnapshot(tasks: [legacy, other]))
        let initial = try store.load().snapshot
        let workspace = TaskWorkspace(store: store)
        workspace.beginEditing(initial.tasks[0])
        let editor = workspace.editor!
        precondition(editor.canSave)
        editor.record.title = String(repeating: "新", count: 21)
        precondition(editor.exceedsTitleLimit && !workspace.saveEditor())
        editor.record.title = String(repeating: "👩‍💻", count: 20)
        precondition(editor.canSave)
        editor.record.title = legacy.title
        editor.record.notes = "手动补充"
        precondition(workspace.saveEditor(keepingOpen: true))
        precondition(workspace.editor === editor && !editor.isDirty)
        precondition(editor.record.title == legacy.title && editor.record.revision == 1)

        let command = ScopedTaskAssistantCommand(
            id: UUID(), conversationID: UUID(), datasetID: initial.datasetId, taskID: legacy.id,
            sourceMessageIDs: [UUID()], baseRevision: 1,
            changes: [.init(field: .notes, operation: .append, value: "先核对签署日期")], suggestedNote: true
        )

        editor.record.notes = "还在编辑"
        try checkError(.unsavedEdits) { try workspace.commitAssistantCommand(command) }
        let untouched = try store.load().snapshot
        precondition(untouched.tasks[0].notes == "手动补充" && editor.record.notes == "还在编辑")
        workspace.resetEditor()
        let receipt = try workspace.commitAssistantCommand(command)
        let persisted = try store.load().snapshot
        precondition(receipt.revision == 2 && persisted.scopedAssistantReceipts == [receipt])
        precondition(editor.record.notes == "手动补充\n先核对签署日期" && !editor.isDirty)
        precondition(editor.record.notesForContext == "手动补充" && persisted.tasks[1] == initial.tasks[1])

        editor.record.notes = "另一条尚未保存的编辑"
        let replay = try workspace.commitAssistantCommand(command)
        precondition(replay == receipt)
        workspace.resetEditor()
        workspace.undo()
        let restored = try store.load().snapshot
        precondition(restored.tasks[0].notes == "手动补充" && restored.tasks[0].revision == 3)
        precondition(restored.scopedAssistantReceipts == [receipt])
        precondition(editor.record.notes == restored.tasks[0].notes && editor.record.revision == 3 && !editor.isDirty)
        let afterUndoReplay = try workspace.commitAssistantCommand(command)
        precondition(afterUndoReplay == receipt)
        let afterUndo = try store.load().snapshot
        precondition(afterUndo.tasks[0].notes == "手动补充")

        workspace.beginEditing(afterUndo.tasks[0])
        let pending = ScopedTaskAssistantCommand(
            id: UUID(), conversationID: UUID(), datasetID: initial.datasetId, taskID: legacy.id,
            sourceMessageIDs: [UUID()], baseRevision: 3,
            changes: [.init(field: .title, operation: .set, value: "核对合同")], suggestedNote: false
        )
        var external = afterUndo
        external.snapshotId = UUID()
        external.tasks[0].notes = "另一入口更新"
        external.tasks[0].revision = 4
        try store.save(external)
        try checkError(.staleTask) { try workspace.commitAssistantCommand(pending) }
        precondition(workspace.editor?.record.notes == "另一入口更新" && workspace.editor?.record.title == legacy.title)

        let current = try store.load().snapshot
        let unchangedRevision = ScopedTaskAssistantCommand(
            id: UUID(), conversationID: UUID(), datasetID: initial.datasetId, taskID: legacy.id,
            sourceMessageIDs: [UUID()], baseRevision: 4,
            changes: [.init(field: .notes, operation: .append, value: "本次不应写入")], suggestedNote: false
        )
        var legacyWriter = current
        legacyWriter.snapshotId = UUID()
        legacyWriter.tasks[0].notes = "旧版入口未升级版本字段"
        try store.save(legacyWriter)
        try checkError(.staleTask) { try workspace.commitAssistantCommand(unchangedRevision) }
        precondition(workspace.editor?.record.notes == "旧版入口未升级版本字段")

        let reopened = TaskWorkspace(store: store)
        precondition(reopened.taskRecord(legacy.id)?.revision == 4)
        precondition(reopened.taskRecord(legacy.id)?.notes == "旧版入口未升级版本字段")
        print("macOS task assistant workspace checks passed")
    }

    static func checkError(_ expected: ScopedTaskAssistantError,
                           _ operation: () throws -> ScopedTaskAssistantReceipt) throws {
        do {
            _ = try operation()
            preconditionFailure("Expected \(expected)")
        } catch let error as ScopedTaskAssistantError {
            precondition(error == expected)
        }
    }
}
