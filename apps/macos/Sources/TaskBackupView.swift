import SwiftUI
import UniformTypeIdentifiers

struct TaskBackupView: View {
    let store: TaskFileStore
    let reload: () -> Void
    @State private var choosing = false
    @State private var importing = false
    @State private var busy = false
    @State private var notice: String?
    @State private var preview: Preview?

    private struct Preview: Identifiable {
        let directory: URL
        let snapshot: TaskSnapshot
        var id: UUID { snapshot.snapshotId }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("任务备份").font(.headline)
            Text("文件夹含任务、标签和附件，未加密。密钥、独立会话和记忆不会导出。仅可恢复到全新任务库。")
                .font(.footnote).foregroundStyle(.secondary)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 16) { buttons }
                VStack(alignment: .leading) { buttons }
            }
            .disabled(busy)
            if busy { ProgressView("正在校验和复制…") }
            if let notice { Text(verbatim: notice).font(.footnote) }
            Divider()
        }
        .fileImporter(isPresented: $choosing, allowedContentTypes: [.folder]) { result in
            do {
                let directory = try result.get()
                transfer(directory, importing: importing)
            } catch let error as CocoaError where error.code == .userCancelled {
                return
            } catch {
                notice = String(localized: "无法访问所选文件夹。")
            }
        }
        .alert(item: $preview) { item in
            Alert(title: Text("恢复到新任务库？"),
                  message: Text("共 \(item.snapshot.tasks.count) 项任务，\(item.snapshot.attachments?.count ?? 0) 个附件。恢复后将重新安排未来的提醒。"),
                  primaryButton: .default(Text("恢复")) {
                      transfer(item.directory, importing: true, confirmed: item.snapshot)
                  }, secondaryButton: .cancel(Text("取消")))
        }
    }

    @ViewBuilder private var buttons: some View {
        Button("导出到文件夹") { importing = false; choosing = true }
        Button("从文件夹恢复") { importing = true; choosing = true }
    }

    private func transfer(_ url: URL, importing: Bool, confirmed: TaskSnapshot? = nil) {
        guard !busy else { return }
        busy = true
        notice = nil
        let library = store
        Task {
            defer { busy = false }
            do {
                let result = try await Task.detached(priority: .userInitiated) { () -> TaskSnapshot? in
                    let scoped = url.startAccessingSecurityScopedResource()
                    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                    if importing {
                        guard try library.load().isNew else { throw TaskFileStore.StoreError.staleSnapshot }
                        let source = TaskFileStore(directory: url)
                        guard let confirmed else { return try source.loadPortableSnapshot() }
                        try library.restoreFolder(from: source, preview: confirmed)
                        let loaded = try library.load()
                        guard !loaded.recovered, loaded.snapshot == confirmed else {
                            throw TaskFileStore.StoreError.invalidReference
                        }
                    } else {
                        _ = try library.exportFolder(to: url)
                    }
                    return nil
                }.value
                if let result {
                    preview = Preview(directory: url, snapshot: result)
                } else if importing {
                    reload()
                    notice = String(localized: "恢复完成。请核对任务和提醒。")
                } else {
                    notice = String(localized: "已在所选位置新建 Yohar-Life 备份文件夹。")
                }
            } catch TaskFileStore.StoreError.staleSnapshot {
                notice = String(localized: "任务库已有数据或备份发生变化，未覆盖原库。")
            } catch {
                notice = String(localized: "操作未完成，请检查任务、文件夹权限、剩余空间和附件完整性。")
            }
        }
    }
}
