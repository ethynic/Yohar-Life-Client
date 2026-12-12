import Foundation

@main
@MainActor
struct TodayWorkspaceChecks {
    private static func checkReleasePaths(_ root: URL) throws {
        let store = TaskFileStore(directory: root.appending(path: "recovery"))
        let source = root.appending(path: "example.txt")
        try Data("test".utf8).write(to: source)
        let file = try AttachmentSelection(url: source)
        let storedFile = store.directory.appending(path: "attachments/" + file.id.uuidString)
        var library = try store.save(TaskSnapshot(tasks: [.init(title: "A", attachmentIds: [file.id])]), adding: [file])
        let exported = TaskFileStore(directory: try store.exportFolder(to: root))
        let preview = try exported.loadPortableSnapshot()
        let other = TaskFileStore(directory: root.appending(path: "restored"))
        try other.restoreFolder(from: exported, preview: preview)
        let check = try other.loadPortableSnapshot()
        precondition(check == preview && check.attachments?.count == 1)
        do {
            try other.restoreFolder(from: exported, preview: preview)
            preconditionFailure("should not overwrite an existing library")
        } catch TaskFileStore.StoreError.staleSnapshot {}
        let damaged = exported.directory.appending(path: "attachments/" + file.id.uuidString)
        try Data("oops".utf8).write(to: damaged)
        let empty = TaskFileStore(directory: root.appending(path: "empty"))
        do {
            try empty.restoreFolder(from: exported, preview: preview)
            preconditionFailure("corrupt attachment accepted")
        } catch TaskFileStore.StoreError.invalidAttachment {}
        let afterFailure = try empty.load()
        precondition(afterFailure.isNew)
        library.tasks = []
        library.snapshotId = UUID()
        library = try store.save(library)
        precondition(FileManager.default.fileExists(atPath: storedFile.path))
        library.snapshotId = UUID()
        library.tasks = [.init(title: "B")]
        try store.save(library)
        precondition(!FileManager.default.fileExists(atPath: storedFile.path))
        try Data("{broken".utf8).write(to: store.directory.appending(path: "manifest.json"))
        let recovered = try store.load()
        precondition(recovered.recovered)
        do {
            try store.restorePrevious(matching: library)
            preconditionFailure("stale recovery")
        } catch TaskFileStore.StoreError.staleSnapshot {}
        try store.restorePrevious(matching: recovered.snapshot)
        try store.save(library, replacing: .persisted(recovered.snapshot))
        let stored = try store.load()
        precondition(!stored.recovered && stored.snapshot.tasks.first?.title == "B")

        let now = TaskDay(iso8601: "2026-12-03")!
        let review = TaskSnapshot(tasks: [
            .init(title: "last", notes: "private", completedAt: .now, completedOn: now.addingDays(-6)),
            .init(title: "old", completedAt: .now, completedOn: now.addingDays(-7)),
            .init(title: "pending"), .init(title: "today", completedAt: .now, completedOn: now)
        ]).weeklyReview(through: now)!
        precondition(review.contains("last") && review.contains("today") &&
                     !review.contains("old") && !review.contains("pending") && !review.contains("private"))

        let legacy = TaskModelKeyFile(fileURL: root.appending(path: "legacy.json"))
        let destination = TaskModelKeyFile(fileURL: root.appending(path: "test-double.json"))
        try legacy.save("synthetic", for: .deepSeek)
        try destination.save("other", for: .deepSeek)
        do {
            try migrateModelKeys(from: legacy, to: destination)
            preconditionFailure("migration conflict")
        } catch CloudTaskModelError.keyStorage {}
        try destination.removeKey(for: .deepSeek)
        try migrateModelKeys(from: legacy, to: destination)
        let keys = try legacy.configuredProviders()
        let value = try destination.key(for: .deepSeek)
        precondition(keys.isEmpty && value == "synthetic")

        let input = #"{"notes":"private","taskTitle":"sample"}"#
        let reduced = try TaskModelSettings.discussionBody(input, includeNotes: false)
        precondition(!reduced.contains("private") && reduced.contains("sample"))
        print("通过：备份恢复、过期附件、跨月回顾、迁移冲突与讨论授权")
    }

    static func main() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        try checkReleasePaths(root)
        try checkLibraries(root)
        try checkRecommendationWrites(root)
        print("macOS Today workspace checks passed")
    }

    private static func checkLibraries(_ root: URL) throws {
        let store = TaskFileStore(directory: root.appending(path: "fresh"))
        let workspace = TaskWorkspace(store: store)
        precondition(workspace.showsFirstTaskGuide)
        workspace.beginManualTask(plannedOn: workspace.today)
        let cancelled = workspace.editor!
        precondition(cancelled.isManualNew && !workspace.saveManualEditor(cancelled))
        workspace.editor = nil
        let afterCancel = try store.load()
        precondition(afterCancel.isNew)

        workspace.beginManualTask(plannedOn: workspace.today, tagID: TaskTag.importantId)
        let editor = workspace.editor!
        precondition(editor.isManualNew && editor.record.plannedOn == workspace.today)
        precondition(editor.record.tagIds == [TaskTag.importantId])
        editor.record.title = "首项任务"
        precondition(workspace.saveManualEditor(editor))
        precondition(!workspace.saveManualEditor(editor))
        let saved = try store.load().snapshot.tasks
        precondition(saved.count == 1 && saved.first?.title == "首项任务")
        precondition(!TaskWorkspace(store: store).showsFirstTaskGuide)

        let old = TaskFileStore(directory: root.appending(path: "old"))
        try old.save(TaskSnapshot())
        precondition(TaskWorkspace(store: old).showsFirstTaskGuide)

        let damaged = root.appending(path: "damaged")
        try FileManager.default.createDirectory(at: damaged, withIntermediateDirectories: true)
        let manifest = damaged.appending(path: "manifest.json")
        let original = Data("broken manifest".utf8)
        try original.write(to: manifest)
        let corrupted = TaskWorkspace(store: TaskFileStore(directory: damaged))
        let afterLoad = try Data(contentsOf: manifest)
        precondition(!corrupted.canEdit && !corrupted.showsFirstTaskGuide && corrupted.notice != nil)
        precondition(afterLoad == original)
    }

    private static func checkRecommendationWrites(_ root: URL) throws {
        let store = TaskFileStore(directory: root.appending(path: "recommendations"))
        let today = TaskDay(.now)
        let tomorrow = today.addingDays(1)!
        let previousDay = today.addingDays(-1)!
        let sampleCreated = today.date(in: TimeZone(secondsFromGMT: 14 * 3600)!)!
        let sample = TaskRecord(title: "合同发给法务审核", dueOn: tomorrow, tagIds: ["demo:work"],
                                createdAt: sampleCreated, updatedAt: sampleCreated)
        let sameTitle = TaskRecord(title: sample.title, notes: "用户自己添加", dueOn: tomorrow, plannedOn: previousDay)
        let second = TaskRecord(title: "同步测试的另一条任务", plannedOn: today)
        let third = TaskRecord(title: "再次同步的任务", plannedOn: today)
        var snapshot = TaskSnapshot()
        snapshot.tasks = [sample, sameTitle, second, third]
        try store.save(snapshot)

        let todayWindow = TaskWorkspace(store: store)
        let editorWindow = TaskWorkspace(store: store)
        precondition(todayWindow.todayRecommendations.map(\.id) == [sameTitle.id])
        edit(second.id, notes: "采纳前保存", in: editorWindow)
        precondition(todayWindow.acceptRecommendation(sameTitle.id))
        editorWindow.reload()
        edit(third.id, notes: "撤销前保存", in: editorWindow)
        todayWindow.undoRecommendation()
        let restored = try store.load().snapshot.tasks
        precondition(restored.first { $0.id == second.id }?.notes == "采纳前保存")
        precondition(restored.first { $0.id == third.id }?.notes == "撤销前保存")
        let target = restored.first { $0.id == sameTitle.id }
        precondition(target?.plannedOn == previousDay && target?.dueOn == tomorrow)

        editorWindow.reload()
        edit(sameTitle.id, notes: "目标已经更改", in: editorWindow)
        precondition(!todayWindow.acceptRecommendation(sameTitle.id))
        precondition(todayWindow.taskRecord(sameTitle.id)?.notes == "目标已经更改")
        precondition(todayWindow.acceptRecommendation(sameTitle.id))
        editorWindow.reload()
        edit(sameTitle.id, notes: "采纳后更新目标", in: editorWindow)
        todayWindow.undoRecommendation()
        let after = try store.load().snapshot.tasks.first { $0.id == sameTitle.id }
        precondition(after?.plannedOn == today && after?.notes == "采纳后更新目标")
    }

    private static func edit(_ id: UUID, notes: String, in workspace: TaskWorkspace) {
        workspace.beginEditing(workspace.taskRecord(id)!)
        workspace.editor?.record.notes = notes
        precondition(workspace.saveEditor())
    }
}
