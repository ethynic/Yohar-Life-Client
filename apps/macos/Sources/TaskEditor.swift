import SwiftUI
import UniformTypeIdentifiers
import QuickLook

struct TaskEditor: View {
    @Bindable var draft: TaskWorkspace.Editor
    let workspace: TaskWorkspace
    let models: TaskModelSettings
    let accent: Color
    let today: TaskDay
    let tags: [TaskTag]
    let attachments: [TaskAttachment]
    let error: String?
    @Binding var reminderShortcut: UUID?
    let pausesAutosave: Bool
    let openAssistant: (() -> Void)?
    let showingAssistant: Bool
    let saveAndContinue: Bool
    @Binding var returnFocusToAssistant: Bool
    let backToConversation: (() -> Void)?
    let configureModel: () -> Void
    let delete: (() -> Void)?
    let save: () -> Void
    let cancel: () -> Void
    @FocusState private var titleFocused: Bool
    @FocusState private var assistantFocused: Bool
    @FocusState private var tagFocused: Bool
    @State private var tagName = ""
    @State private var confirmsDeletion = false
    @State private var confirmsDiscard = false
    @State private var validatesTitle = false
    @State private var speech = SpeechInput()
    @State private var recordingLanguage: SpeechInput.Language = .mandarin
    @State private var earlyTranscript: String?
    @AppStorage("speechInputLanguage") private var speechLanguage: SpeechLanguagePreference = .system
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pickingAttachments = false
    @State private var attachmentError: LocalizedStringKey?
    @State private var attachmentPreview: URL?
    @State private var choosingReminder = false
    @State private var proposedReminderDate = Date.now
    @Environment(\.locale) private var locale

    private var supportsAutosave: Bool { !draft.isNew || draft.isManualNew }

    private struct AutosaveInput: Equatable {
        let editID: UUID
        let available: Bool
    }

    private var autosaveInput: AutosaveInput {
        AutosaveInput(editID: draft.editID, available: supportsAutosave && draft.isDirty && draft.canSave
            && !draft.isOrganizingVoice && !draft.voiceState.isSavePending && !speechPanelPresented.wrappedValue
            && !choosingReminder && !confirmsDiscard && !confirmsDeletion && !pausesAutosave && !workspace.detailConflicted
            && workspace.editor === draft)
    }

    private var primaryAction: LocalizedStringKey? {
        if !supportsAutosave { return "确认添加" }
        if draft.voiceState.isSavePending { return nil }
        if saveAndContinue { return "保存并继续" }
        if draft.canSave, workspace.detailNotice != nil, !workspace.detailConflicted {
            return "重试保存"
        }
        return nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text(draft.isManualNew ? "新建任务" : draft.isNew ? "确认任务" : "任务详情")
                    .font(.title2.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                if let backToConversation {
                    Button("返回对话", action: backToConversation).buttonStyle(.borderless)
                }
                if supportsAutosave && (draft.isDirty || workspace.detailConflicted) {
                    Button(workspace.detailConflicted ? "重新读取" : "放弃更改") { confirmsDiscard = true }
                        .buttonStyle(.borderless)
                        .accessibilityIdentifier("task.detail.discard")
                }
                if delete != nil {
                    Button(role: .destructive) { confirmsDeletion = true } label: {
                        Image(systemName: "trash")
                    }
                    .foregroundStyle(.red)
                    .help("删除任务")
                    .accessibilityLabel("删除任务")
                    .accessibilityIdentifier("taskDetailDelete")
                }
            }
            if case .created = draft.voiceState {
                Label("已创建任务", systemImage: "checkmark.circle.fill")
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(accent)
                    .accessibilityIdentifier("taskDetailVoiceCreated")
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    VStack(alignment: .leading, spacing: 5) {
                        TextField("输入标题", text: $draft.record.title, axis: .vertical)
                            .font(.title2.weight(.semibold))
                            .textFieldStyle(.plain)
                            .focused($titleFocused)
                            .accessibilityLabel("任务标题")
                            .accessibilityIdentifier("taskTitle")
                        Divider()
                        if draft.exceedsTitleLimit {
                            Text("标题最多 20 个字。")
                                .font(.caption)
                                .foregroundStyle(.red)
                        } else if validatesTitle && draft.trimmedTitle.isEmpty {
                            Text("请输入任务标题后再保存。")
                                .font(.caption)
                                .foregroundStyle(.red)
                        }
                    }

                    if draft.record.dueOn != nil {
                        HStack {
                            DatePicker("截止日期", selection: dueDate, displayedComponents: .date)
                            Button {
                                draft.record.dueOn = nil
                            } label: {
                                Image(systemName: "xmark.circle")
                            }
                            .accessibilityLabel("清除截止日期")
                        }
                    } else {
                        Button {
                            draft.record.dueOn = today
                        } label: {
                            Label("添加截止日期", systemImage: "calendar")
                        }
                    }

                    if backToConversation != nil {
                        plannedDateField
                    } else if draft.record.dueOn != today {
                        let planned = draft.record.plannedOn == today
                        Button {
                            draft.record.plannedOn = planned ? nil : today
                        } label: {
                            Label(
                                planned ? "从 Today 移出" : "安排到 Today",
                                systemImage: planned ? "sun.max.fill" : "sun.max"
                            )
                        }
                        .tint(planned ? .orange : .accentColor)
                    }

                    reminderField
                    if supportsAutosave { reminderStatus }

                    tagFields

                    notesField
                    attachmentFields
                }
                .padding(2)
            }

            if let error {
                Text(verbatim: error)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("taskDetailNotice")
            }
            if supportsAutosave, error == nil {
                if autosaveInput.available {
                    Text("自动保存中…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("task.detail.autosaveStatus")
                } else if !draft.isDirty && draft.savedEdit {
                    Label("已保存任务", systemImage: "checkmark.circle")
                        .font(.caption)
                        .foregroundStyle(accent)
                        .accessibilityIdentifier("task.detail.autosaveStatus")
                }
            }
            if draft.isManualNew {
                voiceEntry
            }

            HStack {
                if let openAssistant {
                    Button(action: openAssistant) {
                        Image(systemName: showingAssistant ? "lightbulb.fill" : "lightbulb")
                            .font(.system(size: 17, weight: .medium))
                            .foregroundStyle(.tint)
                            .frame(width: 34, height: 30)
                            .background(.tint.opacity(0.1), in: RoundedRectangle(cornerRadius: 7))
                            .shadow(color: .accentColor.opacity(0.27), radius: 4)
                    }
                    .buttonStyle(.plain)
                    .focused($assistantFocused)
                    .help("聊聊这个任务")
                    .accessibilityLabel("聊聊这个任务")
                    .accessibilityIdentifier("talkAboutTask")
                }
                Spacer()
                Button(supportsAutosave ? "关闭" : "取消") {
                    validatesTitle = true
                    cancel()
                }
                .keyboardShortcut(.cancelAction)
                .accessibilityIdentifier("task.detail.close")
                if let primaryAction {
                    Button(primaryAction) {
                        validatesTitle = true
                        save()
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!draft.canSave)
                    .accessibilityIdentifier("taskDetailSave")
                }
                if supportsAutosave {
                    Button("保存") {
                        validatesTitle = true
                        save()
                    }
                        .keyboardShortcut("s", modifiers: .command)
                        .frame(width: 0, height: 0)
                        .opacity(0)
                        .accessibilityHidden(true)
                    Button("保存") {
                        validatesTitle = true
                        save()
                    }
                    .keyboardShortcut(.return, modifiers: .command)
                    .frame(width: 0, height: 0)
                    .opacity(0)
                    .accessibilityHidden(true)
                }
            }
        }
        .padding(20)
        .task(id: autosaveInput) {
            guard autosaveInput.available else { return }
            try? await Task.sleep(for: .milliseconds(650))
            while !Task.isCancelled && isComposingText {
                try? await Task.sleep(for: .milliseconds(100))
            }
            guard !Task.isCancelled, autosaveInput.available, workspace.editor === draft else { return }
            _ = workspace.saveEditor(keepingOpen: true)
        }
        .onChange(of: reminderShortcut, initial: true) {
            guard reminderShortcut == draft.record.id else { return }
            openReminder()
            reminderShortcut = nil
        }
        .onAppear {
            if returnFocusToAssistant {
                focusAssistantEntry()
            } else if !showingAssistant {
                titleFocused = true
            }
        }
        .onChange(of: returnFocusToAssistant) { _, shouldFocus in
            if shouldFocus { focusAssistantEntry() }
        }
        .alert("删除这项任务？", isPresented: $confirmsDeletion) {
            Button("取消", role: .cancel) {}
            Button("删除任务", role: .destructive) { delete?() }
        } message: {
            Text("将从清单移除「\(draft.original.title)」。")
        }
        .alert(workspace.detailConflicted ? "重新读取已保存版本？" : "放弃尚未保存的更改？",
               isPresented: $confirmsDiscard) {
            Button("继续编辑", role: .cancel) {}
            Button(workspace.detailConflicted ? "重新读取" : "放弃更改", role: .destructive) {
                workspace.discardEditorChanges()
            }
        } message: {
            Text("上次成功保存的版本会保留。")
        }
        .sheet(isPresented: speechPanelPresented, onDismiss: { titleFocused = true }) {
            SpeechRecordingPanel(speech: speech, language: recordingLanguage, accent: accent)
        }
        .onChange(of: speech.finalTranscript) { _, transcript in
            guard let transcript, draft.isManualNew else { return }
            if speech.finalTranscriptWasStopped {
                organizeVoice(transcript)
            } else {
                earlyTranscript = transcript
            }
        }
        .onChange(of: models.connectionRevision) { _, _ in
            if draft.isManualNew {
                if speech.phase != .idle { speech.cancel() }
                workspace.voiceConfigurationChanged(in: draft)
            }
        }
        .quickLookPreview($attachmentPreview)
        .onChange(of: attachmentPreview) { old, _ in
            if let old { try? FileManager.default.removeItem(at: old.deletingLastPathComponent()) }
        }
        .onDisappear {
            speech.cancel()
            if let attachmentPreview {
                try? FileManager.default.removeItem(at: attachmentPreview.deletingLastPathComponent())
            }
        }
        .fileImporter(isPresented: $pickingAttachments, allowedContentTypes: [.data], allowsMultipleSelection: true) {
            do {
                try draft.addAttachments($0.get())
                attachmentError = nil
            } catch {
                attachmentError = "无法读取所选附件。"
            }
        }
    }

    private func focusAssistantEntry() {
        guard openAssistant != nil else { return }
        titleFocused = false
        assistantFocused = true
        returnFocusToAssistant = false
    }

    private var notesField: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("备注")
                .font(.subheadline)
            ZStack(alignment: .topLeading) {
                TextEditor(text: $draft.record.notes)
                    .font(.body)
                    .scrollContentBackground(.hidden)
                    .frame(minHeight: 96)
                    .padding(4)
                    .accessibilityLabel("备注")
                    .accessibilityIdentifier("taskDetailNotes")
                if draft.record.notes.isEmpty {
                    Text("写下材料、步骤或需要注意的细节")
                        .font(.body)
                        .foregroundStyle(.secondary)
                        .padding(.leading, 9)
                        .padding(.top, 9)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .background(.background, in: RoundedRectangle(cornerRadius: 5))
            .overlay { RoundedRectangle(cornerRadius: 5).strokeBorder(.quaternary).allowsHitTesting(false) }
        }
    }

    private var tagFields: some View {
        let ids = draft.record.tagIds ?? []
        let available = tags + draft.newTags
        let unselected = available.filter { !ids.contains($0.id) }
        return VStack(alignment: .leading, spacing: 8) {
            Text("已选标签").font(.subheadline)
            TaskTagWrap {
                tagChips(available.filter { ids.contains($0.id) }, selected: true)
                tagEntry
            }
            Text("可选标签").font(.subheadline)
            if unselected.isEmpty {
                Text("全部标签已选").font(.caption).foregroundStyle(.secondary)
            } else {
                TaskTagWrap { tagChips(unselected, selected: false) }
            }
        }
    }

    private var tagEntry: some View {
        HStack(spacing: 3) {
            TextField("标签名称", text: $tagName)
                .font(.callout)
                .textFieldStyle(.plain)
                .frame(width: 76)
                .focused($tagFocused)
                .onSubmit(addTag)
                .accessibilityLabel("新标签名称")
                .accessibilityIdentifier("taskDetailTagName")
            Button(action: addTag) {
                Image(systemName: "plus")
                    .frame(width: 24, height: 23)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .foregroundStyle(accent)
            .disabled(tagName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            .accessibilityLabel("添加标签")
        }
        .padding(.leading, 8)
        .background(accent.opacity(0.09), in: Capsule())
    }

    private func addTag() {
        guard !isComposingText, !tagName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
            draft.addTag(name: tagName, available: tags)
        }
        tagName = ""
        tagFocused = true
    }

    private func tagChips(_ tags: [TaskTag], selected: Bool) -> some View {
        ForEach(tags) { tag in
            Button {
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
                    draft.toggleTag(tag)
                }
            } label: {
                TaskTagChip(tag: tag, selected: selected)
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(selected ? .isSelected : [])
        }
    }

    private var speechPanelPresented: Binding<Bool> {
        Binding(get: { speech.phase != .idle }, set: { presented in
            if !presented && speech.phase != .idle { speech.cancel() }
        })
    }

    private var isComposingText: Bool {
        (NSApp.keyWindow?.firstResponder as? NSTextView)?.hasMarkedText() == true
    }

    private var voiceEntry: some View {
        VStack(alignment: .leading, spacing: 7) {
            if let notice = speech.notice {
                Text(verbatim: notice).font(.callout).foregroundStyle(.secondary)
            }
            switch draft.voiceState {
            case .organizing:
                HStack {
                    ProgressView().controlSize(.small)
                    Text("正在整理任务…").accessibilityIdentifier("taskDetailVoiceOrganizing")
                    Spacer()
                    Button("取消整理") { workspace.cancelVoiceCreation(in: draft) }
                }
            case .savePending:
                HStack {
                    Spacer()
                    Button("重试保存") {
                        guard !isComposingText else { return }
                        workspace.retryVoiceSave(in: draft)
                    }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("taskDetailVoiceRetrySave")
                }
            case .retry(let source, let issue):
                Text(voiceIssueText(issue)).font(.callout).foregroundStyle(.secondary)
                HStack {
                    if models.hasActiveConfiguration, issue != .unclear {
                        Button("重试整理") { organizeVoice(source) }
                            .accessibilityIdentifier("taskDetailVoiceRetry")
                    }
                    if issue == .configuration, models.hasActiveConfiguration {
                        Button("检查模型设置", action: configureModel)
                    }
                    Spacer()
                    voiceButton
                }
            case .idle:
                HStack {
                    if let earlyTranscript, models.hasActiveConfiguration {
                        Button("使用转写创建任务") { organizeVoice(earlyTranscript) }
                    }
                    Spacer()
                    voiceButton
                }
            case .created:
                EmptyView()
            }
        }
    }

    private var voiceButton: some View {
        Group {
            if models.hasActiveConfiguration {
                Button {
                    earlyTranscript = nil
                    let language = speechLanguage.resolvedLanguage()
                    recordingLanguage = language
                    speech.start(language: language)
                } label: {
                    Label("说话并创建任务", systemImage: "mic")
                }
                .accessibilityIdentifier("taskDetailVoiceEntry")
            } else {
                Button("配置模型", action: configureModel)
                    .accessibilityIdentifier("taskDetailVoiceConfigure")
            }
        }
    }

    private func organizeVoice(_ source: String) {
        earlyTranscript = nil
        let revision = models.connectionRevision
        do {
            let model = try models.activeModel()
            workspace.startVoiceCreation(source, in: draft) { source in
                let task = try await TaskIntake(now: .now).captureTask(source, using: model)
                while isComposingText {
                    try await Task.sleep(for: .milliseconds(50))
                }
                guard models.connectionRevision == revision else { throw CloudTaskModelError.keyMissing }
                return task
            }
        } catch {
            workspace.voiceConnectionFailed(source, in: draft, error: error)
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

    private var attachmentFields: some View {
        let ids = draft.record.attachmentIds ?? []
        return VStack(alignment: .leading, spacing: 8) {
            Text("附件").font(.subheadline)
            ForEach(attachments.filter { ids.contains($0.id) }) { attachment in
                attachmentRow(id: attachment.id, name: attachment.originalFileName, byteCount: attachment.byteCount) {
                    try workspace.prepareAttachmentPreview(attachment)
                }
            }
            ForEach(draft.pendingAttachments) { attachment in
                attachmentRow(id: attachment.id, name: attachment.fileName, byteCount: attachment.byteCount) {
                    try workspace.prepareAttachmentPreview(attachment)
                }
            }
            Button {
                pickingAttachments = true
            } label: {
                Label("添加附件", systemImage: "paperclip")
            }
            if let attachmentError {
                Text(attachmentError)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func attachmentRow(id: UUID, name: String, byteCount: Int64, preview: @escaping () throws -> URL) -> some View {
        HStack {
            Button {
                do {
                    attachmentPreview = try preview()
                    attachmentError = nil
                } catch {
                    attachmentError = "无法预览附件。"
                }
            } label: {
                Text(verbatim: name)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("预览附件：\(name)")
            Spacer()
            Text(ByteCountFormatter.string(fromByteCount: byteCount, countStyle: .file))
                .foregroundStyle(.secondary)
            Button {
                draft.removeAttachment(id)
            } label: {
                Image(systemName: "xmark.circle")
            }
            .accessibilityLabel("移除附件：\(name)")
        }
    }

    @ViewBuilder
    private var plannedDateField: some View {
        if draft.record.plannedOn != nil {
            HStack {
                DatePicker("安排日期", selection: Binding(
                    get: { draft.record.plannedOn?.date() ?? .now },
                    set: { draft.record.plannedOn = TaskDay($0) }
                ), displayedComponents: .date)
                .accessibilityIdentifier("mainAssistantPlannedDate")
                Button {
                    draft.record.plannedOn = nil
                } label: {
                    Image(systemName: "xmark.circle")
                }
                .accessibilityLabel("清除安排日期")
            }
        } else {
            Button {
                draft.record.plannedOn = today
            } label: {
                Label("添加安排日期", systemImage: "calendar")
            }
        }
    }

    private var dueDate: Binding<Date> {
        Binding(
            get: { draft.record.dueOn?.date() ?? .now },
            set: { draft.record.dueOn = TaskDay($0) }
        )
    }

    private func openReminder() {
        proposedReminderDate = draft.record.reminderAt ?? Date.now.addingTimeInterval(3600)
        choosingReminder = true
    }

    private func saveReminder(_ date: Date?) {
        guard !isComposingText else { return }
        draft.confirmReminder(date)
        choosingReminder = false
        if supportsAutosave {
            validatesTitle = true
            _ = workspace.saveEditor(keepingOpen: true)
        }
    }

    private var reminderField: some View {
        let reminder = draft.record.reminderAt
        let caption = reminder?.formatted(.dateTime.month().day().hour().minute().locale(locale))
        return Button(action: openReminder) {
            Label {
                if let caption {
                    Text(verbatim: caption)
                } else {
                    Text("添加提醒")
                }
            } icon: {
                Image(systemName: reminder == nil ? "alarm" : "alarm.fill")
            }
        }
        .accessibilityLabel(reminder == nil ? "添加提醒" : "编辑提醒")
        .accessibilityValue(caption ?? "")
        .accessibilityIdentifier("task.detail.reminder")
        .popover(isPresented: $choosingReminder) {
            VStack(alignment: .leading, spacing: 14) {
                DatePicker("提醒时间", selection: $proposedReminderDate, displayedComponents: [.date, .hourAndMinute])
                    .accessibilityIdentifier("task.detail.schedule.reminderPicker")
                HStack {
                    if reminder != nil {
                        Button("清除提醒") { saveReminder(nil) }
                            .accessibilityIdentifier("task.detail.schedule.clear")
                    }
                    Spacer()
                    Button("取消") { choosingReminder = false }
                        .accessibilityIdentifier("task.detail.schedule.cancel")
                    Button(supportsAutosave ? "完成" : "确认提醒") {
                        let minute = Calendar.current.dateInterval(of: .minute, for: proposedReminderDate)?.start
                            ?? proposedReminderDate
                        saveReminder(minute)
                    }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("task.detail.schedule.done")
                }
            }
            .padding(15)
            .frame(minWidth: 300)
        }
    }

    private var reminderStatus: some View {
        TimelineView(.periodic(from: .now, by: 15)) { timeline in
            if let delivery = workspace.reminderDelivery(for: draft, now: timeline.date) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(verbatim: delivery.message(locale: locale))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("task.detail.reminderStatus")
                    if delivery.canRetry {
                        Button("重试提醒") { workspace.retryReminder(for: draft) }
                            .buttonStyle(.borderless)
                            .disabled(draft.isDirty)
                            .accessibilityIdentifier("task.detail.retryReminder")
                    }
                    if delivery == .permissionRequired {
                        Button("通知设置") {
                            if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") {
                                NSWorkspace.shared.open(url)
                            }
                        }
                        .buttonStyle(.borderless)
                        .accessibilityIdentifier("task.detail.notificationSettings")
                    }
                }
            }
        }
    }
}
