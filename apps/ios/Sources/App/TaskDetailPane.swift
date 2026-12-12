import Accessibility
import CoreTransferable
import PhotosUI
import QuickLook
import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct TaskDetailPane: View {
    private enum Field: String {
        case title, notes
        case tag = "tagName"
    }

    private enum Schedule: String, Identifiable {
        case deadline, reminder
        var id: Self { self }
        var title: LocalizedStringKey { self == .deadline ? "截止日" : "提醒" }
        var symbol: String { self == .deadline ? "calendar" : "bell" }
    }

    let workspace: Workspace
    let detail: WorkspaceTaskDetail
    let split: Bool
    let palette: WorkspacePalette
    let visible: Bool
    @Binding var reminderRequest: UUID?
    let configureModel: () -> Void

    @Environment(\.locale) private var locale
    @Environment(\.openURL) private var openURL
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var tagMovement
    @State private var tagName = ""
    @State private var editingSchedule: Schedule?
    @State private var pendingSchedule = Date.now
    @State private var scheduleIsPast = false
    @State private var choosingFiles = false
    @State private var choosingPhotos = false
    @State private var photos: [PhotosPickerItem] = []
    @State private var photoImport: Task<Void, Never>?
    @State private var importingPhotos = false
    @State private var attachmentPreview: URL?
    @State private var attachmentError: String?
    @State private var confirmsDeletion = false
    @State private var confirmsReload = false
    @State private var confirmsDiscard = false
    @State private var isRecording = false
    @State private var focusedField: Field?
    @State private var composingField: Field?
    @ScaledMetric(relativeTo: .callout) private var tagNameWidth: CGFloat = 84

    var body: some View {
        VStack(spacing: 0) {
            header.modifier(VoiceBackgroundTreatment(active: isRecording))
            Rectangle().fill(palette.line).frame(height: 1).accessibilityHidden(true)
            ScrollViewReader { scroll in
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        if let error = workspace.taskDetailSaveError {
                            Text(verbatim: error)
                                .font(.footnote).foregroundStyle(.red)
                                .accessibilityIdentifier("task.detail.saveError")
                            if workspace.taskDetailNeedsReload {
                                Button(detail.taskID == nil ? "读取最新任务库" : "读取最新任务") {
                                    if detail.taskID == nil {
                                        workspace.reloadTaskDetail()
                                    } else {
                                        confirmsReload = true
                                    }
                                }
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(palette.accent)
                                .accessibilityIdentifier("task.detail.reload")
                            } else if workspace.taskDetailSaveState == .failed && workspace.taskDetailHasEdits {
                                Button("重试保存") { workspace.saveCurrentTaskDetail() }
                                    .font(.footnote.weight(.semibold))
                                    .frame(minHeight: 44)
                                    .foregroundStyle(palette.accent)
                                    .accessibilityIdentifier("task.detail.retrySave")
                            }
                        }
                        TimelineView(.periodic(from: .now, by: 15)) { _ in reminderFeedback }
                            .id("reminder-feedback")
                        if detail.createdFromVoice && !workspace.taskDetailHasEdits && workspace.taskDetailReminderDelivery == nil {
                            Label("已创建任务", systemImage: "checkmark.circle.fill")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(palette.accent)
                                .accessibilityIdentifier("task.detail.voiceCreated")
                        }
                        titleCard.id("title")
                        notesCard
                        scheduleCard
                        tagsCard
                        attachmentsCard
                        suggestions
                    }
                    .padding(14)
                }
                .scrollDismissesKeyboard(.interactively)
                .onChange(of: workspace.taskDetailValidationRequest) { _, request in
                    guard request != nil, !isRecording else { return }
                    if workspace.taskTitleIsMissing || workspace.taskTitleIsTooLong {
                        scroll.scrollTo("title", anchor: .top)
                        focusedField = .title
                    } else if workspace.taskReminderIsPast {
                        scroll.scrollTo("reminder-feedback", anchor: .top)
                    }
                }
            }
            .modifier(VoiceBackgroundTreatment(active: isRecording))
            if detail.taskID != nil && focusedField == nil && !isRecording { footer }
            if detail.openedAsNew && !detail.createdFromVoice {
                NewTaskVoiceEntry(workspace: workspace, detailID: detail.id, palette: palette, visible: visible,
                                  formKeyboardFocused: focusedField != nil, split: split, configureModel: configureModel,
                                  onInteractionChanged: { isRecording = $0 })
                    .padding(.horizontal, 14)
                    .padding(.vertical, focusedField == nil ? 9 : 0)
                    .background(palette.paper)
                    .disabled(importingPhotos)
            }
            if focusedField != nil { keyboardBar }
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .background(palette.paper)
        .onChange(of: workspace.taskDetailSaveState) { _, state in
            if state == .saved && visible {
                AccessibilityNotification.Announcement(String(localized: "已保存任务。", locale: locale)).post()
            }
        }
        .onChange(of: reminderRequest, initial: true) { _, _ in openRequestedReminder() }
        .onChange(of: visible) { _, _ in openRequestedReminder() }
        .alert("放弃未保存的修改？", isPresented: $confirmsDiscard) {
            Button("继续编辑", role: .cancel) {
                workspace.setTaskDetailConfirmationPending(false, detailID: detail.id)
            }
            .accessibilityIdentifier("task.detail.discard.keepEditing")
            Button("放弃更改", role: .destructive) { workspace.discardTaskDetailEdits() }
                .accessibilityIdentifier("task.detail.discard.confirm")
        } message: {
            Text("已保存的任务会保留。")
        }
        .onChange(of: confirmsDiscard) { _, shown in
            if !shown { workspace.setTaskDetailConfirmationPending(false, detailID: detail.id) }
        }
        .alert("删除这项任务？", isPresented: $confirmsDeletion) {
            Button("取消", role: .cancel) {
                workspace.setTaskDetailConfirmationPending(false, detailID: detail.id)
            }
            Button("删除任务", role: .destructive) {
                if let id = detail.taskID { workspace.deleteTaskDetail(id) }
            }
        } message: {
            if let task = workspace.detailTask {
                Text("将从清单移除「\(task.title)」。")
            }
        }
        .onChange(of: confirmsDeletion) { _, shown in
            if !shown { workspace.setTaskDetailConfirmationPending(false, detailID: detail.id) }
        }
        .alert("读取最新任务？", isPresented: $confirmsReload) {
            Button("取消", role: .cancel) {}
            Button("读取最新任务", role: .destructive) { workspace.reloadTaskDetail() }
        } message: {
            Text("读取后将放弃此处尚未保存的编辑。")
        }
        .sheet(item: $editingSchedule, onDismiss: {
            if workspace.taskTitleIsMissing || workspace.taskTitleIsTooLong { focusedField = .title }
        }) { schedule in
            schedulePicker(schedule)
        }
        .fileImporter(isPresented: $choosingFiles, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            do {
                try workspace.importAttachments(result.get(), into: detail.id)
                attachmentError = nil
            } catch {
                attachmentError = String(localized: "无法读取所选附件。")
            }
        }
        .photosPicker(isPresented: $choosingPhotos, selection: $photos,
                      matching: .any(of: [.images, .videos]), preferredItemEncoding: .current)
        .onChange(of: photos) { _, selected in
            if !selected.isEmpty { importPhotos(selected) }
        }
        .quickLookPreview($attachmentPreview)
        .onChange(of: attachmentPreview) { previous, _ in
            if let previous { removePreview(previous) }
        }
        .onDisappear {
            photoImport?.cancel()
            workspace.setTaskDetailComposing(false, detailID: detail.id)
            workspace.setTaskDetailImporting(false, detailID: detail.id)
            if let attachmentPreview { removePreview(attachmentPreview) }
        }
    }

    private var header: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0))
            : AnyLayout(HStackLayout(spacing: 4))

        return layout {
            HStack(spacing: 4) {
                Button {
                    workspace.closeTaskDetail()
                } label: {
                    Image(systemName: split ? "xmark" : "chevron.backward")
                        .font(.body.weight(.semibold))
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(palette.accent)
                .accessibilityLabel(split ? "关闭任务详情" : "返回任务列表")
                .accessibilityIdentifier("task.detail.close")
                .disabled(importingPhotos)

                if detail.openedAsNew {
                    Text(detail.taskID == nil ? "新建任务" : "任务详情")
                        .font(.headline)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityAddTraits(.isHeader)
                        .accessibilityIdentifier("task.detail.heading")
                }
                Spacer(minLength: 0)
            }
            headerActions
                .frame(maxWidth: dynamicTypeSize.isAccessibilitySize ? .infinity : nil, alignment: .trailing)
                .fixedSize(horizontal: !dynamicTypeSize.isAccessibilitySize, vertical: false)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
    }

    private var headerActions: some View {
        HStack(spacing: 4) {
            if workspace.taskDetailHasEdits {
                Button(role: .destructive) {
                    workspace.setTaskDetailConfirmationPending(true, detailID: detail.id)
                    focusedField = nil
                    confirmsDiscard = true
                } label: {
                    Text("放弃更改")
                        .font(.footnote.weight(.semibold))
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .foregroundStyle(.red)
                .buttonStyle(.plain)
                .disabled(importingPhotos)
                .accessibilityIdentifier("task.detail.discard")
            }

            saveStatus

            if detail.taskID != nil {
                Menu {
                    Button(role: .destructive) {
                        workspace.setTaskDetailConfirmationPending(true, detailID: detail.id)
                        focusedField = nil
                        confirmsDeletion = true
                    } label: {
                        Label("删除任务", systemImage: "trash")
                    }
                    .accessibilityIdentifier("task.detail.delete")
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(palette.accent)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(importingPhotos)
                .accessibilityLabel("更多任务操作")
                .accessibilityIdentifier("task.detail.more")
            }
        }
    }

    @ViewBuilder
    private var saveStatus: some View {
        if workspace.taskDetailSaveState != .idle {
            let status = workspace.taskDetailSaveState
            let title: LocalizedStringKey = switch status {
            case .pending: "正在保存…"
            case .saved: "已保存"
            case .failed: "保存失败"
            case .idle: ""
            }
            HStack(spacing: 4) {
                if status == .saved {
                    Image(systemName: "checkmark").accessibilityHidden(true)
                }
                Text(title)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .font(.footnote)
            .foregroundStyle(status == .failed ? Color.red : .secondary)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(title))
            .accessibilityIdentifier("task.detail.saveState")
        }
    }

    private var titleCard: some View {
        VStack(alignment: .leading, spacing: 4) {
            textEditor(.title, text: binding(\.title), label: "任务标题", prompt: "要做什么？",
                       font: .largeTitle.weight(.semibold), style: .largeTitle, lines: 1...3,
                       submit: { focusedField = nil })
                .frame(minHeight: 44, alignment: .topLeading)
            if workspace.taskTitleIsMissing {
                Text("请输入标题。").font(.footnote).foregroundStyle(.red)
            } else if workspace.taskTitleIsTooLong {
                Text("标题最多 20 个字。").font(.footnote).foregroundStyle(.red)
            }
        }
    }

    private var keyboardBar: some View {
        VStack(spacing: 0) {
            Rectangle().fill(palette.line).frame(height: 1).accessibilityHidden(true)
            Button {
                focusedField = nil
            } label: {
                Text("完成")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(palette.accent)
                    .padding(.horizontal, 14)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("完成，收起键盘")
            .accessibilityIdentifier("task.detail.dismissKeyboard")
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
    }

    private var notesCard: some View {
        textEditor(.notes, text: binding(\.notes), label: "备注",
                   prompt: "写下要准备的材料、关键步骤或需要注意的细节",
                   font: .body, style: .body, lines: 3...6)
            .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    private func textEditor(_ field: Field, text: Binding<String>, label: String.LocalizationValue,
                            prompt: LocalizedStringKey, font: Font, style: UIFont.TextStyle,
                            lines: ClosedRange<Int>, submit: (() -> Void)? = nil) -> some View {
        TaskDetailTextInput(
            text: text, focused: focusedField == field, textStyle: style, lines: lines,
            label: String(localized: label, locale: locale), identifier: "task.detail.\(field.rawValue)",
            onFocus: { isFocused in
                if isFocused { focusedField = field }
                else if focusedField == field { focusedField = nil }
            },
            onComposition: { composing in
                if composing { composingField = field }
                else if composingField == field { composingField = nil }
                workspace.setTaskDetailComposing(composingField != nil, detailID: detail.id)
            },
            onSubmit: submit
        )
        .overlay(alignment: .topLeading) {
            if text.wrappedValue.isEmpty && composingField != field {
                Text(prompt)
                    .font(font)
                    .foregroundStyle(.secondary)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
    }

    @ViewBuilder
    private var reminderFeedback: some View {
        if workspace.taskDetailHasEdits || workspace.taskTitleIsMissing || workspace.taskTitleIsTooLong ||
            workspace.taskReminderIsPast || workspace.taskDetailSaveError != nil {
            VStack(alignment: .leading, spacing: 4) {
                if workspace.taskReminderIsPast {
                    Text("提醒时间已过。请选择新的时间或清除提醒。")
                        .foregroundStyle(.red)
                    Button("修改提醒") { openSchedule(.reminder) }
                        .accessibilityIdentifier("task.detail.editExpiredReminder")
                } else if detail.fields.reminderAt != detail.original.reminderAt {
                    Text("提醒尚未生效。保存后会更新系统通知。")
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("task.detail.reminderUnsaved")
                }
            }
            .font(.footnote)
        } else if let delivery = workspace.taskDetailReminderDelivery {
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: delivery.message(locale: locale))
                    .foregroundStyle(delivery.canRetry ? Color.red : .secondary)
                    .accessibilityIdentifier("task.detail.reminderStatus")
                if delivery.canRetry {
                    Button("重试提醒") { workspace.retryTaskDetailReminder() }
                        .accessibilityIdentifier("task.detail.retryReminder")
                }
                if delivery == .permissionRequired, let settings = URL(string: UIApplication.openNotificationSettingsURLString) {
                    Button("打开通知设置") { openURL(settings) }
                        .accessibilityIdentifier("task.detail.notificationSettings")
                }
            }
            .font(.footnote)
        }
    }

    private var scheduleCard: some View {
        VStack(spacing: 0) {
            scheduleRow(.deadline, value: detail.fields.deadline)
            Rectangle().fill(palette.line).frame(height: 1).accessibilityHidden(true)
            scheduleRow(.reminder, value: detail.fields.reminderAt)
        }
        .padding(.horizontal, 12)
        .background(card)
    }

    private func scheduleRow(_ schedule: Schedule, value: Date?) -> some View {
        Button {
            openSchedule(schedule)
        } label: {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    scheduleLabel(schedule)
                    Spacer(minLength: 4)
                    scheduleValue(schedule, value: value)
                    scheduleChevron
                }
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 4) {
                        scheduleLabel(schedule)
                        scheduleValue(schedule, value: value)
                    }
                    Spacer(minLength: 4)
                    scheduleChevron
                }
            }
            .font(.subheadline)
            .padding(.vertical, 4)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("task.detail.\(schedule.rawValue)")
    }

    private func scheduleLabel(_ schedule: Schedule) -> some View {
        Label {
            Text(schedule.title).fontWeight(.semibold)
        } icon: {
            Image(systemName: schedule.symbol)
                .foregroundStyle(palette.accent)
        }
    }

    private func scheduleValue(_ schedule: Schedule, value: Date?) -> some View {
        Group {
            if let value {
                Text(value, format: schedule == .deadline
                     ? .dateTime.year().month().day().locale(locale)
                     : .dateTime.month().day().hour().minute().locale(locale))
            } else {
                Text("未设置")
            }
        }
        .foregroundStyle(.secondary)
    }

    private var scheduleChevron: some View {
        Image(systemName: "chevron.forward")
            .font(.footnote.weight(.semibold))
            .foregroundStyle(palette.accent)
            .accessibilityHidden(true)
    }

    private func openSchedule(_ schedule: Schedule) {
        focusedField = nil
        scheduleIsPast = false
        pendingSchedule = schedule == .deadline ? detail.fields.deadline ?? workspace.now
            : detail.fields.reminderAt ?? workspace.now.addingTimeInterval(3600)
        editingSchedule = schedule
    }

    private func openRequestedReminder() {
        guard visible, reminderRequest == detail.id, workspace.taskDetail?.id == detail.id,
              detail.taskID != nil else { return }
        reminderRequest = nil
        openSchedule(.reminder)
    }

    private func schedulePicker(_ schedule: Schedule) -> some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 12) {
                    if schedule == .deadline {
                        DatePicker("截止日", selection: $pendingSchedule, displayedComponents: .date)
                            .datePickerStyle(.graphical)
                    } else {
                        Text("点完成以应用提醒并安排系统通知。")
                            .font(.footnote).foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        DatePicker("提醒时间", selection: $pendingSchedule, displayedComponents: [.date, .hourAndMinute])
                            .datePickerStyle(.wheel)
                            .labelsHidden()
                            .frame(maxWidth: .infinity)
                            .clipped()
                            .accessibilityIdentifier("task.detail.schedule.reminderPicker")
                    }
                    if scheduleIsPast {
                        Text("请选择将来的提醒时间").font(.footnote).foregroundStyle(.red)
                    }
                    if schedule == .deadline ? detail.fields.deadline != nil : detail.fields.reminderAt != nil {
                        Button(LocalizedStringKey(schedule == .deadline ? "清除" : "清除提醒"), role: .destructive) { setSchedule(schedule, date: nil) }
                            .frame(minHeight: 44)
                            .accessibilityIdentifier("task.detail.schedule.clear")
                    }
                }
                .padding(14)
            }
            .background(palette.paper)
            .navigationTitle(schedule.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { editingSchedule = nil }
                        .accessibilityIdentifier("task.detail.schedule.cancel")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { setSchedule(schedule, date: pendingSchedule) }
                        .accessibilityIdentifier("task.detail.schedule.done")
                }
            }
        }
        .presentationDetents(schedule == .deadline || dynamicTypeSize.isAccessibilitySize || verticalSizeClass == .compact
                            ? [.large] : [.medium, .large])
        .onChange(of: pendingSchedule) { _, _ in scheduleIsPast = false }
    }

    private func setSchedule(_ schedule: Schedule, date: Date?) {
        let calendar = workspace.calendar
        if schedule == .reminder, let date,
           (calendar.dateInterval(of: .minute, for: date)?.start ?? date) <= workspace.now {
            scheduleIsPast = true
            return
        }
        editingSchedule = nil
        switch schedule {
        case .deadline:
            workspace.updateTaskDetail { $0.deadline = date.map { calendar.startOfDay(for: $0) } }
        case .reminder:
            let reminder = date.map { calendar.dateInterval(of: .minute, for: $0)?.start ?? $0 }
            workspace.saveTaskDetailReminder(reminder)
        }
    }

    private var tagsCard: some View {
        let all = workspace.detailTags
        let selected = all.filter { detail.fields.tagIDs.contains($0.id) }
        let available = all.filter { !detail.fields.tagIDs.contains($0.id) }
        return VStack(alignment: .leading, spacing: 8) {
            tagGroup("已选标签", tags: selected, selected: true)
            tagGroup("所有标签", tags: available, selected: false)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func tagGroup(_ title: LocalizedStringKey, tags: [TaskTag], selected: Bool) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            caption(title)
            if tags.isEmpty && !selected {
                Text("全部标签已选")
                    .font(.footnote).foregroundStyle(.secondary)
                    .frame(minHeight: 34)
            } else {
                TaskTagWrap {
                    ForEach(tags) { tag in
                        Button {
                            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
                                workspace.updateTaskDetail { fields in
                                    if selected { fields.tagIDs.remove(tag.id) }
                                    else { fields.tagIDs.insert(tag.id) }
                                }
                            }
                        } label: {
                            TaskTagChip(tag: tag, selected: selected, font: .subheadline)
                                .padding(.vertical, 2)
                                .matchedGeometryEffect(id: tag.id, in: tagMovement)
                                .frame(minWidth: 44, minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(selected ? .isSelected : [])
                        .accessibilityIdentifier("task.detail.tag.\(tag.id)")
                    }
                    if selected { newTagField }
                }
            }
        }
    }

    private var newTagField: some View {
        HStack(spacing: 0) {
            Button(action: addTag) {
                Image(systemName: "plus")
                    .font(.subheadline.weight(.semibold))
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(palette.accent)
            .disabled(composingField == .tag || tagName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            .accessibilityLabel("添加标签")
            .accessibilityIdentifier("task.detail.addTag")

            textEditor(.tag, text: $tagName, label: "新标签名称", prompt: "标签名称",
                       font: .callout, style: .callout, lines: 1...1, submit: addTag)
                .padding(.trailing, 8)
                .frame(idealWidth: tagNameWidth, maxWidth: tagNameWidth, minHeight: 44)
        }
        .background(palette.wash, in: Capsule())
    }

    private func addTag() {
        let name = tagName.trimmingCharacters(in: .whitespacesAndNewlines)
        focusedField = nil
        guard !name.isEmpty else { return }
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
            workspace.addTaskDetailTag(name)
        }
        tagName = ""
    }

    private var attachmentsCard: some View {
        VStack(alignment: .leading, spacing: 5) {
            if !workspace.detailAttachments.isEmpty { caption("附件") }
            ForEach(workspace.detailAttachments) { file in
                HStack(spacing: 3) {
                    Button {
                        do {
                            attachmentPreview = try workspace.previewDetailAttachment(file.id).selection.url
                            attachmentError = nil
                        } catch {
                            attachmentError = String(localized: "无法预览附件。")
                        }
                    } label: {
                        Label {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(verbatim: file.name)
                                Text(file.byteCount, format: .byteCount(style: .file))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        } icon: { Image(systemName: "doc").foregroundStyle(palette.accent) }
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("task.detail.attachment")
                    Button(role: .destructive) {
                        workspace.removeDetailAttachment(file.id)
                        attachmentError = nil
                    } label: {
                        Image(systemName: "xmark").frame(width: 44, height: 44)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("移除附件 \(file.name)")
                }
            }
            Menu {
                Button {
                    focusedField = nil
                    choosingPhotos = true
                } label: {
                    Label("照片和视频", systemImage: "photo.on.rectangle")
                }
                .accessibilityIdentifier("task.detail.photos")
                Button {
                    focusedField = nil
                    choosingFiles = true
                } label: {
                    Label("文件", systemImage: "folder")
                }
                .accessibilityIdentifier("task.detail.addAttachments")
            } label: {
                Label("添加附件", systemImage: "paperclip")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(palette.accent)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(importingPhotos)
            .accessibilityIdentifier("task.detail.attachmentMenu")
            if importingPhotos { ProgressView("正在导入附件…").font(.footnote) }
            if let attachmentError { Text(verbatim: attachmentError).font(.footnote).foregroundStyle(.red) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func importPhotos(_ items: [PhotosPickerItem]) {
        photoImport?.cancel()
        importingPhotos = true
        attachmentError = nil
        let detailID = detail.id
        workspace.setTaskDetailImporting(true, detailID: detailID)
        photoImport = Task {
            var files: [WorkspaceAttachmentDraft] = []
            var failures = 0
            for item in items {
                if Task.isCancelled { break }
                do {
                    if let photo = try await item.loadTransferable(type: WorkspacePhoto.self) { files.append(photo.file) }
                    else { failures += 1 }
                } catch {
                    failures += 1
                }
            }
            if Task.isCancelled {
                files.forEach { $0.removeStagedCopy() }
                return
            }
            workspace.importAttachmentDrafts(files, into: detailID)
            importingPhotos = false
            workspace.setTaskDetailImporting(false, detailID: detailID)
            photos = []
            if failures > 0 { attachmentError = String(localized: "有 \(failures) 个项目无法导入。") }
        }
    }

    @ViewBuilder private var suggestions: some View {
        if let suggestions = workspace.detailTask?.suggestions, !suggestions.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                caption("执行建议")
                ForEach(Array(suggestions.enumerated()), id: \.offset) { _, suggestion in
                    Text("• " + suggestion)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .background(card)
        }
    }

    private var footer: some View {
        Group {
            if workspace.canPlanTaskDetailToday {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) {
                        planButton
                        if detail.taskID != nil { chatButton }
                    }
                    VStack(spacing: 6) {
                        planButton
                        if detail.taskID != nil { chatButton }
                    }
                }
            } else if detail.taskID != nil {
                chatButton
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(palette.paper)
        .overlay(alignment: .top) { Rectangle().fill(palette.line).frame(height: 1) }
        .disabled(importingPhotos)
    }

    private var planButton: some View {
        Button { workspace.planTaskDetailToday() } label: {
            footerLabel("添加到今天", foreground: palette.accent, background: palette.wash)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("task.detail.planToday")
    }

    private var chatButton: some View {
        Button { workspace.closeTaskDetail(bringingToAssistant: true) } label: {
            footerLabel("聊聊这个任务", foreground: palette.onAccent, background: palette.accent)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("task.detail.assistant")
    }

    private func footerLabel(_ title: LocalizedStringKey, foreground: Color, background: Color) -> some View {
        Text(title).font(.subheadline.weight(.semibold))
            .foregroundStyle(foreground)
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity, minHeight: 46)
            .background(background, in: RoundedRectangle(cornerRadius: 12))
    }

    private func caption(_ title: LocalizedStringKey) -> some View {
        Text(title).font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
    }

    private var card: some View {
        RoundedRectangle(cornerRadius: 13).fill(palette.wash.opacity(0.54))
    }

    private func removePreview(_ url: URL) {
        try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
    }

    private func binding<Value>(_ keyPath: WritableKeyPath<WorkspaceTaskFields, Value>) -> Binding<Value> {
        Binding(get: { detail.fields[keyPath: keyPath] }, set: { value in
            guard workspace.taskDetail?.id == detail.id else { return }
            workspace.updateTaskDetail { $0[keyPath: keyPath] = value }
        })
    }
}

private struct TaskDetailTextInput: UIViewRepresentable {
    @Binding var text: String
    let focused: Bool
    let textStyle: UIFont.TextStyle
    let lines: ClosedRange<Int>
    let label: String
    let identifier: String
    let onFocus: (Bool) -> Void
    let onComposition: (Bool) -> Void
    let onSubmit: (() -> Void)?

    func makeUIView(context: Context) -> TextView {
        let view = TextView()
        view.backgroundColor = .clear
        view.textColor = .label
        view.textContainerInset = .zero
        view.textContainer.lineFragmentPadding = 0
        view.showsVerticalScrollIndicator = false
        view.delegate = context.coordinator
        view.onMarkedTextChanged = { [weak coordinator = context.coordinator, weak view] in
            if let view { coordinator?.textViewDidChange(view) }
        }
        return view
    }

    func updateUIView(_ view: TextView, context: Context) {
        let coordinator = context.coordinator
        coordinator.field = self
        let base = UIFont.preferredFont(forTextStyle: textStyle, compatibleWith: view.traitCollection)
        let font = textStyle == .largeTitle ? UIFont.systemFont(ofSize: base.pointSize, weight: .semibold) : base
        if view.font != font { view.font = font }
        view.accessibilityLabel = label
        view.accessibilityIdentifier = identifier
        view.returnKeyType = onSubmit == nil ? .default : .done
        view.textContainer.maximumNumberOfLines = lines.upperBound == 1 ? 1 : 0
        if !view.hasUnconfirmedText, view.text != text { view.text = text }
        if focused != view.isFirstResponder {
            // UIKit delegate callbacks update SwiftUI focus, so defer them until after the current view update.
            Task { @MainActor [weak view, weak coordinator] in
                guard let view, let coordinator, view.window != nil else { return }
                if coordinator.field.focused, !view.isFirstResponder { view.becomeFirstResponder() }
                else if !coordinator.field.focused, view.isFirstResponder { view.resignFirstResponder() }
            }
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: TextView, context: Context) -> CGSize? {
        guard let width = proposal.width, let font = uiView.font else { return nil }
        let measured = uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
        let height = min(max(measured, font.lineHeight * CGFloat(lines.lowerBound)),
                         font.lineHeight * CGFloat(lines.upperBound))
        return CGSize(width: width, height: ceil(height))
    }

    func makeCoordinator() -> Coordinator { Coordinator(field: self) }

    final class TextView: UITextView {
        var onMarkedTextChanged: (() -> Void)?
        private var updatingMarkedText = false

        var hasUnconfirmedText: Bool { updatingMarkedText || markedTextRange != nil }

        override func setMarkedText(_ markedText: String?, selectedRange: NSRange) {
            let wasUpdating = updatingMarkedText
            updatingMarkedText = true
            super.setMarkedText(markedText, selectedRange: selectedRange)
            updatingMarkedText = wasUpdating
            onMarkedTextChanged?()
        }

        override func unmarkText() {
            let wasUpdating = updatingMarkedText
            updatingMarkedText = true
            super.unmarkText()
            updatingMarkedText = wasUpdating
            onMarkedTextChanged?()
        }
    }

    final class Coordinator: NSObject, UITextViewDelegate {
        var field: TaskDetailTextInput

        init(field: TaskDetailTextInput) { self.field = field }

        func textViewDidBeginEditing(_ textView: UITextView) { field.onFocus(true) }

        func textViewDidEndEditing(_ textView: UITextView) {
            if (textView as? TextView)?.hasUnconfirmedText == true { field.onComposition(false) }
            else { textViewDidChange(textView) }
            field.onFocus(false)
        }

        func textViewDidChange(_ textView: UITextView) {
            let composing = (textView as? TextView)?.hasUnconfirmedText == true
            if !composing, field.text != textView.text { field.text = textView.text }
            field.onComposition(composing)
        }

        func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
            guard text == "\n", (textView as? TextView)?.hasUnconfirmedText != true,
                  let submit = field.onSubmit else { return true }
            textViewDidChange(textView)
            submit()
            return false
        }
    }
}

private struct WorkspacePhoto: Transferable {
    let file: WorkspaceAttachmentDraft

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .image) { received in
            Self(file: try WorkspaceAttachmentDraft(source: received.file))
        }
        FileRepresentation(importedContentType: .movie) { received in
            Self(file: try WorkspaceAttachmentDraft(source: received.file))
        }
    }
}
