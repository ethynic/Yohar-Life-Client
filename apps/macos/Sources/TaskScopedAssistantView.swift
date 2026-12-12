import SwiftUI

struct TaskScopedAssistantView: View {
    @Bindable var thread: ScopedTaskAssistantThread
    let task: TaskRecord?
    let title: String
    let compact: Bool
    let needsModel: Bool
    let send: (String) -> Bool
    let retry: () -> Void
    let saveSuggestion: (UUID) -> Bool
    let configure: () -> Void
    let close: () -> Void

    @FocusState private var messageFocused: Bool
    @Environment(\.locale) private var locale

    private var canSend: Bool {
        task != nil && !thread.pending && (thread.issue == nil || thread.issue == .modelRequired)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            heading
            Divider()
            messageList
            Divider()
            feedback
            composer
        }
        .padding(20)
        .onAppear { messageFocused = task != nil }
        .onChange(of: compact) { _, compact in
            if compact && task != nil { messageFocused = true }
        }
    }

    private var heading: some View {
        VStack(alignment: .leading, spacing: 8) {
            if compact {
                Button(action: close) { Label("返回任务", systemImage: "chevron.left") }
                    .buttonStyle(.borderless)
                    .accessibilityIdentifier("returnToTask")
            }
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "sparkle")
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(.tint)
                    .frame(width: 34, height: 34)
                    .background(.tint.opacity(0.12), in: .rect(cornerRadius: 9))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text("任务助理")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(verbatim: title)
                        .font(.title3.weight(.semibold))
                        .accessibilityAddTraits(.isHeader)
                        .accessibilityIdentifier("taskAssistantTitle")
                }
                Spacer(minLength: 0)
                if !compact {
                    Button(action: close) { Image(systemName: "xmark") }
                        .buttonStyle(.borderless)
                        .help("收起助理")
                        .accessibilityLabel("收起助理")
                        .accessibilityIdentifier("returnToTask")
                }
            }
            if let due = task?.dueOn?.date() {
                Label {
                    Text("\(due.formatted(.dateTime.month().day().locale(locale)))截止")
                } icon: {
                    Image(systemName: "calendar")
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            if let notes = task?.notes, !notes.isEmpty {
                DisclosureGroup("查看任务备注") {
                    ScrollView {
                        Text(verbatim: notes)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 104)
                    .padding(.top, 4)
                }
                .font(.callout)
            }
        }
    }

    private var messageList: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if thread.messages.isEmpty, task != nil {
                        TaskTagWrap {
                            Button("这项任务怎么开始？") { _ = send(String(localized: "这项任务怎么开始？")) }
                                .disabled(!canSend)
                            Button("帮我在备注里加一句") {
                                thread.draft = thread.draft.isEmpty
                                    ? String(localized: "备注加上") : thread.draft + "\n" + String(localized: "备注加上")
                                messageFocused = true
                            }
                        }
                    }
                    ForEach(thread.messages) { message in
                        bubble(message)
                    }
                    Color.clear.frame(height: 1).id("latestTaskAssistantMessage")
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 2)
            }
            .defaultScrollAnchor(.bottom)
            .onChange(of: thread.messages.last?.id) {
                proxy.scrollTo("latestTaskAssistantMessage", anchor: .bottom)
            }
        }
    }

    private func bubble(_ message: ScopedTaskAssistantMessage) -> some View {
        let fromUser = message.role == .user
        return VStack(alignment: .leading, spacing: 7) {
            Text(fromUser ? "你" : "助理")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            Text(verbatim: message.text)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            if let note = message.suggestedNote, !message.text.contains(note) {
                Text(verbatim: note)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if thread.messages.last?.id == message.id, !message.choices.isEmpty {
                TaskTagWrap {
                    ForEach(Array(message.choices.enumerated()), id: \.offset) { _, choice in
                        Button { _ = send(choice) } label: { Text(verbatim: choice) }
                            .disabled(!canSend)
                    }
                }
            }
            if thread.activeSuggestionID == message.id, message.suggestedNote != nil {
                Button("记到备注") { _ = saveSuggestion(message.id) }
                    .disabled(!canSend)
            }
        }
        .padding(10)
        .background(.tint.opacity(fromUser ? 0.13 : 0.055), in: .rect(cornerRadius: 10))
        .frame(maxWidth: .infinity, alignment: fromUser ? .trailing : .leading)
    }

    @ViewBuilder
    private var feedback: some View {
        if thread.pending {
            HStack(spacing: 7) {
                ProgressView().controlSize(.small)
                Text("助理正在回复…")
            }
            .font(.callout)
            .foregroundStyle(.secondary)
        } else if task == nil {
            Text("任务或会话暂不可用。")
                .font(.callout)
                .foregroundStyle(.secondary)
        } else if let issue = thread.issue {
            Text(verbatim: issue.message)
                .font(.callout)
                .foregroundStyle(.secondary)
            TaskTagWrap {
                if let title = issue.retryTitle {
                    Button(action: retry) { Text(verbatim: title) }
                } else if issue == .modelRequired, !needsModel {
                    Button("重试", action: retry)
                }
                if needsModel { Button("配置模型", action: configure) }
                if issue != .unavailable { Button("取消本次操作", action: thread.dismissIssue) }
            }
        } else if needsModel {
            Button("配置模型", action: configure)
        }
    }

    private var composer: some View {
        HStack(alignment: .bottom, spacing: 8) {
            ZStack(alignment: .topLeading) {
                if thread.draft.isEmpty {
                    Text("和助理聊聊这项任务")
                        .foregroundStyle(.secondary)
                        .padding(.top, 5)
                        .padding(.leading, 7)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
                TextEditor(text: $thread.draft)
                    .scrollContentBackground(.hidden)
                    .focused($messageFocused)
                    .accessibilityLabel("给任务助理发消息")
                    .accessibilityIdentifier("taskAssistantComposer")
                    .onKeyPress(.return, phases: .down) { press in
                        let composing = (NSApp.keyWindow?.firstResponder as? NSTextView)?.hasMarkedText() == true
                        guard press.modifiers.intersection([.shift, .command, .option, .control]).isEmpty,
                              !composing else { return .ignored }
                        sendDraft()
                        return .handled
                    }
                    .padding(2)
            }
            .frame(height: 63)
            .background(.background, in: .rect(cornerRadius: 8))
            .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(.quaternary) }

            Button("发送", action: sendDraft)
                .buttonStyle(.borderedProminent)
                .disabled(!canSend || thread.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .accessibilityIdentifier("sendTaskAssistantMessage")
        }
        .disabled(task == nil)
    }

    private func sendDraft() {
        guard canSend,
              (NSApp.keyWindow?.firstResponder as? NSTextView)?.hasMarkedText() != true else { return }
        if send(thread.draft) { messageFocused = true }
    }
}
