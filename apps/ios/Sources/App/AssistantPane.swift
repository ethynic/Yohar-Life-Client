import SwiftUI

struct AssistantPane: View {
    private enum DraftField { case title, notes }

    private struct Example: Identifiable {
        let icon: String
        let title: LocalizedStringKey
        let prompt: String.LocalizationValue
        var id: String { icon }

        @MainActor static let all = [
            Example(icon: "ticket", title: "提醒抢演唱会门票",
                    prompt: "周五中午 12 点提醒我抢周杰伦演唱会的门票。"),
            Example(icon: "house", title: "列一份聚会准备清单",
                    prompt: "周六晚上 6 点朋友来家里聚会，帮我列一下要提前准备什么。"),
            Example(icon: "graduationcap", title: "记下家长会时间",
                    prompt: "下周二下午 4 点提醒我去学校开孩子的家长会。")
        ]
    }

    @Bindable var workspace: Workspace
    let voice: VoiceComposerState
    let isVisible: Bool
    let palette: WorkspacePalette
    let configureModel: () -> Void
    @Environment(\.locale) private var locale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase

    @State private var composerFocusRequest = 0
    @State private var composerDismissRequest = 0
    @State private var lastExample: (original: String, inserted: String)?
    @State private var confirmationReceipt: UUID?
    @FocusState private var draftField: DraftField?
    @AccessibilityFocusState private var draftHeadingFocused: Bool

    @State private var recordingActive = false

    private var animatesConversation: Bool {
        isVisible && scenePhase == .active && !reduceMotion && !recordingActive &&
            (workspace.assistantRoute != .main || workspace.reviewID == nil)
    }

    var body: some View {
        let route = workspace.assistantRoute
        let reviewingMainDraft = route == .main && workspace.reviewID != nil
        VStack(spacing: 0) {
            Group {
                if case let .task(id) = route {
                    taskHeader(id).id(id)
                } else {
                    header
                }
            }
            .background(palette.surface)
            .contentShape(Rectangle())
            .onTapGesture { composerDismissRequest += 1 }
            sectionDivider

            Group {
                switch route {
                case .main:
                    if workspace.canUseAssistant {
                        ZStack {
                            conversation
                                .opacity(reviewingMainDraft ? 0 : 1)
                                .allowsHitTesting(!reviewingMainDraft)
                                .accessibilityHidden(reviewingMainDraft)
                            if let draft = workspace.review { draftReview(draft).id(draft.id) }
                        }
                    } else {
                        modelRequired
                    }
                case let .task(id):
                    taskConversation(id).id(id)
                }
            }
            .modifier(VoiceBackgroundTreatment(active: recordingActive))

            if !reviewingMainDraft && (route != .main || workspace.canUseAssistant) {
                sectionDivider
                VStack(spacing: 4) {
                    Group {
                        switch route {
                        case .main:
                            assistantFeedback
                            ViewThatFits(in: .horizontal) {
                                HStack { conversationActions }
                                VStack(alignment: .leading) { conversationActions }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .disabled(!voice.allowsTyping || workspace.isRequestingAssistant)
                        case let .task(id):
                            taskAssistantFeedback(id)
                        }
                    }
                    .modifier(VoiceBackgroundTreatment(active: recordingActive))
                    .opacity(recordingActive ? 0 : 1)

                    if workspace.canUseAssistant && (route == .main || workspace.conversationTask != nil) {
                        VoiceComposerBar(workspace: workspace, voice: voice, palette: palette,
                                         visible: isVisible, focusRequest: composerFocusRequest,
                                         dismissRequest: composerDismissRequest) { active in
                            recordingActive = active
                        }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.top, 3)
                .padding(.bottom, 6)
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .task(id: confirmationReceipt) {
            guard confirmationReceipt != nil else { return }
            try? await Task.sleep(for: .seconds(1.35))
            if !Task.isCancelled { confirmationReceipt = nil }
        }
        .onChange(of: isVisible) { _, visible in
            if !visible {
                voice.interrupt()
                draftField = nil
            }
        }
        .onChange(of: workspace.assistantRoute) { _, _ in
            voice.interrupt()
            draftField = nil
        }
        .onChange(of: workspace.reviewID) { _, id in
            draftField = nil
            if id != nil && workspace.assistantRoute == .main && workspace.canUseAssistant {
                voice.interrupt()
                draftHeadingFocused = true
            }
        }
    }

    private func taskHeader(_ id: UUID) -> some View {
        let task = workspace.conversationTask
        return VStack(alignment: .leading, spacing: 8) {
            Button {
                voice.interrupt()
                workspace.returnFromTaskAssistant(id)
            } label: {
                Label("返回任务", systemImage: "chevron.backward")
                    .font(.subheadline.weight(.semibold))
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(palette.accent)
            .accessibilityIdentifier("assistant.task.back")

            HStack(alignment: .top, spacing: 9) {
                Image(systemName: "sparkles")
                    .font(.headline)
                    .foregroundStyle(palette.onAccent)
                    .frame(width: 38, height: 38)
                    .background(palette.badge, in: RoundedRectangle(cornerRadius: 10))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text("任务助理").font(.caption).foregroundStyle(.secondary)
                    if let task {
                        Text(verbatim: task.title).font(.title3.bold())
                    } else {
                        Text("任务暂不可用").font(.title3.bold())
                    }
                }
                .accessibilityAddTraits(.isHeader)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("assistant.taskContext")
            }

            if let deadline = task?.deadline {
                Label {
                    Text("截止 \(deadline.formatted(.dateTime.month().day().locale(locale)))")
                } icon: {
                    Image(systemName: "calendar")
                }
                .font(.caption)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(palette.wash, in: .capsule)
            }
            if let notes = task?.notes, !notes.isEmpty {
                DisclosureGroup("查看任务备注") {
                    ScrollView {
                        Text(verbatim: notes)
                            .font(.footnote)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 120)
                }
                .font(.subheadline)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12)
        .padding(.bottom, 8)
    }

    private func taskConversation(_ id: UUID) -> some View {
        let thread = workspace.taskAssistantThread(for: id)
        let enabled = voice.allowsTyping && workspace.canSendAssistantMessage(at: .task(id))
        return ScrollViewReader { scroll in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    if thread.messages.isEmpty && workspace.conversationTask != nil {
                        VStack(alignment: .leading, spacing: 4) {
                            Button("这项任务怎么开始？") {
                                workspace.sendAssistantMessage("这项任务怎么开始？", at: .task(id))
                            }
                            Button("帮我在备注里加一句") {
                                let route = WorkspaceAssistantRoute.task(id)
                                let existing = workspace.assistantDraft(at: route)
                                let prompt = String(localized: "备注加上")
                                if !existing.hasSuffix(prompt) {
                                    workspace.setAssistantDraft(existing.isEmpty ? prompt : existing + "\n" + prompt, at: route)
                                }
                                composerFocusRequest += 1
                            }
                        }
                        .buttonStyle(.bordered)
                        .disabled(!enabled)
                    }
                    ForEach(thread.messages) { message in
                        taskMessageView(message, taskID: id, thread: thread, enabled: enabled)
                            .id(message.id)
                    }
                }
                .padding(12)
            }
            .defaultScrollAnchor(.bottom, for: .sizeChanges)
            .scrollDismissesKeyboard(.interactively)
            .onAppear {
                if let last = thread.messages.last?.id { scroll.scrollTo(last, anchor: .bottom) }
            }
            .onChange(of: thread.messages.last?.id) { _, last in
                if let last { scroll.scrollTo(last, anchor: .bottom) }
            }
        }
        .frame(maxHeight: .infinity)
        .accessibilityIdentifier("assistant.taskConversation")
    }

    private func taskMessageView(_ message: ScopedTaskAssistantMessage, taskID: UUID,
                                 thread: ScopedTaskAssistantThread, enabled: Bool) -> some View {
        let isUser = message.role == .user
        return VStack(alignment: isUser ? .trailing : .leading, spacing: 5) {
            VStack(alignment: .leading, spacing: 5) {
                Text(verbatim: message.text)
                    .accessibilityLabel(isUser ? "你：\(message.text)" : message.text)
                if let note = message.suggestedNote, !message.text.contains(note) {
                    Text(verbatim: note).font(.subheadline)
                }
            }
            .padding(.horizontal, isUser ? 10 : 0)
            .padding(.vertical, isUser ? 8 : 4)
            .foregroundStyle(isUser ? palette.accent : Color.primary)
            .background(isUser ? palette.wash : .clear, in: RoundedRectangle(cornerRadius: 12))

            if thread.messages.last?.id == message.id {
                ForEach(Array(message.choices.enumerated()), id: \.offset) { _, choice in
                    Button(choice) { workspace.sendAssistantMessage(choice, at: .task(taskID)) }
                        .buttonStyle(.bordered)
                        .disabled(!enabled)
                }
            }
            if thread.activeSuggestionID == message.id {
                Button("记到备注") { workspace.saveTaskAssistantSuggestion(message.id, taskID: taskID) }
                    .buttonStyle(.bordered)
                    .disabled(!enabled)
            }
        }
        .frame(maxWidth: .infinity, alignment: isUser ? .trailing : .leading)
    }

    @ViewBuilder
    private func taskAssistantFeedback(_ id: UUID) -> some View {
        let thread = workspace.taskAssistantThread(for: id)
        if thread.pending {
            thinking("正在处理…")
                .accessibilityIdentifier("assistant.task.requesting")
        } else if let issue = thread.issue {
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: issue.message).font(.footnote).foregroundStyle(.secondary)
                    .accessibilityIdentifier("assistant.task.issue")
                if issue == .modelRequired && !workspace.canUseAssistant {
                    Button("添加模型", action: configureModel)
                        .accessibilityIdentifier("assistant.configureModel")
                } else if issue != .unavailable {
                    if let label = issue.retryTitle ?? (issue == .modelRequired ? String(localized: "重试") : nil) {
                        Button(label) { workspace.retryTaskAssistant(id) }
                            .accessibilityIdentifier("assistant.task.retry")
                    }
                    Button("取消本次操作") { thread.dismissIssue() }
                }
            }
            .font(.footnote)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 4)
        } else if workspace.conversationTask != nil && !workspace.canUseAssistant {
            VStack(alignment: .leading, spacing: 5) {
                Text("配置模型后即可发送。").font(.footnote).foregroundStyle(.secondary)
                Button("添加模型", action: configureModel)
                    .accessibilityIdentifier("assistant.configureModel")
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 5)
        }
    }

    private var header: some View {
        HStack(spacing: 9) {
            Image(systemName: "sparkles")
                .font(.headline)
                .foregroundStyle(.white)
                .frame(width: 34, height: 34)
                .background(palette.badge, in: RoundedRectangle(cornerRadius: 10))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text("Yohar 助理").font(.headline)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("assistant.title")
                if let models = workspace.models, let provider = models.assistantProvider {
                    Text(verbatim: "\(provider.name) · \(models.selectedModel(for: provider).rawValue)")
                        .font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private var modelRequired: some View {
        ScrollView {
            VStack(spacing: 12) {
                welcomeOrb
                Text("添加模型后使用助理")
                    .font(.title3.bold())
                    .accessibilityAddTraits(.isHeader)
                Text("配置服务商和 API Key 后，就能打字或说话，让助理帮你整理任务。")
                    .foregroundStyle(.secondary)
                Button(action: configureModel) {
                    Text("添加模型").frame(minHeight: 44)
                }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("assistant.configureModel")
            }
            .multilineTextAlignment(.center)
            .frame(maxWidth: 300)
            .padding(24)
            .frame(maxWidth: .infinity)
        }
        .defaultScrollAnchor(.center, for: .alignment)
        .frame(maxHeight: .infinity)
    }

    private var conversation: some View {
        ScrollViewReader { scroll in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    if workspace.messages.isEmpty {
                        welcome
                        examples
                    }
                    ForEach(workspace.messages) { message in
                        messageView(message).id(message.id)
                    }
                }
                .padding(12)
            }
            .defaultScrollAnchor(.bottom, for: .sizeChanges)
            .scrollBounceBehavior(.always)
            .scrollDismissesKeyboard(.interactively)
            .contentShape(Rectangle())
            .onTapGesture { composerDismissRequest += 1 }
            .onChange(of: workspace.messages.last?.id) { _, id in
                if let id { scroll.scrollTo(id, anchor: .bottom) }
            }
        }
        .frame(maxHeight: .infinity)
    }

    @ViewBuilder private var assistantFeedback: some View {
        if workspace.isRequestingAssistant {
            thinking("正在回复…")
                .accessibilityIdentifier("assistant.requesting")
        } else if let issue = workspace.assistantProblem {
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: issue.text).font(.footnote).foregroundStyle(.secondary)
                    .accessibilityIdentifier("assistant.requestIssue")
                HStack(spacing: 10) {
                    if issue.offersSettings && workspace.models?.assistantProvider != nil {
                        Button("检查模型设置", action: configureModel)
                    }
                    if workspace.canRetryAssistant {
                        Button("重试") { workspace.retryAssistant() }
                            .accessibilityIdentifier("assistant.retry")
                    }
                }
                .font(.footnote.weight(.semibold))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 4)
        }
    }

    private var welcome: some View {
        TimelineView(.everyMinute) { _ in
            let hour = workspace.calendar.component(.hour, from: workspace.now)
            let greeting: LocalizedStringKey = hour < 11 ? "早上好" : hour < 18 ? "你好" : "晚上好"
            let remaining = workspace.tasks.count { $0.completedAt == nil && workspace.isOnToday($0) }
            VStack(spacing: 8) {
                welcomeOrb
                Text(greeting)
                    .font(.title2.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("assistant.greeting")
                if remaining > 0 {
                    Text("今天还有 \(remaining) 项待处理。想先理一理哪件？")
                        .accessibilityIdentifier("assistant.greetingDetail")
                } else {
                    Text("有什么想记下来，或想一起理清的？")
                        .accessibilityIdentifier("assistant.greetingDetail")
                }
            }
            .font(.subheadline)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 14)
        }
    }

    private var welcomeOrb: some View {
        let animates = animatesConversation
        return TimelineView(.animation(minimumInterval: 1.0 / 24, paused: !animates)) { context in
            let angle = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 6) * .pi / 3
            let highlightX = animates ? 0.34 + cos(angle) * 0.11 : 0.29
            let highlightY = animates ? 0.36 + sin(angle) * 0.10 : 0.25
            Circle()
                .fill(palette.badge)
                .overlay {
                    Circle().fill(RadialGradient(colors: [.white.opacity(0.82), palette.accent.opacity(0.24), .clear],
                                                 center: UnitPoint(x: highlightX, y: highlightY), startRadius: 0, endRadius: 66))
                }
                .overlay { Circle().strokeBorder(.white.opacity(0.16), lineWidth: 1) }
                .shadow(color: palette.accent.opacity(0.34), radius: 16, y: 4)
                .frame(width: 82, height: 82)
        }
        .accessibilityHidden(true)
    }

    private var examples: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("示例")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.secondary)
                .accessibilityAddTraits(.isHeader)
            ForEach(Example.all) { example in exampleSuggestion(example) }
        }
    }

    private func exampleSuggestion(_ example: Example) -> some View {
        Button {
            let current = workspace.composer
            let prompt = String(localized: example.prompt, locale: locale)
            let original = lastExample.flatMap { $0.inserted == current ? $0.original : nil } ?? current
            let suffix = original.hasSuffix("\n") ? "" : "\n"
            let inserted = original.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? prompt : original + suffix + prompt
            workspace.composer = inserted
            lastExample = (original, inserted)
            composerFocusRequest += 1
        } label: {
            HStack(spacing: 8) {
                Image(systemName: example.icon)
                    .accessibilityHidden(true)
                Text(example.title).font(.subheadline.weight(.medium))
                Spacer(minLength: 0)
                Image(systemName: "arrow.up.forward")
                    .font(.caption)
                    .accessibilityHidden(true)
            }
            .foregroundStyle(palette.accent)
            .frame(maxWidth: .infinity, minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!voice.allowsTyping || workspace.isRequestingAssistant)
        .accessibilityIdentifier("assistant.example.\(example.id)")
    }

    private func thinking(_ title: LocalizedStringKey) -> some View {
        let animates = animatesConversation
        return HStack(spacing: 8) {
            TimelineView(.animation(minimumInterval: 1.0 / 20, paused: !animates)) { context in
                let phase = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.4) / 1.4
                let center = animates ? phase : 0.5
                Capsule().fill(LinearGradient(stops: [
                    .init(color: palette.wash, location: max(0, center - 0.28)),
                    .init(color: palette.accent, location: center),
                    .init(color: palette.wash, location: min(1, center + 0.28))
                ], startPoint: .leading, endPoint: .trailing))
                .frame(width: 24, height: 6)
            }
            .accessibilityHidden(true)
            Text(title).font(.footnote).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 5)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var conversationActions: some View {
        Button {
            workspace.send("周四要发布 Mac 版，帮我看看怎么准备。")
        } label: {
            Text("梳理发布").font(.subheadline.weight(.medium))
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.bordered)
        .buttonBorderShape(.capsule)
        .frame(minHeight: 44)
        Button {
            workspace.summarizeToday()
        } label: {
            Text("总结今天").font(.subheadline.weight(.medium))
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.bordered)
        .buttonBorderShape(.capsule)
        .frame(minHeight: 44)
    }

    private func messageView(_ message: ConversationMessage) -> some View {
        VStack(alignment: message.isUser ? .trailing : .leading, spacing: 5) {
            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    if confirmationReceipt == message.id {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(palette.accent)
                            .transition(.opacity)
                            .accessibilityHidden(true)
                    }
                    Text(message.text)
                        .accessibilityLabel(message.isUser ? "你：\(message.text)" : message.text)
                }
                .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: confirmationReceipt == message.id)
                ForEach(Array(message.steps.enumerated()), id: \.offset) { _, step in
                    Text("• " + step).font(.subheadline)
                }
            }
            .padding(.horizontal, message.isUser ? 10 : 0)
            .padding(.vertical, message.isUser ? 8 : 4)
            .foregroundStyle(message.isUser ? palette.accent : Color.primary)
            .background(message.isUser ? palette.wash : .clear, in: RoundedRectangle(cornerRadius: 12))
            if workspace.activeQuestionID == message.id {
                ForEach(message.choices) { choice in
                    Button { workspace.choose(choice, in: message.id) } label: {
                        Text(choice.title).frame(minHeight: 44)
                    }
                    .buttonStyle(.bordered)
                }
            }
            if let id = message.draftID, let draft = workspace.draft(id) {
                taskDraftCard(draft)
            }
        }
        .frame(maxWidth: .infinity, alignment: message.isUser ? .trailing : .leading)
    }

    private func taskDraftCard(_ draft: TaskConversationDraft) -> some View {
        let addsTask = draft.intent == .add
        return Button {
            workspace.openDraft(draft.id)
        } label: {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 5) {
                    Label(addsTask ? "待确认" : "修改待确认", systemImage: addsTask ? "checklist" : "calendar")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(palette.accent)
                    Text(verbatim: draft.cleanTitle)
                        .font(.headline)
                        .foregroundStyle(.primary)
                    if let deadline = draft.deadline {
                        let date = deadline.formatted(.dateTime.month().day().locale(locale))
                        Text(addsTask ? "截止 \(date)" : "拟改截止日 \(date)")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    if addsTask, let planned = draft.plannedDay {
                        Text("安排 \(planned.formatted(.dateTime.month().day().locale(locale)))")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    if addsTask, let reminder = draft.reminderAt {
                        Text("提醒 \(reminder.formatted(.dateTime.month().day().hour().minute().locale(locale)))")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
                .multilineTextAlignment(.leading)
                Spacer(minLength: 0)
                Image(systemName: "chevron.forward")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(palette.accent)
                    .accessibilityHidden(true)
            }
            .padding(11)
            .frame(minHeight: 52)
            .background(palette.surface, in: .rect(cornerRadius: 13))
            .overlay { RoundedRectangle(cornerRadius: 13).strokeBorder(palette.line).allowsHitTesting(false) }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint("核对任务内容")
        .accessibilityIdentifier("assistant.taskDraftCard")
    }

    private func draftReview(_ draft: TaskConversationDraft) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text(draft.intent == .add ? "核对待办草稿" : "核对任务改动")
                        .font(.title2.bold())
                        .accessibilityAddTraits(.isHeader)
                        .accessibilityFocused($draftHeadingFocused)
                        .accessibilityIdentifier("draft.heading")

                    if case let .reschedule(_, _, previousDeadline) = draft.intent {
                        Text(draft.title).font(.headline)
                        LabeledContent("原截止日", value: previousDeadline?.formatted(.dateTime.year().month(.abbreviated).day().locale(locale)) ?? "无")
                    } else {
                        TextField("输入标题", text: draftBinding(draft, \.title), axis: .vertical)
                            .lineLimit(1...3)
                            .font(.title2.bold())
                            .textFieldStyle(.plain)
                            .focused($draftField, equals: .title)
                            .accessibilityLabel("任务标题")
                            .accessibilityIdentifier("draft.title")
                        sectionDivider
                        if !draft.cleanTitle.isEmpty && !ScopedTaskAssistantCommand.validTitle(draft.cleanTitle) {
                            Text("标题最多 20 个字。").font(.footnote).foregroundStyle(.red)
                        }
                    }

                    draftDateRow(draft.intent == .add ? "截止日" : "拟改截止日", value: draftBinding(draft, \.deadline), components: .date)
                    if draft.intent == .add {
                        draftDateRow("安排日期", value: draftBinding(draft, \.plannedDay), components: .date)
                        draftDateRow("提醒", value: draftBinding(draft, \.reminderAt), components: [.date, .hourAndMinute])
                        draftTags(draft)
                        draftTextField("已知信息 / 备注", text: draftBinding(draft, \.notes), axis: .vertical)
                            .focused($draftField, equals: .notes)
                        if !draft.suggestions.isEmpty {
                            Text("要带入任务的执行建议").font(.subheadline.weight(.semibold))
                            ForEach(draft.suggestions) { suggestion in
                                Toggle(suggestion.text, isOn: Binding {
                                    workspace.draft(draft.id)?.suggestions.first { $0.id == suggestion.id }?.isSelected ?? false
                                } set: { selected in
                                    workspace.pane = .assistant
                                    workspace.updateDraft(draft.id) { item in
                                        if let index = item.suggestions.firstIndex(where: { $0.id == suggestion.id }) {
                                            item.suggestions[index].isSelected = selected
                                        }
                                    }
                                })
                                .tint(palette.accent)
                            }
                        }
                    }
                    if let error = workspace.draftError {
                        Text(error).foregroundStyle(.red)
                    }
                }
                .padding(12)
            }
            .scrollDismissesKeyboard(.interactively)

            sectionDivider
            ViewThatFits(in: .horizontal) {
                HStack {
                    draftBack
                    Spacer()
                    draftConfirm(draft)
                }
                VStack(alignment: .leading) {
                    draftBack
                    draftConfirm(draft)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 4)
        }
        .background(palette.paper)
    }

    private var sectionDivider: some View {
        Rectangle()
            .fill(palette.line)
            .frame(height: 1)
            .accessibilityHidden(true)
    }

    private func draftTextField(_ title: LocalizedStringKey, text: Binding<String>,
                                axis: Axis = .horizontal) -> some View {
        TextField(title, text: text, axis: axis)
            .textFieldStyle(.plain)
            .padding(9)
            .background(palette.surface, in: RoundedRectangle(cornerRadius: 8))
            .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(palette.line) }
    }

    private var draftBack: some View {
        Button("返回对话") {
            workspace.pane = .assistant
            workspace.returnToConversation()
        }
        .frame(minHeight: 44)
    }

    private func draftConfirm(_ draft: TaskConversationDraft) -> some View {
        Button {
            workspace.pane = .assistant
            let previous = workspace.messages.last?.id
            workspace.confirm(draft.id, version: draft.version)
            if workspace.reviewID == nil, let receipt = workspace.messages.last?.id, receipt != previous {
                confirmationReceipt = receipt
            }
        } label: {
            Text(draft.intent == .add ? "确认添加" : "确认修改")
                .foregroundStyle(palette.onAccent)
                .frame(minHeight: 44)
        }
        .buttonStyle(.borderedProminent)
        .disabled(draft.cleanTitle.isEmpty)
        .accessibilityIdentifier("draft.confirm")
    }

    private func draftDateRow(_ title: LocalizedStringKey, value: Binding<Date?>, components: DatePickerComponents) -> some View {
        let dateOnly = components == .date
        let initial = dateOnly ? workspace.calendar.startOfDay(for: workspace.now) : workspace.now.addingTimeInterval(3_600)
        return HStack {
            if value.wrappedValue != nil {
                DatePicker(title, selection: Binding {
                    value.wrappedValue ?? initial
                } set: { date in
                    value.wrappedValue = dateOnly ? workspace.calendar.startOfDay(for: date) : date
                }, displayedComponents: components)
                Button { value.wrappedValue = nil } label: {
                    Image(systemName: "xmark.circle").frame(minWidth: 36, minHeight: 44)
                }
                .accessibilityLabel("清除")
            } else {
                Button {
                    value.wrappedValue = initial
                } label: {
                    LabeledContent(title) {
                        Label("未设置", systemImage: "plus")
                    }
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func draftTags(_ draft: TaskConversationDraft) -> some View {
        let selection = draftBinding(draft, \.tagIDs)
        let selected = workspace.tags.filter { draft.tagIDs.contains($0.id) }.map(\.name)
        return LabeledContent("标签") {
            Menu {
                ForEach(workspace.tags) { tag in
                    Toggle(tag.name, isOn: Binding {
                        selection.wrappedValue.contains(tag.id)
                    } set: { added in
                        if added { selection.wrappedValue.insert(tag.id) }
                        else { selection.wrappedValue.remove(tag.id) }
                    })
                }
            } label: {
                Text(selected.isEmpty ? String(localized: "未选择") : selected.joined(separator: "、"))
                    .lineLimit(1)
                    .frame(minHeight: 44)
            }
        }
    }

    private func draftBinding<Value>(
        _ draft: TaskConversationDraft, _ keyPath: WritableKeyPath<TaskConversationDraft, Value>
    ) -> Binding<Value> {
        Binding {
            (workspace.draft(draft.id) ?? draft)[keyPath: keyPath]
        } set: { value in
            workspace.pane = .assistant
            workspace.updateDraft(draft.id) { $0[keyPath: keyPath] = value }
        }
    }
}
