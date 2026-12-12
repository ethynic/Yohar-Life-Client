import SwiftUI

struct TaskConversationView: View {
    let messages: [TaskIntake.ConversationMessage]
    let quickReplies: [String]
    let pending: Bool
    let issue: String?
    @Binding var reply: String
    let canSend: Bool
    let remainingToday: Int
    let receiptID: UUID?
    let reviewSummary: MainTaskConversation.ReviewSummary?
    let send: (String) -> Void
    let choose: (String) -> Void
    let summarize: () -> Void
    let retry: (() -> Void)?
    let configure: (() -> Void)?
    let viewDraft: (() -> Void)?
    let capture: (() -> Void)?
    let deadlineChoices: [MainTaskConversation.DeadlineChoice]
    let chooseDeadline: (UUID) -> Void
    let viewDeadline: (() -> Void)?
    let collapse: () -> Void
    let end: () -> Void
    @FocusState private var replyFocused: Bool
    @Environment(\.desktopPalette) private var desktopPalette
    @Environment(\.locale) private var locale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var lastExample: (original: String, inserted: String)?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Yohar 助理")
                    .font(.title2.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Button("返回 Today", action: collapse).buttonStyle(.borderless)
            }
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        if messages.isEmpty && canSend { welcome }
                        ForEach(messages) { message in
                            messageRow(message)
                        }
                        if let reviewSummary {
                            if let viewDeadline {
                                reviewCard(reviewSummary, status: "修改待确认", action: viewDeadline)
                            } else if let viewDraft {
                                reviewCard(reviewSummary, status: "待确认", action: viewDraft)
                            }
                        }
                        ForEach(quickReplies, id: \.self) { option in
                            Button { choose(option) } label: {
                                Text(verbatim: option)
                            }
                            .buttonStyle(.bordered)
                            .disabled(pending)
                        }
                        ForEach(deadlineChoices) { choice in
                            Button { chooseDeadline(choice.id) } label: {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(verbatim: choice.title)
                                    Text(verbatim: choice.details).font(.caption).foregroundStyle(.secondary)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .buttonStyle(.bordered)
                            .disabled(!canSend)
                        }
                        if pending {
                            HStack(spacing: 7) {
                                if reduceMotion {
                                    Image(systemName: "ellipsis").accessibilityHidden(true)
                                } else {
                                    ProgressView().controlSize(.small).accessibilityHidden(true)
                                }
                                Text("正在回复…")
                            }
                            .font(.callout)
                            .foregroundStyle(.secondary)
                        }
                        Color.clear.frame(height: 0).id("latest-message")
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .defaultScrollAnchor(.bottom)
                .onChange(of: messages.last?.id) {
                    proxy.scrollTo("latest-message", anchor: .bottom)
                }
                .onChange(of: pending) {
                    proxy.scrollTo("latest-message", anchor: .bottom)
                }
            }
            Divider()
            if messages.isEmpty && !canSend {
                Text("添加模型后使用助理")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            if let issue {
                Text(verbatim: issue)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            if retry != nil || configure != nil {
                HStack {
                    if let retry { Button("重试", action: retry) }
                    if let configure { Button("配置模型", action: configure) }
                }
            }
            if canSend {
                HStack(spacing: 8) {
                    TextField("回复助理", text: $reply)
                        .focused($replyFocused)
                        .onSubmit { if !pending { send(reply) } }
                        .accessibilityIdentifier("mainAssistantReply")
                    Button("发送") { send(reply) }
                        .buttonStyle(.borderedProminent)
                        .disabled(pending || reply.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                Button("总结今天", action: summarize)
                    .disabled(pending)
                    .accessibilityIdentifier("summarizeTodayWithAssistant")
            }
            HStack(spacing: 10) {
                if let capture { Button("直接记下来", action: capture) }
                Spacer(minLength: 0)
                Button("结束对话", action: end).buttonStyle(.borderless)
            }
        }
        .padding(20)
        .onAppear { replyFocused = canSend }
        .onChange(of: canSend) { _, canSend in
            if canSend { replyFocused = true }
        }
    }

    private var welcome: some View {
        TimelineView(.everyMinute) { context in
            let hour = Calendar.autoupdatingCurrent.component(.hour, from: context.date)
            let greeting: LocalizedStringKey = hour < 11 ? "早上好" : hour < 18 ? "你好" : "晚上好"
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) {
                    let start = desktopPalette?.voiceStart ?? .accentColor
                    let end = desktopPalette?.voiceEnd ?? .accentColor
                    Image(systemName: "sparkles")
                        .font(.system(size: 19, weight: .medium))
                        .foregroundStyle(.primary)
                        .frame(width: 40, height: 40)
                        .background(LinearGradient(colors: [start.opacity(0.39), end.opacity(0.17)],
                                                   startPoint: .topLeading, endPoint: .bottomTrailing), in: Circle())
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(greeting)
                            .font(.title3.weight(.semibold))
                            .accessibilityAddTraits(.isHeader)
                            .accessibilityIdentifier("mainAssistantGreeting")
                        if remainingToday > 0 {
                            Text("今天还有 \(remainingToday) 项待处理。想先理一理哪件？")
                        } else {
                            Text("有什么想记下来，或想一起理清的？")
                        }
                    }
                }
                Text("示例")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Button("提醒抢演唱会门票") {
                    insertExample(String(localized: "周五中午 12 点提醒我抢周杰伦演唱会的门票。", locale: locale))
                }
                Button("列一份聚会准备清单") {
                    insertExample(String(localized: "周六晚上 6 点朋友来家里聚会，帮我列一下要提前准备什么。", locale: locale))
                }
            }
            .padding(.vertical, 8)
        }
    }

    private func insertExample(_ example: String) {
        let original = lastExample.flatMap { $0.inserted == reply ? $0.original : nil } ?? reply
        let inserted = original.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? example : original + (original.hasSuffix(" ") ? "" : " ") + example
        reply = inserted
        lastExample = (original, inserted)
        replyFocused = true
    }

    private func messageRow(_ message: TaskIntake.ConversationMessage) -> some View {
        let user = message.role == .user
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 5) {
                if message.id == receiptID {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.tint)
                        .accessibilityHidden(true)
                }
                Text(user ? "你" : "智能体")
                    .foregroundStyle(.secondary)
            }
            .font(.caption.weight(.semibold))
            Text(verbatim: message.text)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.tint.opacity(user ? 0.09 : 0), in: .rect(cornerRadius: 9))
        .id(message.id)
    }

    private func reviewCard(_ summary: MainTaskConversation.ReviewSummary, status: LocalizedStringKey,
                            action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "checklist").foregroundStyle(.tint).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: summary.title).font(.callout.weight(.semibold))
                    if let day = summary.plannedOn?.date() {
                        Text("安排 \(day.formatted(.dateTime.month().day().locale(locale)))")
                    }
                    if let day = summary.dueOn?.date() {
                        Text("截止 \(day.formatted(.dateTime.month().day().locale(locale)))")
                    }
                    if let reminder = summary.reminderAt {
                        Text("提醒 \(reminder.formatted(.dateTime.month().day().hour().minute().locale(locale)))")
                    }
                    Text(status).foregroundStyle(.tint)
                }
                .font(.caption)
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.caption).accessibilityHidden(true)
            }
            .padding(4)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
        }
        .buttonStyle(.bordered)
        .accessibilityIdentifier("mainAssistantReviewCard")
    }

}


struct MainAssistantDeadlineView: View {
    let task: TaskRecord
    @Binding var day: Date
    let issue: String?
    let canConfirm: Bool
    let back: () -> Void
    let confirm: () -> Void
    @Environment(\.locale) private var locale

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("确认修改截止日期")
                .font(.title2.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
            Text(verbatim: task.title).font(.headline)
            LabeledContent("原截止日期") {
                if let previous = task.dueOn?.date() {
                    Text(previous.formatted(.dateTime.year().month().day().locale(locale)))
                } else {
                    Text("未设置")
                }
            }
            DatePicker("新截止日期", selection: $day, displayedComponents: .date)
                .accessibilityIdentifier("mainAssistantNewDeadline")
            if let issue {
                Text(verbatim: issue).font(.callout).foregroundStyle(.secondary)
            }
            HStack {
                Button("返回对话", action: back)
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button("确认修改", action: confirm)
                    .buttonStyle(.borderedProminent)
                    .disabled(!canConfirm)
                    .accessibilityIdentifier("confirmMainAssistantDeadline")
            }
            Spacer()
        }
        .padding(20)
    }
}
