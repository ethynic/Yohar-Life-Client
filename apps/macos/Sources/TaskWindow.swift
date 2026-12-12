import SwiftUI
import UniformTypeIdentifiers

struct TaskWindow: View {
    private enum Page: Equatable {
        case today, allTasks, settings
        case tag(String)
    }

    private enum Destination {
        case page(Page)
        case task(TaskRecord, opensReminder: Bool = false)
    }

    @State private var confirmsRecovery = false
    let workspace: TaskWorkspace
    let updates: AppUpdates
    let models: TaskModelSettings
    @Binding var theme: AppTheme
    @Binding var language: AppLanguage
    @State private var page: Page = .today
    @State private var settingsSection: TaskSettings.Section = .history
    @State private var recommendationsExpanded = true
    @State private var highlightedRecommendation: UUID?
    @State private var showingFocusInput = false
    @State private var focusInput = ""
    @State private var completedExpanded = false
    @State private var titleInput = ""
    @State private var intakeIssue: LocalizedStringKey?
    @State private var needsModelConfiguration = false
    @State private var conversation: MainTaskConversation?
    @State private var returnsFromModelSettings = false
    @State private var assistantTaskID: UUID?
    @State private var opensAssistantAfterSaving = false
    @State private var returnFocusToAssistant = false
    @State private var configuresAssistantModel = false
    @State private var speech = SpeechInput()
    @State private var recordingLanguage: SpeechInput.Language = .mandarin
    @State private var recordingCreatesTask = false
    @State private var voiceRecordingDatasetID: UUID?
    @State private var todayVoiceNotice: LocalizedStringKey?
    @AppStorage("speechInputLanguage") private var speechLanguage: SpeechLanguagePreference = .system
    @State private var sortingTasks = false
    @State private var listDrag: (id: UUID, group: TaskWorkspace.ListGroup, tagID: String?, expectedIDs: [UUID])?
    @State private var listDeletion: TaskWorkspace.ListTarget?
    @State private var reminderShortcut: UUID?
    @State private var finishingToday: (record: TaskRecord, index: Int)?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var destination: Destination?
    @State private var confirmsNavigation = false
    @FocusState private var newTaskFocused: Bool
    @FocusState private var inputFocused: Bool
    @FocusState private var keyboardTask: UUID?
    @AccessibilityFocusState private var focusedTask: UUID?
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.locale) private var locale

    private let sidebarWidth: CGFloat = 172

    private var palette: AppPalette { theme.palette(in: colorScheme) }
    private var showsIntakePanel: Bool {
        page == .today && workspace.editor == nil && conversation?.expanded == true
    }

    private var showsFirstTaskGuide: Bool { page == .today && workspace.showsFirstTaskGuide }

    private var showsRightPanel: Bool { workspace.editor != nil || showsIntakePanel }

    private var selectedTag: TaskTag? {
        guard case .tag(let id) = page else { return nil }
        return workspace.tags.first { $0.id == id }
    }

    @State private var search = ""
    private var query: String { search.trimmingCharacters(in: .whitespacesAndNewlines) }
    private func matches(in group: TaskWorkspace.ListGroup) -> [TaskRecord] {
        workspace.listTasks(in: group, tagID: selectedTag?.id).filter {
            query.isEmpty || $0.title.localizedCaseInsensitiveContains(query) || $0.notes.localizedCaseInsensitiveContains(query)
        }
    }

    private var visibleTasks: [TaskRecord] {
        switch page {
        case .today: workspace.todayTasks
        case .allTasks, .tag:
            TaskWorkspace.ListGroup.allCases.flatMap { matches(in: $0) }
        case .settings: []
        }
    }

    var body: some View {
        workspaceScene
            .alert("删除这项任务？", isPresented: listDeletionPresented) {
                listDeletionActions
            } message: {
                listDeletionMessage
            }
            .alert("有未保存的更改", isPresented: $confirmsNavigation) {
                navigationActions
            } message: {
                Text("离开前要保存当前任务吗？")
            }
    }

    private var workspaceScene: some View {
        GeometryReader { geometry in
            let wide = geometry.size.width >= 960
            HStack(spacing: 0) {
                sidebar
                if page == .settings {
                    TaskSettings(history: workspace.completedHistory, workspace: workspace, weeklyReview: workspace.weeklyReview, updates: updates, models: models,
                                 theme: $theme, language: $language, speechLanguage: $speechLanguage,
                                 section: $settingsSection, onUseModel: finishModelConfiguration)
                } else if let assistantTaskID {
                    taskAssistantLayout(assistantTaskID, width: geometry.size.width - sidebarWidth)
                } else if showsRightPanel, !wide {
                    rightPanel
                } else {
                    taskPage
                    if showsRightPanel {
                        Divider()
                        rightPanel.frame(width: 350)
                    }
                }
            }
            .background(palette.paper)
        }
        .tint(palette.accent)
        .environment(\.desktopPalette, palette)
        .task(id: highlightedRecommendation) {
            guard highlightedRecommendation != nil else { return }
            try? await Task.sleep(for: .seconds(1))
            if !Task.isCancelled { highlightedRecommendation = nil }
        }
        .task(id: finishingToday?.record.id) {
            guard finishingToday != nil else { return }
            try? await Task.sleep(for: .milliseconds(500))
            if !Task.isCancelled { withAnimation(.easeOut(duration: 0.18)) { finishingToday = nil } }
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in
            workspace.refreshToday()
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSSystemTimeZoneDidChange)) { _ in
            workspace.refreshToday()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            workspace.refreshToday()
            workspace.reconcileReminders()
        }
        .onAppear { workspace.refreshToday() }
        .onDisappear {
            if workspace.editor?.isDirty == true, !confirmsNavigation, !isComposingText {
                _ = workspace.saveEditor(keepingOpen: true)
            }
            speech.cancel()
            conversation?.cancelRequest()
            workspace.cancelVoiceCreation(in: workspace.editor)
            if case .organizing = workspace.todayVoiceState { workspace.cancelTodayVoiceCreation() }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active {
                if recordingCreatesTask && (phase == .background || speech.phase == .recording || speech.phase == .finishing) {
                    speech.cancel()
                }
                if case .organizing = workspace.todayVoiceState { workspace.cancelTodayVoiceCreation() }
            }
        }
        .onChange(of: speech.phase) {
            if recordingCreatesTask && scenePhase != .active && speech.phase == .recording { speech.cancel() }
        }
        .onChange(of: workspace.taskDatasetID) {
            if recordingCreatesTask && workspace.taskDatasetID != voiceRecordingDatasetID { speech.cancel() }
        }
        .onChange(of: speech.finalTranscript) { _, text in
            guard let text, page == .today, workspace.editor == nil else { return }
            if recordingCreatesTask {
                guard scenePhase == .active, let voiceRecordingDatasetID,
                      workspace.taskDatasetID == voiceRecordingDatasetID else { return }
                if speech.finalTranscriptWasStopped {
                    createTaskFromVoice(text)
                } else {
                    todayVoiceNotice = "录音已结束。请重新开始并点「停止并创建」。"
                }
            } else {
                titleInput = titleInput.isEmpty ? text : titleInput + " " + text
                inputFocused = true
            }
        }
        .onChange(of: models.connectionRevision) {
            conversation?.synchronizeConnection()
            if models.hasActiveConfiguration {
                needsModelConfiguration = false
                intakeIssue = nil
            }
        }
        .onChange(of: titleInput) { _, _ in
            intakeIssue = nil
        }
        .onChange(of: workspace.tags.map(\.id)) {
            if case .tag = page, selectedTag == nil {
                page = .allTasks
            }
        }
        .sheet(isPresented: speechPanelPresented, onDismiss: {
            if !recordingCreatesTask { inputFocused = true }
        }) {
            SpeechRecordingPanel(speech: speech, language: recordingLanguage, accent: palette.accent,
                                 createsTask: recordingCreatesTask)
                .environment(\.desktopPalette, palette)
        }
        .sheet(isPresented: $configuresAssistantModel) {
            VStack(alignment: .leading, spacing: 15) {
                HStack {
                    Text("模型")
                        .font(.title2.weight(.semibold))
                    Spacer()
                    Button("完成") { configuresAssistantModel = false }
                        .buttonStyle(.borderedProminent)
                }
                ScrollView {
                    TaskModelSettingsView(models: models, onUse: { configuresAssistantModel = false })
                }
            }
            .padding(20)
            .frame(minWidth: 420, idealWidth: 535, minHeight: 320)
        }
    }

    private var listDeletionPresented: Binding<Bool> {
        Binding(get: { listDeletion != nil }, set: { if !$0 { listDeletion = nil } })
    }

    @ViewBuilder private var listDeletionActions: some View {
        Button("取消", role: .cancel) {}
        if let target = listDeletion {
            Button("删除任务", role: .destructive) {
                guard workspace.deleteListTask(target) else { return }
                restoreFocus(recordID: visibleTasks.first?.id)
            }
        }
    }

    private var listDeletionMessage: Text {
        Text("将从清单移除「\(listDeletion?.record.title ?? "")」。")
    }

    @ViewBuilder private var navigationActions: some View {
        if workspace.editor?.canSave == true {
            Button("保存并继续") {
                if let destination, saveCurrentTask() {
                    navigate(to: destination)
                }
                self.destination = nil
            }
        }
        Button("继续编辑", role: .cancel) { destination = nil }
        Button("放弃更改", role: .destructive) {
            if let destination { navigate(to: destination) }
            self.destination = nil
        }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Yohar Life")
                .font(.system(size: 23, weight: .semibold, design: .serif))
                .padding(.bottom, 20)
                .accessibilityAddTraits(.isHeader)
            navigationButton(page: .today) { Label("Today", systemImage: "sun.max") }
            navigationButton(page: .allTasks) { Label("全部任务", systemImage: "square.3.layers.3d") }
            Divider().overlay(palette.sidebarInk.opacity(0.26))
            Text("标签")
                .font(.caption.weight(.semibold))
                .foregroundStyle(palette.sidebarInk.opacity(0.72))
                .padding(.horizontal, 10)
            ScrollView {
                VStack(alignment: .leading, spacing: 1) {
                    ForEach(workspace.tags) { tag in
                        navigationButton(page: .tag(tag.id)) {
                            HStack(spacing: 8) {
                                Circle().fill(tag.color.tint).frame(width: 8, height: 8)
                                Text(verbatim: tag.name)
                            }
                        }
                    }
                }
            }
            Divider().overlay(palette.sidebarInk.opacity(0.26))
            navigationButton(page: .settings) { Label("设置", systemImage: "gearshape") }
                .keyboardShortcut(",", modifiers: .command)
        }
        .padding(.horizontal, 17)
        .padding(.vertical, 24)
        .frame(width: sidebarWidth)
        .foregroundStyle(palette.sidebarInk)
        .background(palette.sidebar)
    }

    private func navigationButton<Content: View>(
        page target: Page,
        @ViewBuilder label: () -> Content
    ) -> some View {
        Button {
            request(.page(target))
        } label: {
            label()
                .font(.body.weight(page == target ? .semibold : .regular))
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 10)
                .padding(.vertical, 9)
                .background(page == target ? palette.selection : .clear, in: .rect(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(page == target ? .isSelected : [])
    }

    private var taskPage: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                pageHeading
                    .font(.system(size: 46, weight: .regular, design: .serif))
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 12)
                if page == .today, let date = workspace.today.date() {
                    VStack(alignment: .trailing, spacing: 4) {
                        Text(date.formatted(.dateTime.month().day().weekday().locale(locale)))
                            .foregroundStyle(.secondary)
                        TodayWeatherButton()
                    }
                } else if page == .allTasks || selectedTag != nil {
                    Text("\(visibleTasks.count) 项")
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.bottom, 16)
            Divider()

            if let notice = workspace.notice {
                HStack {
                    Text(verbatim: notice)
                        .foregroundStyle(.secondary)
                    if workspace.needsRecovery {
                        Button("恢复上一版") { confirmsRecovery = true }
                            .alert("恢复上一版？", isPresented: $confirmsRecovery) {
                                Button("取消", role: .cancel) {}
                                Button("恢复") { workspace.restorePrevious() }
                            } message: {
                                Text("最近的修改可能丢失。将保留损坏的原件并校验附件。")
                            }
                    } else if !workspace.canEdit {
                        Button("重新读取") { workspace.reload() }
                    }
                }
                .padding(.vertical, 8)
            }
            if let reminderNotice = workspace.reminders?.notice {
                Text(verbatim: reminderNotice)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 6)
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if showsFirstTaskGuide {
                        firstTaskGuide
                    } else if workspace.canEdit {
                        taskListContent
                    }
                }
            }
            .frame(maxHeight: .infinity)
            .padding(.top, 8)

            if workspace.canUndo, workspace.editor == nil {
                Button("撤销上次操作") { workspace.undo() }
                    .keyboardShortcut("z", modifiers: .command)
                    .padding(.top, 12)
            }
            if page == .today && workspace.canEdit && !showsIntakePanel {
                todayVoiceFeedback
            }
            if page == .today && !showsFirstTaskGuide && workspace.canEdit && !showsIntakePanel {
                Group {
                    if let conversation, !conversation.canStartFromToday {
                        Button {
                            conversation.expanded = true
                        } label: {
                            Label("继续对话", systemImage: "bubble.left.and.bubble.right")
                        }
                        .disabled(workspace.editor != nil)
                    } else {
                        composer
                    }
                }
                .padding(.top, 12)
            }
        }
        .padding(24)
        .background(alignment: .top) {
            LinearGradient(
                colors: [palette.wash, .clear],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(height: 220)
        }
    }

    private var firstTaskGuide: some View {
        ContentUnavailableView {
            Label("添加第一项任务", systemImage: "checklist")
        } description: {
            Text("记下今天要做的一件事，保存后就能在 Today 看到它。")
        } actions: {
            newTaskButton
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("task.today.firstAdd")
            HStack(spacing: 8) {
                Button("助理", action: openMainAssistant)
                    .disabled(showsIntakePanel)
                    .accessibilityIdentifier("openFirstTaskAssistant")
                voiceCreateButton
            }
        }
        .frame(maxWidth: .infinity)
    }

    private var newTaskButton: some View {
        Button {
            workspace.beginManualTask(plannedOn: page == .today ? workspace.today : nil, tagID: selectedTag?.id)
        } label: {
            Label("新建任务", systemImage: "plus")
        }
        .disabled(workspace.editor != nil || showsIntakePanel)
        .focused($newTaskFocused)
    }

    @ViewBuilder private var taskListContent: some View {
        if page != .today {
            TextField("搜索标题或备注", text: $search)
                .textFieldStyle(.roundedBorder)
                .onChange(of: search) { _, _ in sortingTasks = false; listDrag = nil }
        }
        let pendingCount = visibleTasks.filter { $0.completedAt == nil }.count
        HStack {
            Text("待处理 \(pendingCount)")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .accessibilityAddTraits(.isHeader)
            Spacer()
            if page != .today, pendingCount > 0, query.isEmpty {
                Button(sortingTasks ? "完成排序" : "排序") {
                    sortingTasks.toggle()
                    listDrag = nil
                }
                .buttonStyle(.borderless)
                .accessibilityIdentifier("task.list.reorder")
            }
            newTaskButton
                .buttonStyle(.borderless)
                .accessibilityIdentifier("task.list.add")
        }
        if visibleTasks.isEmpty && finishingToday == nil {
            Text(query.isEmpty || page == .today ? emptyTaskList : "没有匹配的任务")
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 14)
        }
        if page == .today {
            ForEach(todayDisplayRows) { record in
                taskRow(record)
                    .transition(.opacity)
            }
            if !workspace.todayRecommendations.isEmpty || workspace.canUndoRecommendation {
                recommendationSection
            } else {
                focusSection
            }
            if !todayDisplayCompleted.isEmpty {
                DisclosureGroup(isExpanded: $completedExpanded) {
                    ForEach(todayDisplayCompleted) { record in
                        taskRow(record)
                    }
                } label: {
                    Text("今日已完成 · \(todayDisplayCompleted.count)")
                        .font(.headline)
                }
                .padding(.top, 20)
            }
        } else {
            ForEach(TaskWorkspace.ListGroup.allCases, id: \.self) { group in
                let rows = matches(in: group)
                if !rows.isEmpty {
                    Text(listGroupTitle(group))
                        .font(.headline)
                        .accessibilityAddTraits(.isHeader)
                        .padding(.top, 13)
                        .padding(.bottom, 4)
                    ForEach(rows) { row in
                        listTaskRow(row, group: group, rows: rows)
                    }
                }
            }
        }
    }

    private var todayDisplayRows: [TaskRecord] {
        var rows = workspace.todayTasks
        if let finishingToday, !rows.contains(where: { $0.id == finishingToday.record.id }) {
            rows.insert(finishingToday.record, at: min(finishingToday.index, rows.count))
        }
        return rows
    }

    private var todayDisplayCompleted: [TaskRecord] {
        workspace.completedToday.filter { $0.id != finishingToday?.record.id }
    }

    private func listGroupTitle(_ group: TaskWorkspace.ListGroup) -> LocalizedStringKey {
        switch group {
        case .overdue: "逾期"
        case .pending: "其他待办"
        case .future: "未来"
        case .completed: "已完成"
        }
    }

    @ViewBuilder private func listTaskRow(_ row: TaskRecord, group: TaskWorkspace.ListGroup, rows: [TaskRecord]) -> some View {
        let tagID = selectedTag?.id
        let ids = rows.map(\.id)
        if sortingTasks, group != .completed, let index = ids.firstIndex(of: row.id) {
            HStack(spacing: 8) {
                Image(systemName: "line.3.horizontal")
                    .foregroundStyle(.secondary)
                    .frame(width: 24, height: 25)
                    .help("拖动排序")
                    .onDrag {
                        listDrag = (row.id, group, tagID, ids)
                        return NSItemProvider(object: row.id.uuidString as NSString)
                    }
                    .accessibilityHidden(true)
                taskRow(row)
                Button {
                    _ = workspace.moveListTask(row.id, to: ids[index - 1], in: group, tagID: tagID, expectedIDs: ids)
                } label: {
                    Image(systemName: "chevron.up")
                }
                .help("上移")
                .accessibilityLabel("上移")
                .disabled(index == 0)
                Button {
                    _ = workspace.moveListTask(row.id, to: ids[index + 1], in: group, tagID: tagID, expectedIDs: ids)
                } label: {
                    Image(systemName: "chevron.down")
                }
                .help("下移")
                .accessibilityLabel("下移")
                .disabled(index == ids.count - 1)
            }
            .buttonStyle(.borderless)
            .onDrop(of: [UTType.plainText], isTargeted: nil) { providers in
                guard let listDrag, listDrag.group == group, listDrag.tagID == tagID,
                      let provider = providers.first else { return false }
                self.listDrag = nil
                _ = provider.loadObject(ofClass: NSString.self) { value, _ in
                    guard let value = value as? NSString, UUID(uuidString: value as String) == listDrag.id else { return }
                    Task { @MainActor in
                        guard sortingTasks, selectedTag?.id == tagID else { return }
                        _ = workspace.moveListTask(listDrag.id, to: row.id, in: group, tagID: tagID, expectedIDs: listDrag.expectedIDs)
                    }
                }
                return true
            }
        } else {
            taskRow(row)
                .contextMenu { listMenu(for: row) }
        }
    }

    @ViewBuilder private func listMenu(for row: TaskRecord) -> some View {
        if row.completedAt == nil {
            Button("提醒") { request(.task(row, opensReminder: true)) }
            if !row.isInToday(workspace.today) {
                Button("安排到今天") {
                    guard let target = workspace.listTarget(for: row) else { return }
                    _ = workspace.planListTaskToday(target)
                }
                .disabled(workspace.editor?.isDirty == true)
            }
        }
        Button("删除任务", role: .destructive) { listDeletion = workspace.listTarget(for: row) }
            .disabled(workspace.editor?.isDirty == true)
    }

    private var recommendationSection: some View {
        let recommendations = workspace.todayRecommendations
        return DisclosureGroup(isExpanded: $recommendationsExpanded) {
            ForEach(recommendations) { item in
                HStack(spacing: 12) {
                    Button {
                        request(.task(item.task))
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(verbatim: item.task.title)
                                .lineLimit(1)
                            Text(item.reason.label)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("task.today.openRecommendation")

                    Button {
                        if workspace.acceptRecommendation(item.id) {
                            highlightedRecommendation = item.id
                            restoreFocus(recordID: item.id)
                        }
                    } label: {
                        Image(systemName: "plus")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(palette.accent)
                            .frame(width: 28, height: 28)
                            .background(palette.accent.opacity(0.10), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .disabled(workspace.editor != nil)
                    .accessibilityLabel("加入 Today：\(item.task.title)")
                    .help("加入 Today")
                    .accessibilityIdentifier("task.today.acceptRecommendation")
                }
                .padding(.vertical, 7)
            }
            if workspace.canUndoRecommendation {
                Button("撤销加入 Today") { workspace.undoRecommendation() }
                    .buttonStyle(.borderless)
                    .disabled(workspace.editor != nil)
                    .accessibilityIdentifier("task.today.undoRecommendation")
            }
            focusSection
        } label: {
            Text("Today 推荐").font(.headline)
        }
        .padding(.top, 20)
    }

    @ViewBuilder private var focusSection: some View {
        if let memory = workspace.memory {
            HStack(alignment: .firstTextBaseline) {
                if let notice = memory.notice {
                    Text(verbatim: notice)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("更新近况") { showingFocusInput = true }
                    .buttonStyle(.borderless)
                    .popover(isPresented: $showingFocusInput) {
                        focusEditor(memory: memory)
                    }
            }
            .padding(.vertical, 6)
        }
    }

    private func focusEditor(memory: UserMemoryAgent) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            Text("更新你最近在关注的事")
                .font(.headline)
            TextField("例如：摄影展已经结束", text: $focusInput)
                .textFieldStyle(.roundedBorder)
            Text("这会替换当前近况，原话保存在本机。")
                .font(.caption)
                .foregroundStyle(.secondary)
            Button("确认近况") {
                if memory.updateFocus(focusInput) {
                    focusInput = ""
                    showingFocusInput = false
                }
            }
            .disabled(focusInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .padding(15)
        .frame(width: 310)
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField("告诉我你要做什么", text: $titleInput)
                .focused($inputFocused)
                .textFieldStyle(.plain)
                .onSubmit(sendTaskMessage)
                .disabled(speech.phase != .idle)

            if let notice = speech.notice {
                Text(verbatim: notice)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            if let intakeIssue {
                Text(intakeIssue)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 8) {
                Button(action: openMainAssistant) {
                    Label(conversation == nil ? "助理" : "继续对话", systemImage: "bubble.left.and.bubble.right")
                }
                .disabled(speech.phase != .idle)
                .accessibilityIdentifier("openMainAssistant")
                Spacer()
                composerButton("语音输入", systemImage: "mic.fill") {
                    startTodayRecording(createsTask: false)
                }
                .disabled(speech.phase != .idle)
                voiceCreateButton
                if models.hasActiveConfiguration && !needsModelConfiguration {
                    composerButton(intakeIssue == nil ? "发送" : "重试",
                                   systemImage: intakeIssue == nil ? "arrow.up" : "arrow.clockwise",
                                   prominent: true) {
                        sendTaskMessage()
                    }
                    .disabled(speech.phase != .idle
                              || titleInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                } else {
                    if speech.phase == .idle && !titleInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Button("直接记下来") { sendTaskMessage(capture: true) }
                    }
                    Button("配置模型", action: showModelSettings)
                        .buttonStyle(.borderedProminent)
                        .disabled(speech.phase != .idle)
                }
            }
        }
        .disabled(!workspace.canEdit || workspace.editor != nil)
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(palette.wash.opacity(0.35), in: .rect(cornerRadius: 14))
        .overlay {
            RoundedRectangle(cornerRadius: 14)
                .strokeBorder(inputFocused ? palette.accent.opacity(0.60) : palette.accent.opacity(0.20))
                .allowsHitTesting(false)
        }
    }

    private func composerButton(_ title: LocalizedStringKey, systemImage: String, prominent: Bool = false,
                                action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
        }
        .buttonStyle(ComposerControlStyle(accent: palette.accent, paper: palette.paper, prominent: prominent))
        .accessibilityLabel(title)
        .help(title)
    }

    private var voiceCreateButton: some View {
        Button {
            startTodayRecording(createsTask: true)
        } label: {
            Label("语音新建任务", systemImage: "mic.badge.plus")
                .lineLimit(1)
        }
        .disabled(speech.phase != .idle || todayVoiceBusy || showsIntakePanel)
        .accessibilityIdentifier("desktopTodayVoiceCreate")
    }

    private var todayVoiceBusy: Bool {
        switch workspace.todayVoiceState {
        case .organizing, .savePending: true
        default: false
        }
    }

    private func startTodayRecording(createsTask: Bool) {
        guard page == .today, workspace.canEdit, workspace.editor == nil, speech.phase == .idle else { return }
        if createsTask {
            guard !todayVoiceBusy else { return }
            guard models.hasActiveConfiguration else { showModelSettings(); return }
        }
        todayVoiceNotice = nil
        let language = speechLanguage.resolvedLanguage()
        recordingLanguage = language
        recordingCreatesTask = createsTask
        voiceRecordingDatasetID = createsTask ? workspace.taskDatasetID : nil
        speech.start(language: language)
    }

    private func createTaskFromVoice(_ source: String) {
        guard scenePhase == .active else { return }
        let revision = models.connectionRevision
        let timeZone = TimeZone.current
        workspace.startTodayVoiceCreation(source) { [models, weak workspace] text in
            guard let workspace else { throw CancellationError() }
            let model = try models.activeModel()
            let intake = TaskIntake(now: workspace.todayVoiceReference ?? .now, timeZone: timeZone)
            let task = try await intake.captureTask(text, using: model)
            guard models.connectionRevision == revision else { throw CloudTaskModelError.keyMissing }
            return task
        }
    }

    @ViewBuilder
    private var todayVoiceFeedback: some View {
        if let todayVoiceNotice {
            Text(todayVoiceNotice).font(.callout).foregroundStyle(.secondary)
        } else if showsFirstTaskGuide, let notice = speech.notice {
            Text(verbatim: notice).font(.callout).foregroundStyle(.secondary)
        }
        switch workspace.todayVoiceState {
        case .idle:
            EmptyView()
        case .organizing:
            HStack {
                if reduceMotion {
                    Image(systemName: "ellipsis").accessibilityHidden(true)
                } else {
                    ProgressView().controlSize(.small).accessibilityHidden(true)
                }
                Text("正在整理任务…")
                Spacer()
                Button("取消整理", action: workspace.cancelTodayVoiceCreation)
            }
            .font(.callout)
        case .retry(let source, let issue):
            VStack(alignment: .leading, spacing: 4) {
                Text(voiceIssueText(issue)).font(.callout).foregroundStyle(.secondary)
                Text(verbatim: source).font(.callout).lineLimit(2).textSelection(.enabled)
                HStack {
                    Button("重试整理") { createTaskFromVoice(source) }
                        .disabled(!models.hasActiveConfiguration || workspace.editor != nil)
                    Button("配置模型", action: showModelSettings)
                    Button("取消", action: workspace.cancelTodayVoiceCreation)
                }
            }
        case .savePending:
            HStack {
                Text("无法保存任务。编辑内容已保留，请重试。").font(.callout)
                Spacer()
                Button("重试保存", action: workspace.retryTodayVoiceSave).disabled(workspace.editor != nil)
                Button("取消", action: workspace.cancelTodayVoiceCreation)
            }
        case .created(let id):
            if let record = workspace.taskRecord(id) {
                HStack {
                    let expired = record.reminderAt.map { $0 <= .now } ?? false
                    let receipt: LocalizedStringKey = expired ? "已创建任务，提醒时间已过。" : "已保存「\(record.title)」。"
                    Label(receipt, systemImage: "checkmark.circle.fill")
                        .font(.callout)
                        .lineLimit(1)
                    Spacer()
                    Button("查看任务") { request(.task(record)) }
                    Button("关闭", action: workspace.cancelTodayVoiceCreation)
                }
                .accessibilityIdentifier("desktopTodayVoiceReceipt")
            }
        }
    }

    private func voiceIssueText(_ issue: TaskWorkspace.Editor.VoiceIssue) -> LocalizedStringKey {
        switch issue {
        case .unclear: "没能听清要创建哪一项任务，请再说一次。"
        case .configuration: "模型或密钥有变更，转写已保留。请检查模型设置。"
        case .quota: "模型额度或请求频率受限，转写已保留。"
        case .invalidResponse: "模型返回的任务内容无法读取，转写已保留。"
        case .requestFailed: "模型服务未接受整理请求，转写已保留。"
        case .network: "暂时无法连接模型，转写已保留。"
        }
    }

    private var speechPanelPresented: Binding<Bool> {
        Binding(get: { speech.phase != .idle }, set: { presented in
            if !presented && speech.phase != .idle { speech.cancel() }
        })
    }

    @ViewBuilder
    private var pageHeading: some View {
        if let tag = selectedTag {
            HStack(spacing: 12) {
                Circle().fill(tag.color.tint).frame(width: 13, height: 13)
                Text(verbatim: tag.name).lineLimit(1)
            }
            .accessibilityElement(children: .combine)
        } else {
            Text(page == .today ? "Today" : "全部任务")
        }
    }

    private var emptyTaskList: LocalizedStringKey {
        switch page {
        case .today: "今天暂无待办"
        case .allTasks: "暂无未完成任务"
        case .tag: "此标签暂无待办"
        case .settings: ""
        }
    }

    private func taskRow(_ record: TaskRecord) -> some View {
        let completing = finishingToday?.record.id == record.id
        let completed = record.completedAt != nil || completing
        let selected = record.id == workspace.editor?.record.id
        let tags = workspace.tags.filter { (record.tagIds ?? []).contains($0.id) }

        return VStack(spacing: 0) {
            HStack(spacing: 10) {
                Button {
                    let previousIndex = workspace.todayTasks.firstIndex { $0.id == record.id }
                    guard workspace.setCompleted(record, completed: !completed) else { return }
                    if !reduceMotion, !completed, let previousIndex, page == .today, let saved = workspace.taskRecord(record.id) {
                        withAnimation(.easeOut(duration: 0.18)) { finishingToday = (saved, previousIndex) }
                    }
                } label: {
                    Image(systemName: completed ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 18))
                        .foregroundStyle(completed ? palette.accent : .secondary)
                        .frame(width: 27, height: 27)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(completed ? "恢复待办：\(record.title)" : "完成任务：\(record.title)")
                .disabled(workspace.editor?.isDirty == true || completing || sortingTasks)

                Button {
                    request(.task(record))
                } label: {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(verbatim: record.title)
                            .strikethrough(completed)
                            .opacity(completing ? 0.55 : 1)
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 5) { rowDates(record); rowTags(tags) }
                            VStack(alignment: .leading, spacing: 4) { rowDates(record); rowTags(tags) }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .frame(minHeight: 32)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .focused($keyboardTask, equals: record.id)
                .accessibilityFocused($focusedTask, equals: record.id)
                .accessibilityAddTraits(selected ? .isSelected : [])
                if page != .today && !sortingTasks {
                    Menu { listMenu(for: record) } label: {
                        Image(systemName: "ellipsis")
                    }
                    .menuStyle(.borderlessButton)
                    .frame(width: 30)
                    .accessibilityLabel("任务操作")
                    .accessibilityIdentifier("task.list.rowActions")
                }
            }
            .padding(.horizontal, 5)
            .padding(.vertical, 5)
            .background(
                palette.accent.opacity(selected || highlightedRecommendation == record.id ? 0.1 : 0),
                in: .rect(cornerRadius: 7)
            )
            Divider()
        }
    }

    private func rowDates(_ record: TaskRecord) -> some View {
        HStack(spacing: 6) {
            if page != .today, record.completedAt == nil, let planned = record.plannedOn?.date() {
                Text("安排 \(planned.formatted(.dateTime.month().day().locale(locale)))")
            }
            if let due = record.dueOn?.date() {
                Text("截止 \(due.formatted(.dateTime.month().day().locale(locale)))")
            }
            if let reminder = record.reminderAt {
                let timestamp = reminder.formatted(.dateTime.month().day().hour().minute().locale(locale))
                Label {
                    Text(reminder.formatted(.dateTime.hour().minute().locale(locale)))
                } icon: {
                    Image(systemName: "alarm")
                }
                .accessibilityLabel("提醒：\(timestamp)")
                .help("提醒：\(timestamp)")
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }

    private func rowTags(_ tags: [TaskTag]) -> some View {
        HStack(spacing: 5) {
            ForEach(tags.prefix(2)) { tag in
                TaskTagChip(tag: tag)
            }
            if tags.count > 2 {
                Text("+\(tags.count - 2)").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private var rightPanel: some View {
        if let draft = workspace.editor {
            taskEditor(draft)
        } else if let conversation {
            if conversation.showsDraft, let draft = conversation.draft {
                taskEditor(draft)
            } else if conversation.showsDeadlineReview, let review = conversation.deadlineReview {
                deadlinePanel(review, in: conversation)
            } else {
                conversationPanel(conversation)
            }
        }
    }

    private func taskEditor(_ draft: TaskWorkspace.Editor) -> some View {
        let activeAssistant = assistantTaskID == draft.record.id
        return TaskEditor(
            draft: draft,
            workspace: workspace,
            models: models,
            accent: palette.accent,
            today: workspace.today,
            tags: workspace.tags,
            attachments: workspace.attachments,
            error: workspace.detailNotice ?? workspace.notice,
            reminderShortcut: $reminderShortcut,
            pausesAutosave: confirmsNavigation,
            openAssistant: draft.isNew ? nil : { requestTaskAssistant(for: draft) },
            showingAssistant: activeAssistant,
            saveAndContinue: !draft.isNew && opensAssistantAfterSaving,
            returnFocusToAssistant: $returnFocusToAssistant,
            backToConversation: draft.isNew && !draft.isManualNew ? { conversation?.returnToConversation() } : nil,
            configureModel: { configuresAssistantModel = true },
            delete: draft.isNew ? nil : { deleteTaskEditor(draft) },
            save: {
                if draft.isNew && !draft.isManualNew {
                    confirmNewTask(draft)
                } else {
                    saveTaskEditor(draft)
                }
            },
            cancel: {
                if draft.isNew && !draft.isManualNew {
                    endConversation()
                } else {
                    closeTaskEditor(draft)
                }
            }
        )
        .id(draft.record.id)
    }

    private func deleteTaskEditor(_ draft: TaskWorkspace.Editor) {
        let id = draft.record.id
        guard workspace.deleteEditor(draft) else { return }
        if assistantTaskID == id { assistantTaskID = nil }
        opensAssistantAfterSaving = false
        let row = visibleTasks.first ?? (page == .today ? workspace.completedToday.first : nil)
        restoreFocus(recordID: row?.id)
    }

    private func saveTaskEditor(_ draft: TaskWorkspace.Editor) {
        guard workspace.editor === draft, !isComposingText,
              workspace.saveEditor(keepingOpen: true) else { return }
        if opensAssistantAfterSaving { openTaskAssistant(draft.record.id) }
    }

    private func closeTaskEditor(_ draft: TaskWorkspace.Editor) {
        guard !isComposingText else { return }
        if draft.isDirty, !workspace.saveEditor(keepingOpen: true) { return }
        opensAssistantAfterSaving = false
        if assistantTaskID == draft.record.id { assistantTaskID = nil }
        workspace.editor = nil
        restoreFocus(recordID: draft.record.id)
    }

    private func requestTaskAssistant(for draft: TaskWorkspace.Editor) {
        guard workspace.editor === draft, !isComposingText else { return }
        if assistantTaskID == draft.record.id {
            closeTaskAssistant()
        } else {
            opensAssistantAfterSaving = true
            saveTaskEditor(draft)
        }
    }

    private func openTaskAssistant(_ id: UUID) {
        opensAssistantAfterSaving = false
        workspace.recoverTaskAssistant(id)
        assistantTaskID = id
    }

    private func closeTaskAssistant() {
        guard let id = assistantTaskID else { return }
        assistantTaskID = nil
        if workspace.taskRecord(id) != nil {
            returnFocusToAssistant = true
        } else {
            workspace.editor = nil
            restoreFocus(recordID: id)
        }
    }

    private func taskAssistantLayout(_ id: UUID, width: CGFloat) -> some View {
        let compact = width < 680
        let task = workspace.taskRecord(id)
        let thread = workspace.taskAssistant.thread(for: id)
        let read: ScopedTaskAssistantThread.ReadTask = { [workspace] in workspace.taskRecord(id) }
        let commit: ScopedTaskAssistantThread.Commit = { [workspace] command in
            try workspace.commitAssistantCommand(command)
        }
        return HStack(spacing: 0) {
            if let draft = workspace.editor {
                taskEditor(draft)
                    .frame(width: compact ? 0 : (width - 1) / 2)
                    .clipped()
                    .opacity(compact ? 0 : 1)
                    .accessibilityHidden(compact)
                    .disabled(compact)
            }
            Divider()
                .frame(width: compact ? 0 : 1)
                .opacity(compact ? 0 : 1)
            TaskScopedAssistantView(
                thread: thread,
                task: task,
                title: task?.title ?? workspace.editor?.original.title ?? "",
                compact: compact,
                needsModel: !models.hasActiveConfiguration,
                send: { text in
                    thread.send(text, task: read, model: scopedAssistantModel(), commit: commit)
                },
                retry: { thread.retry(task: read, model: scopedAssistantModel(), commit: commit) },
                saveSuggestion: { messageID in
                    thread.saveSuggestion(messageID, task: read, model: scopedAssistantModel(), commit: commit)
                },
                configure: { configuresAssistantModel = true },
                close: closeTaskAssistant
            )
            .id(id)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func scopedAssistantModel() -> TaskIntake.Model? {
        try? models.discussionModel()
    }

    private func conversationPanel(_ thread: MainTaskConversation) -> some View {
        let id = thread.actionID
        let canSend = models.hasActiveConfiguration
        let reply = Binding(get: { thread.reply }, set: { thread.reply = $0 })
        let retry: (() -> Void)? = thread.canRetry ? { thread.retry() } : nil
        let canConfigure = !canSend || thread.issue?.offersSettings == true
        let configure: (() -> Void)? = canConfigure ? { showModelSettings() } : nil
        let viewDraft: (() -> Void)? = thread.canViewDraft ? { thread.openDraft(for: id) } : nil
        let capture: (() -> Void)? = thread.canCapture ? { thread.openDraft(for: id, directly: true, locale: locale) } : nil
        let viewDeadline: (() -> Void)? = canSend && thread.deadlineReview != nil ? { thread.openDeadlineReview(for: id) } : nil
        return TaskConversationView(
            messages: thread.messages, quickReplies: thread.quickReplies, pending: thread.pending,
            issue: thread.issue?.text, reply: reply, canSend: canSend,
            remainingToday: workspace.todayTasks.count, receiptID: thread.latestSavedReceiptID,
            reviewSummary: thread.reviewSummary,
            send: sendConversationReply, choose: { thread.choose($0, for: id) },
            summarize: thread.summarizeToday, retry: retry, configure: configure,
            viewDraft: viewDraft, capture: capture, deadlineChoices: thread.deadlineChoices,
            chooseDeadline: { thread.chooseDeadlineTask($0, for: id) }, viewDeadline: viewDeadline,
            collapse: { thread.expanded = false }, end: { endConversation(clearInput: true) }
        )
    }

    private func deadlinePanel(_ review: MainTaskConversation.DeadlineReview, in thread: MainTaskConversation) -> some View {
        let day = Binding<Date>(
            get: { thread.deadlineReview?.day.date() ?? .now },
            set: { thread.updateDeadline(TaskDay($0), for: review.id) }
        )
        return MainAssistantDeadlineView(
            task: review.original, day: day, issue: thread.issue?.text,
            canConfirm: models.hasActiveConfiguration,
            back: thread.returnToConversation,
            confirm: {
                guard !isComposingText, thread.confirmDeadline(review.id) else { return }
                returnToTodayAfterSave()
            }
        )
        .id(review.id)
    }

    private func openMainAssistant() {
        guard page == .today, workspace.editor == nil, speech.phase == .idle else { return }
        if let conversation {
            conversation.expanded = true
        } else {
            let thread = MainTaskConversation(workspace: workspace, models: models)
            thread.reply = titleInput
            conversation = thread
        }
    }

    private func sendTaskMessage() {
        sendTaskMessage(capture: false)
    }

    private func sendTaskMessage(capture: Bool) {
        guard page == .today, workspace.canEdit, workspace.editor == nil, !showsIntakePanel,
              conversation?.canStartFromToday != false,
              speech.phase == .idle, !isComposingText else { return }
        let message = titleInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !message.isEmpty else { return }
        if !capture && !models.hasActiveConfiguration {
            models.refreshKeyStatus()
            guard models.hasActiveConfiguration else {
                needsModelConfiguration = true
                intakeIssue = "请配置可用的模型，已保留原文。"
                return
            }
        }
        let thread = conversation ?? MainTaskConversation(workspace: workspace, models: models)
        intakeIssue = nil
        conversation = thread
        thread.expanded = true
        if capture {
            thread.startManualDraft(message)
        } else {
            thread.send(message)
        }
    }

    private func sendConversationReply(_ source: String) {
        guard showsIntakePanel, !isComposingText, let conversation else { return }
        if conversation.send(source) { conversation.reply = "" }
    }

    private func confirmNewTask(_ draft: TaskWorkspace.Editor) {
        guard showsIntakePanel, !isComposingText, conversation?.confirm(draft) == true else { return }
        returnToTodayAfterSave()
    }

    private func returnToTodayAfterSave() {
        conversation?.expanded = false
        titleInput = ""
        restoreFocus(recordID: nil)
    }

    private func endConversation(clearInput: Bool = false) {
        conversation?.cancelRequest()
        conversation = nil
        if clearInput { titleInput = "" }
        restoreFocus(recordID: nil)
    }

    private func showModelSettings() {
        speech.cancel()
        returnsFromModelSettings = page == .today
        conversation?.expanded = false
        settingsSection = .model
        page = .settings
    }

    private func finishModelConfiguration() {
        guard returnsFromModelSettings, page == .settings else { return }
        returnsFromModelSettings = false
        conversation?.synchronizeConnection()
        page = .today
        if let conversation {
            conversation.expanded = true
        } else {
            restoreFocus(recordID: nil)
        }
    }

    private func request(_ target: Destination) {
        if case .task(let record, let opensReminder) = target, record.id == workspace.editor?.record.id {
            if opensReminder { reminderShortcut = record.id }
            return
        }
        if case .page(let next) = target, next == page { return }
        guard !isComposingText else { return }
        if workspace.editor?.isDirty == true, !saveCurrentTask() {
            destination = target
            confirmsNavigation = true
            return
        }
        navigate(to: target)
    }

    private func saveCurrentTask() -> Bool {
        guard !isComposingText else { return false }
        return workspace.saveEditor()
    }

    private var isComposingText: Bool {
        (NSApp.keyWindow?.firstResponder as? NSTextView)?.hasMarkedText() == true
    }

    private func navigate(to target: Destination) {
        returnsFromModelSettings = false
        speech.cancel()
        assistantTaskID = nil
        opensAssistantAfterSaving = false
        returnFocusToAssistant = false
        conversation?.expanded = false
        workspace.editor = nil
        reminderShortcut = nil
        sortingTasks = false
        listDrag = nil
        switch target {
        case .page(let next):
            if next == .settings { settingsSection = .history }
            if next == .today {
                needsModelConfiguration = false
                intakeIssue = nil
            }
            page = next
            restoreFocus(recordID: nil)
        case .task(let record, let opensReminder):
            let datasetID = workspace.taskDatasetID
            workspace.reload()
            if workspace.taskDatasetID == datasetID, let current = workspace.taskRecord(record.id) {
                workspace.beginEditing(current)
                if opensReminder { reminderShortcut = record.id }
            }
        }
    }

    private func restoreFocus(recordID: UUID?) {
        let rows = page == .today ? visibleTasks + workspace.completedToday : visibleTasks
        if let recordID, rows.contains(where: { $0.id == recordID }) {
            keyboardTask = recordID
            focusedTask = recordID
        } else if page == .today && !showsFirstTaskGuide {
            inputFocused = true
        } else if page != .settings {
            newTaskFocused = true
        }
    }
}

private struct ComposerControlStyle: ButtonStyle {
    let accent: Color
    let paper: Color
    let prominent: Bool
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(isEnabled ? (prominent ? paper : accent) : accent.opacity(0.40))
            .frame(width: 36, height: 36)
            .background(accent.opacity(isEnabled ? (prominent ? 1 : 0.13) : 0.08), in: Circle())
            .contentShape(Circle())
            .opacity(configuration.isPressed ? 0.75 : 1)
    }
}

private extension TodayRecommendation.Reason {
    var label: LocalizedStringKey {
        switch self {
        case .legalReview(tomorrow: true): "明天到期，今天交给法务可留出审核时间。"
        case .legalReview(tomorrow: false): "今天交给法务可留出审核时间。"
        case .handoff(tomorrow: true): "明天到期，今天推进可给对方留出处理时间。"
        case .handoff(tomorrow: false): "今天推进可给对方留出处理时间。"
        case .dueTomorrow: "明天到期，今天可以先推进。"
        case .important: "已标记为重要，今天可以优先推进。"
        case .urgent: "已标记为紧急，今天可以优先处理。"
        case .previouslyPlanned: "之前安排过，尚未完成。"
        case .memory(keyword: let keyword): "与你近期关注的「\(keyword)」有关。"
        }
    }
}
