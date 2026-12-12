import Foundation
import Observation

@MainActor
@Observable
final class UserMemoryAgent {
    struct Input {
        let sources: [MemoryEvidence]
        let existing: [MemoryEntry]
    }

    struct Model {
        let isAvailable: @MainActor () -> Bool
        let propose: @MainActor (Input) async throws -> [MemoryProposal]
    }

    private let store: UserMemoryStore
    private let model: Model
    private(set) var entries: [MemoryEntry] = []
    private(set) var notice: String?
    private var interactions: [MemoryInteraction] = []
    private var taskSources: [MemoryEvidence] = []
    private var canWrite = true
    private var revision = 0
    private var update: Task<Void, Never>?

    var contextForToday: [MemoryEntry] { entries.filter { $0.section == .recentFocus } }

    init(store: UserMemoryStore, model: Model) {
        self.store = store
        self.model = model
        do {
            interactions = try store.interactions()
            entries = try store.entries()
            entries.removeAll { entry in
                guard entry.section == .recentFocus, let focus = latestFocus else { return false }
                return !entry.metadata.sourceIDs.contains(focus.sourceID)
            }
            if !model.isAvailable() { notice = unavailableNotice }
        } catch {
            canWrite = false
            notice = String(localized: "无法读取本机记忆，仍可使用任务推荐。")
        }
    }

    func observe(tasks: [TaskRecord], newInteraction: MemoryInteraction? = nil) {
        guard canWrite else { return }
        if let newInteraction, !append(newInteraction) { return }
        let sources = tasks.map { task in
            MemoryEvidence(
                id: "task.\(task.id.uuidString)",
                text: (task.completedAt == nil ? "待办：" : "已完成：")
                    + String(task.title.prefix(120)) + "\n" + String(task.notesForContext.prefix(150)),
                date: max(task.updatedAt, task.completedAt ?? task.createdAt),
                isExplicitStatement: false
            )
        }
        guard sources != taskSources || newInteraction != nil else { return }
        taskSources = sources
        refresh()
    }

    @discardableResult
    func updateFocus(_ input: String) -> Bool {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard canWrite, !text.isEmpty, append(MemoryInteraction(kind: .focusUpdate, text: text)) else { return false }

        // The newest explicit statement supersedes older active focus even if the model is offline.
        let remaining = entries.filter { $0.section != .recentFocus }
        if remaining != entries {
            entries = remaining
            do {
                try store.save(entries: remaining)
            } catch {
                notice = String(localized: "近况原话已保存，但无法写入本机记忆。")
                return true
            }
        }
        refresh()
        return true
    }

    func refresh() {
        guard canWrite else { return }
        revision += 1
        guard model.isAvailable() else {
            notice = unavailableNotice
            return
        }
        guard update == nil else { return }
        update = Task { [weak self] in await self?.generateLatest() }
    }

    private var latestFocus: MemoryInteraction? {
        interactions.last { $0.kind == .focusUpdate }
    }

    private var unavailableNotice: String {
        String(localized: "本机模型暂不可用，暂时无法更新记忆。")
    }

    private func append(_ interaction: MemoryInteraction) -> Bool {
        do {
            let next = interactions + [interaction]
            try store.save(interactions: next)
            interactions = next
            return true
        } catch {
            notice = String(localized: "无法保存本机记忆的原始记录。")
            return false
        }
    }

    private func generateLatest() async {
        defer { update = nil }
        while model.isAvailable() {
            let requestedRevision = revision
            let recentTasks = taskSources.sorted { $0.date > $1.date }.prefix(5)
            let taskIDs = Set(recentTasks.map(\.id))
            let confirmed = interactions.filter {
                guard $0.kind == .taskInput, let taskID = $0.taskID else { return false }
                return taskIDs.contains("task.\(taskID.uuidString)")
            }.suffix(2)
            let selected = ([latestFocus].compactMap { $0 } + confirmed).map {
                MemoryEvidence(
                    id: $0.sourceID, text: String($0.text.prefix(250)),
                    date: $0.recordedAt, isExplicitStatement: $0.kind == .focusUpdate
                )
            } + recentTasks
            guard !selected.isEmpty else { return }

            let related = entries.filter { entry in
                entry.metadata.keywords.contains { keyword in
                    selected.contains { $0.text.localizedCaseInsensitiveContains(keyword) }
                }
            }.prefix(3)
            do {
                let proposals = try await model.propose(Input(sources: selected, existing: Array(related)))
                guard requestedRevision == revision else { continue }
                try apply(proposals, using: selected)
                notice = nil
            } catch {
                guard requestedRevision == revision else { continue }
                notice = String(localized: "这次未能更新本机记忆。")
            }
            return
        }
        notice = unavailableNotice
    }

    private func apply(_ proposals: [MemoryProposal], using evidence: [MemoryEvidence]) throws {
        var next = entries
        for proposal in proposals {
            let ids = Set(proposal.sourceIDs)
            var sources = evidence.filter { ids.contains($0.id) }
            guard !sources.isEmpty, sources.count == ids.count else { continue }
            var summary = proposal.summary.split(whereSeparator: \.isNewline).joined(separator: " ")
                .trimmingCharacters(in: .whitespaces)
            var basis = MemoryEntry.Metadata.Basis.modelSummary
            var correctedFocus: [String]?
            if proposal.section == .recentFocus {
                if let latestFocus {
                    guard ids.contains(latestFocus.sourceID) else { continue }
                    let clauses = Self.clauses(in: latestFocus.text)
                    let inactive = ["已经结束", "已结束", "结束了", "已经完成", "已完成", "不再", "暂停了",
                                    "不是我现在关注", "现在不关注"]
                    let remaining = clauses.filter { clause in !inactive.contains(where: clause.contains) }
                    if remaining.count != clauses.count {
                        let newFocus = ["我现在关注", "现在关注", "我正在", "正在", "我最近在", "最近在", "接下来准备", "现在开始"]
                        let active = remaining.filter { clause in newFocus.contains(where: clause.hasPrefix) }
                        guard !active.isEmpty else { continue }
                        correctedFocus = active
                    }
                } else {
                    guard sources.filter({ $0.id.hasPrefix("task.") }).count >= 2 else { continue }
                }
            } else {
                guard let stated = Self.directStatement(for: proposal.section, in: sources) else { continue }
                if proposal.section == .assistantRequirements {
                    summary = stated.text
                    basis = .userStatement
                    sources = [stated.source]
                }
            }

            guard !summary.isEmpty else { continue }
            let proof = correctedFocus ?? sources.map(\.text)
            let keywords = proposal.keywords.filter { keyword in
                (2...30).contains(keyword.count) && proof.contains { $0.localizedCaseInsensitiveContains(keyword) }
            }
            if correctedFocus != nil, keywords.isEmpty { continue }
            let entry = MemoryEntry(
                section: proposal.section, summary: String(summary.prefix(320)),
                metadata: .init(sourceIDs: sources.map(\.id), keywords: Array(keywords.prefix(8)),
                                updatedAt: .now, basis: basis)
            )
            next.removeAll { $0.section == entry.section }
            next.append(entry)
        }
        if next != entries {
            try store.save(entries: next)
            entries = next
        }
    }

    private static func clauses(in text: String) -> [String] {
        text.split { $0.isNewline || "，。；、,.;！？!?".contains($0) }
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    private static func directStatement(
        for section: MemorySection, in sources: [MemoryEvidence]
    ) -> (text: String, source: MemoryEvidence)? {
        let markers: [String] = switch section {
        case .profile: ["我是", "我的职业"]
        case .background: ["我曾", "我以前", "我经历过"]
        case .values: ["我重视", "我最看重", "我的价值观"]
        case .preferences: ["我喜欢", "我不喜欢", "我偏好"]
        case .assistantRequirements: ["我希望你", "我希望推荐时", "推荐时请", "推荐时先", "请在推荐时"]
        case .recentFocus: []
        }
        for source in sources where source.isExplicitStatement {
            if let text = clauses(in: source.text).first(where: { clause in markers.contains(where: clause.hasPrefix) }) {
                return (text, source)
            }
        }
        return nil
    }
}
