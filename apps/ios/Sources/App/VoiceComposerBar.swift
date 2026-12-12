import SwiftUI
import UIKit

struct VoiceComposerBar: View {
    nonisolated private static let coordinateSpace = "assistant.voiceComposer"

    @Bindable var workspace: Workspace
    let voice: VoiceComposerState
    let palette: WorkspacePalette
    let visible: Bool
    let focusRequest: Int
    let dismissRequest: Int
    var onInteractionChanged: (Bool) -> Void = { _ in }

    @AppStorage("speechInputLanguage") private var speechLanguage: SpeechLanguagePreference = .system
    @FocusState private var focused: Bool
    @State private var editing = false
    @State private var queuedVoiceEdit = false
    @State private var voiceRoute: WorkspaceAssistantRoute?
    @State private var entryFrame = CGRect.null
    @State private var cancelFrame = CGRect.null
    @State private var editFrame = CGRect.null
    @State private var holdHome: CGRect?

    private var showsRecording: Bool {
        visible && voiceRoute == workspace.assistantRoute && voice.isPresentingRecording
    }

    private var recordingActive: Bool { showsRecording && voice.isVoiceInteractionActive }

    var body: some View {
        let route = workspace.assistantRoute
        let canSend = !showsRecording && voice.allowsTyping && workspace.canSendAssistantMessage(at: route)
            && !workspace.assistantDraft(at: route).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        VStack(spacing: 6) {
            if voiceRoute == route, !voice.isPresentingRecording, let notice = voice.notice {
                Text(verbatim: notice)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("assistant.voice.notice")
            }
            HStack(alignment: .bottom, spacing: 6) {
                Group {
                    if editing {
                        TextField("消息文字", text: Binding(
                            get: { workspace.assistantDraft(at: route) },
                            set: { workspace.setAssistantDraft($0, at: route) }
                        ), prompt: Text(verbatim: ""), axis: .vertical)
                            .textFieldStyle(.plain)
                            .lineLimit(1...4)
                            .focused($focused)
                            .padding(.horizontal, 10)
                            .frame(minHeight: 44)
                            .accessibilityIdentifier("assistant.composer")
                    } else {
                        entry
                    }
                }

                Button {
                    guard workspace.sendAssistantDraft(at: route) else { return }
                    focused = false
                    editing = false
                    voice.clearNotice()
                } label: {
                    Image(systemName: "arrow.up")
                        .font(.headline)
                        .foregroundStyle(canSend ? palette.onAccent : Color.secondary)
                        .frame(width: 44, height: 44)
                        .background(canSend ? palette.accent : palette.wash, in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("发送")
                .accessibilityIdentifier("assistant.send")
                .disabled(!canSend)
                .opacity(showsRecording ? 0 : 1)
                .accessibilityHidden(showsRecording)
            }
            .padding(4)
            .background(showsRecording ? Color.clear : palette.surface, in: RoundedRectangle(cornerRadius: 16))
            .overlay {
                if showsRecording {
                    VoiceHoldHandle(palette: palette)
                } else {
                    RoundedRectangle(cornerRadius: 16).strokeBorder(focused ? palette.accent : palette.line)
                        .allowsHitTesting(false)
                }
            }
            .overlay(alignment: .top) {
                if showsRecording {
                    VoiceRecordingPlacement(voice: voice, palette: palette, coordinateSpace: Self.coordinateSpace,
                                            forTaskCreation: false, allowsEditing: true,
                                            cancelFrame: $cancelFrame, editFrame: $editFrame)
                }
            }
        }
        .coordinateSpace(name: Self.coordinateSpace)
        .onChange(of: recordingActive) { _, active in onInteractionChanged(active) }
        .onDisappear { onInteractionChanged(false) }
        .onChange(of: editing) { _, isEditing in
            if isEditing { focused = true }
        }
        .onChange(of: focused) { _, isFocused in
            if isFocused { workspace.pane = .assistant }
            else { editing = false }
        }
        .onChange(of: focusRequest) { _, _ in startEditing() }
        .onChange(of: dismissRequest) { _, _ in dismissEditing() }
        .onChange(of: voice.editRequest) { _, _ in
            guard visible && voiceRoute == workspace.assistantRoute else { return }
            if voice.isPresentingRecording { queuedVoiceEdit = true }
            else { startEditing() }
        }
        .onChange(of: voice.isPresentingRecording) { _, presenting in
            guard !presenting && queuedVoiceEdit else { return }
            queuedVoiceEdit = false
            if visible && voiceRoute == workspace.assistantRoute { startEditing() }
        }
        .onChange(of: workspace.assistantRoute) { _, _ in
            queuedVoiceEdit = false
            focused = false
            editing = false
        }
        .onChange(of: visible) { _, isVisible in
            if !isVisible {
                holdHome = nil
                queuedVoiceEdit = false
                dismissEditing()
            }
        }
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                if focused {
                    Spacer()
                    Button("完成") {
                        dismissEditing()
                    }
                    .accessibilityIdentifier("assistant.dismissKeyboard")
                }
            }
        }
        .sensoryFeedback(.impact(weight: .light), trigger: voice.phase) { _, next in
            next == .listening
        }
        .sensoryFeedback(.selection, trigger: voice.targetEntry)
    }

    private var entry: some View {
        let draft = workspace.assistantDraft(at: workspace.assistantRoute)
        return Group {
            if draft.isEmpty {
                Text("轻点打字 · 长按说话").foregroundStyle(.secondary)
            } else {
                Text(verbatim: draft).lineLimit(2)
            }
        }
        .opacity(showsRecording ? 0 : 1)
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .overlay { HoldToTalkSurface(onTap: startEditing, onHold: handleHold) }
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Self.coordinateSpace)) } action: { entryFrame = $0 }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("assistant.voiceEntry")
        .accessibilityAction(.default) { startEditing() }
        .accessibilityAction(named: Text("开始听写")) { begin(accessible: true) }
        .accessibilityAction(named: Text("结束听写")) { voice.end(.edit) }
        .accessibilityAction(named: Text("取消听写")) { voice.end(.cancel) }
    }

    private func startEditing() {
        guard workspace.canUseAssistant, voice.allowsTyping, visible else { return }
        if voice.phase == .installing { voice.end(.keep) }
        voice.clearNotice()
        editing = true
        focused = true
    }

    private func dismissEditing() {
        guard editing || focused else { return }
        focused = false
        editing = false
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }

    private func begin(accessible: Bool = false) {
        guard workspace.canUseAssistant, visible, voice.phase == .idle else { return }
        cancelFrame = .null
        editFrame = .null
        queuedVoiceEdit = false
        let origin = workspace.assistantRoute
        let datasetID = workspace.assistantDatasetID
        let draft = workspace.assistantDraft(at: origin)
        voiceRoute = origin
        workspace.pane = .assistant
        voice.begin(language: speechLanguage.resolvedLanguage(),
                    hasDraft: !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                    accessible: accessible) { value, action in
            workspace.receiveAssistantTranscript(value, at: origin, datasetID: datasetID, shouldSend: action == .send)
        }
    }

    private func handleHold(_ state: UIGestureRecognizer.State, at point: CGPoint) {
        if state == .began && voice.phase == .idle {
            begin()
            if voice.phase != .idle { holdHome = entryFrame }
            return
        }
        guard let holdHome else { return }
        if state == .cancelled || state == .failed {
            self.holdHome = nil
            voice.interrupt()
            return
        }
        let location = CGPoint(x: entryFrame.minX + point.x, y: entryFrame.minY + point.y)
        let geometry = VoiceHoldGeometry(home: holdHome, cancel: cancelFrame, edit: editFrame, homeSlop: 16)
        let action = geometry.target(at: location, homeAction: voice.homeAction, outsideAction: .keep)
        if state == .changed { voice.move(to: action) }
        if state == .ended {
            self.holdHome = nil
            voice.end(action)
        }
    }
}

struct NewTaskVoiceEntry: View {
    let workspace: Workspace
    let detailID: UUID
    let palette: WorkspacePalette
    let visible: Bool
    let formKeyboardFocused: Bool
    let split: Bool
    let configureModel: () -> Void
    var onInteractionChanged: (Bool) -> Void = { _ in }

    @AppStorage("speechInputLanguage") private var speechLanguage: SpeechLanguagePreference = .system
    @Environment(\.scenePhase) private var scenePhase
    @State private var voice = VoiceComposerState(makeCapture: { AppleVoiceCapture() }, preservesInterruptedTranscript: false)
    @State private var editedTranscript: String?
    @State private var parsing: Task<Void, Never>?
    @State private var notice: LocalizedStringKey?
    @State private var retrySource: String?
    @State private var needsModelSettings = false

    private var modelReady: Bool { workspace.models?.assistantProvider != nil }

    var body: some View {
        let canHold = voice.isPresentingRecording || (editedTranscript == nil && parsing == nil
            && workspace.taskDetail?.voiceNeedsSave != true && modelReady && !needsModelSettings)
        return VStack(spacing: 8) {
            if !formKeyboardFocused {
                HStack(spacing: 9) {
                    Rectangle().fill(palette.line).frame(height: 1).accessibilityHidden(true)
                    Text("或者告诉我你想做什么")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .layoutPriority(1)
                    Rectangle().fill(palette.line).frame(height: 1).accessibilityHidden(true)
                }
                .fixedSize(horizontal: false, vertical: true)
                if let notice, !voice.isPresentingRecording {
                    Text(notice).font(.footnote).foregroundStyle(.secondary)
                        .accessibilityIdentifier("task.detail.voiceNotice")
                } else if let voiceNotice = voice.notice, !voice.isPresentingRecording {
                    Text(verbatim: voiceNotice).font(.footnote).foregroundStyle(.secondary)
                        .accessibilityIdentifier("task.detail.voiceNotice")
                }
                if canHold {
                    if let retrySource, !voice.isPresentingRecording {
                        Button("重试整理") { parse(retrySource) }
                            .font(.subheadline.weight(.semibold))
                            .frame(minHeight: 44)
                            .accessibilityIdentifier("task.detail.voiceRetry")
                    }
                    holdEntry
                } else if editedTranscript != nil {
                    transcriptEditor
                } else if parsing != nil {
                    ProgressView("正在整理任务…")
                        .frame(maxWidth: .infinity, minHeight: 48)
                        .accessibilityIdentifier("task.detail.voiceParsing")
                } else if workspace.taskDetail?.voiceNeedsSave == true {
                    Button {
                        workspace.saveNewVoiceTask(detailID: detailID)
                    } label: {
                        entryLabel("重试保存")
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("task.detail.voiceRetrySave")
                } else {
                    Button(action: configureModel) {
                        entryLabel(needsModelSettings ? "检查模型设置" : "添加模型")
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("task.detail.voiceConfigure")
                }
            }
        }
        .onChange(of: visible) { _, visible in if !visible { suspend() } }
        .onChange(of: split) { _, _ in voice.interrupt() }
        .onChange(of: scenePhase) { _, phase in if phase != .active { voice.interrupt() } }
        .onChange(of: modelReady) { _, ready in if !ready { suspend() } }
        .onChange(of: voice.isVoiceInteractionActive) { _, active in onInteractionChanged(active) }
        .onDisappear {
            suspend()
            onInteractionChanged(false)
        }
    }

    private var holdEntry: some View {
        TaskVoiceHoldButton(voice: voice, palette: palette, visible: visible, onBegin: begin)
    }

    private var transcriptEditor: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("编辑转写").font(.subheadline.weight(.semibold))
            TextField("转写文字", text: Binding(
                get: { editedTranscript ?? "" }, set: { editedTranscript = $0 }
            ), axis: .vertical)
                .lineLimit(2...5)
                .textFieldStyle(.roundedBorder)
                .accessibilityIdentifier("task.detail.voiceTranscriptEditor")
            HStack {
                Button("取消") { editedTranscript = nil }
                Spacer()
                Button("继续整理") {
                    guard let text = editedTranscript?.trimmingCharacters(in: .whitespacesAndNewlines),
                          !text.isEmpty else { return }
                    editedTranscript = nil
                    parse(text)
                }
                .disabled(editedTranscript?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false)
            }
            .buttonStyle(.bordered)
            .controlSize(.large)
        }
    }

    private func entryLabel(_ title: LocalizedStringKey) -> some View {
        Text(title).font(.subheadline.weight(.semibold))
            .foregroundStyle(palette.accent)
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity, minHeight: 48)
            .background(palette.wash, in: .rect(cornerRadius: 13))
            .overlay { RoundedRectangle(cornerRadius: 13).strokeBorder(palette.line).allowsHitTesting(false) }
    }

    private func begin() {
        guard visible, modelReady, parsing == nil, voice.phase == .idle else { return }
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        notice = nil
        retrySource = nil
        voice.begin(language: speechLanguage.resolvedLanguage(), hasDraft: false) { value, action in
            if action == .send { parse(value) }
            if action == .edit { editedTranscript = value }
        }
    }

    private func parse(_ source: String) {
        guard parsing == nil else { return }
        retrySource = nil
        notice = nil
        parsing = Task {
            do {
                try await workspace.createTaskFromVoice(source, detailID: detailID)
                try Task.checkCancellation()
                if workspace.taskDetail?.voiceNeedsSave == true {
                    notice = "任务尚未保存，已保留整理后的内容。"
                }
            } catch {
                guard !Task.isCancelled else { return }
                if !(error is CancellationError) { handleParseFailure(error, source: source) }
            }
            parsing = nil
        }
    }

    private func handleParseFailure(_ error: Error, source: String) {
        switch error as? CloudTaskModelError {
        case .unclear:
            notice = "没能听清要创建哪一项任务，请再说一次。"
        case .invalidKey, .keyMissing, .keyStorage, .rejectedKey:
            notice = "模型或密钥不可用，请检查模型设置。"
            needsModelSettings = true
        case .quota:
            notice = "模型额度或请求频率受限，可以稍后重试。"
            retrySource = source
        case .invalidResponse:
            notice = "模型返回的任务内容无法读取，可以重试。"
            retrySource = source
        case .requestFailed:
            notice = "模型服务未接受整理请求，可以重试。"
            retrySource = source
        default:
            notice = "暂时无法连接模型，请检查网络后重试。"
            retrySource = source
        }
    }

    private func suspend() {
        voice.interrupt()
        parsing?.cancel()
        parsing = nil
    }
}

private struct HoldToTalkSurface: UIViewRepresentable {
    let onTap: (() -> Void)?
    let onHold: (UIGestureRecognizer.State, CGPoint) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isAccessibilityElement = false
        let hold = UILongPressGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.hold(_:)))
        hold.minimumPressDuration = 0.30
        hold.allowableMovement = 20
        view.addGestureRecognizer(hold)
        if onTap != nil {
            let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.tap))
            tap.require(toFail: hold)
            view.addGestureRecognizer(tap)
        }
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) { context.coordinator.parent = self }

    @MainActor final class Coordinator: NSObject {
        var parent: HoldToTalkSurface
        init(_ parent: HoldToTalkSurface) { self.parent = parent }
        @objc func tap() { parent.onTap?() }
        @objc func hold(_ recognizer: UILongPressGestureRecognizer) {
            parent.onHold(recognizer.state, recognizer.location(in: recognizer.view))
        }
    }
}

struct TaskVoiceHoldButton: View {
    let voice: VoiceComposerState
    let palette: WorkspacePalette
    let visible: Bool
    var allowsEditing = true
    var identifier = "task.detail.voiceEntry"
    var title: LocalizedStringKey = "长按说话"
    var trailingCoverage: CGFloat = 0
    let onBegin: () -> Void

    @State private var entryFrame = CGRect.null
    @State private var cancelFrame = CGRect.null
    @State private var editFrame = CGRect.null
    @State private var holdHome: CGRect?

    var body: some View {
        let showsRecording = visible && voice.isPresentingRecording
        return Label(title, systemImage: "waveform")
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(palette.accent)
            .opacity(showsRecording ? 0 : 1)
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity, minHeight: 48)
            .background(showsRecording ? Color.clear : palette.wash, in: .rect(cornerRadius: 13))
            .overlay {
                if showsRecording {
                    VoiceHoldHandle(palette: palette).offset(x: trailingCoverage / 2)
                } else {
                    RoundedRectangle(cornerRadius: 13)
                        .strokeBorder(palette.line)
                        .allowsHitTesting(false)
                }
            }
            .overlay { HoldToTalkSurface(onTap: nil, onHold: handleHold) }
            .onGeometryChange(for: CGRect.self) {
                $0.frame(in: .named(identifier))
            } action: { entryFrame = $0 }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isButton)
            .accessibilityIdentifier(identifier)
            .accessibilityAction(.default) {
                if voice.phase == .idle { begin() }
                else { voice.end(.send) }
            }
            .accessibilityAction(named: Text("开始听写")) { begin() }
            .accessibilityAction(named: Text("结束并整理")) { voice.end(.send) }
            .accessibilityAction(named: Text("取消听写")) { voice.end(.cancel) }
            .overlay(alignment: .top) {
                if showsRecording {
                    VoiceRecordingPlacement(voice: voice, palette: palette, coordinateSpace: identifier,
                                            forTaskCreation: true, allowsEditing: allowsEditing,
                                            trailingCoverage: trailingCoverage, cancelFrame: $cancelFrame, editFrame: $editFrame)
                }
            }
            .coordinateSpace(name: identifier)
            .sensoryFeedback(.impact(weight: .light), trigger: voice.phase) { _, phase in phase == .listening }
            .sensoryFeedback(.selection, trigger: voice.targetEntry)
    }

    private func begin() {
        guard visible, voice.phase == .idle else { return }
        cancelFrame = .null
        editFrame = .null
        onBegin()
    }

    private func handleHold(_ state: UIGestureRecognizer.State, at point: CGPoint) {
        if state == .began && voice.phase == .idle {
            begin()
            if voice.phase != .idle { holdHome = entryFrame }
            return
        }
        guard let holdHome else { return }
        if state == .cancelled || state == .failed {
            self.holdHome = nil
            voice.interrupt()
            return
        }
        let location = CGPoint(x: entryFrame.minX + point.x, y: entryFrame.minY + point.y)
        let geometry = VoiceHoldGeometry(home: holdHome, cancel: cancelFrame, edit: editFrame, homeSlop: 28)
        let action = geometry.target(at: location, homeAction: .send, outsideAction: .cancel)
        if state == .changed { voice.move(to: action) }
        if state == .ended {
            self.holdHome = nil
            voice.end(action)
        }
    }
}

struct VoiceBackgroundTreatment: ViewModifier {
    let active: Bool

    func body(content: Content) -> some View {
        content
            .blur(radius: active ? 3 : 0)
            .opacity(active ? 0.68 : 1)
            .allowsHitTesting(!active)
            .accessibilityHidden(active)
    }
}

private struct VoiceHoldHandle: View {
    let palette: WorkspacePalette

    var body: some View {
        Label("按住说话", systemImage: "mic")
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(palette.accent)
            .padding(.horizontal, 18)
            .frame(minHeight: 44)
            .background(palette.surface, in: Capsule())
            .overlay { Capsule().strokeBorder(palette.line) }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

private struct VoiceRecordingPlacement: View {
    let voice: VoiceComposerState
    let palette: WorkspacePalette
    let coordinateSpace: String
    let forTaskCreation: Bool
    let allowsEditing: Bool
    var trailingCoverage: CGFloat = 0
    @Binding var cancelFrame: CGRect
    @Binding var editFrame: CGRect

    @Environment(\.verticalSizeClass) private var verticalSizeClass

    var body: some View {
        GeometryReader { anchor in
            let available = max(0, anchor.frame(in: .global).minY - 50)
            let compact = verticalSizeClass == .compact || available < 420
            let height = min(compact ? 230 : 318, max(118, available - 6))
            let width = anchor.size.width + trailingCoverage
            VoiceRecordingPanel(voice: voice, palette: palette, coordinateSpace: coordinateSpace,
                                forTaskCreation: forTaskCreation, allowsEditing: allowsEditing, height: height,
                                compact: compact, cancelFrame: $cancelFrame, editFrame: $editFrame)
                .frame(width: width, height: height)
                .position(x: width / 2, y: -height / 2 - 5)
        }
    }
}

private struct VoiceRecordingPanel: View {
    let voice: VoiceComposerState
    let palette: WorkspacePalette
    let coordinateSpace: String
    let forTaskCreation: Bool
    let allowsEditing: Bool
    let height: CGFloat
    let compact: Bool
    @Binding var cancelFrame: CGRect
    @Binding var editFrame: CGRect

    private var canChooseTarget: Bool { voice.phase == .preparing || voice.phase == .listening }
    private var statusIdentifier: String { forTaskCreation ? "task.detail.voiceStatus" : "assistant.voice.status" }

    var body: some View {
        let statusHeight: CGFloat = compact ? 27 : 34
        let actionsHeight: CGFloat = compact ? 57 : 62
        let waveHeight = min(compact ? 96 : 124, max(40, height * 0.39))
        let transcriptHeight = max(20, height - statusHeight - actionsHeight - waveHeight)

        return VStack(spacing: 0) {
            statusLabel
                .frame(height: statusHeight)
                .accessibilityIdentifier(statusIdentifier)
            Text(highlightedTranscript)
                .font((compact ? Font.title3 : Font.title2).weight(.semibold))
                .multilineTextAlignment(.center)
                .lineLimit(3)
                .minimumScaleFactor(0.72)
                .frame(maxWidth: .infinity)
                .frame(height: transcriptHeight)
                .padding(.horizontal, 10)
                .accessibilityHidden(voice.transcript.isEmpty)
                .accessibilityIdentifier(forTaskCreation ? "task.detail.voiceTranscript" : "assistant.voice.transcript")

            HStack(alignment: .top, spacing: 8) {
                target("取消", icon: "xmark", action: .cancel, frame: $cancelFrame)
                releaseAction
                    .frame(maxWidth: .infinity, minHeight: 44)
                if allowsEditing {
                    target("编辑", icon: "pencil", action: .edit, frame: $editFrame)
                } else {
                    Color.clear.frame(width: 44, height: 44).accessibilityHidden(true)
                }
            }
            .frame(height: actionsHeight, alignment: .top)

            VoiceRecordingRibbon(voice: voice, palette: palette)
                .frame(height: waveHeight)
                .padding(.horizontal, -12)
        }
        .frame(maxWidth: .infinity)
        .background {
            Rectangle()
                .fill(.linearGradient(
                    stops: [.init(color: .clear, location: 0),
                            .init(color: palette.paper, location: 0.16),
                            .init(color: palette.paper, location: 1)],
                    startPoint: .top, endPoint: .bottom
                ))
                .padding(.top, -36)
                .padding(.horizontal, -12)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }

    @ViewBuilder private var releaseAction: some View {
        if voice.canCancelInstallation {
            Button("取消准备") { voice.end(.cancel) }
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
        } else {
            Text(releaseHint)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(voice.target == .cancel ? Color.red : palette.accent)
                .lineLimit(1)
                .minimumScaleFactor(0.76)
                .opacity(canChooseTarget ? 1 : 0)
                .accessibilityHidden(!canChooseTarget)
        }
    }

    private var statusLabel: some View {
        Label {
            Text(status).lineLimit(2)
        } icon: {
            Image(systemName: voice.phase == .listening ? "mic.fill" : "waveform")
                .accessibilityHidden(true)
        }
        .font(.footnote.weight(.semibold))
        .foregroundStyle(palette.accent)
        .multilineTextAlignment(.center)
    }

    private func target(_ label: LocalizedStringKey, icon: String, action: VoiceComposerState.Action,
                        frame: Binding<CGRect>) -> some View {
        let selected = voice.target == action
        let cancelling = selected && action == .cancel
        let color = cancelling ? Color.red : palette.accent
        return Button {
            voice.end(action)
        } label: {
            VStack(spacing: 2) {
                Image(systemName: icon)
                    .font(.body.weight(.semibold))
                    .frame(width: 44, height: 44)
                    .foregroundStyle(selected ? (cancelling ? Color.white : palette.onAccent) : color)
                    .background(selected ? color : palette.surface, in: Circle())
                    .overlay { Circle().strokeBorder(selected ? color : palette.line).allowsHitTesting(false) }
                Text(label)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(color)
                    .lineLimit(1)
            }
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!canChooseTarget)
        .accessibilityLabel(label)
        .onGeometryChange(for: CGRect.self) {
            $0.frame(in: .named(coordinateSpace))
        } action: { frame.wrappedValue = $0 }
    }

    private var highlightedTranscript: AttributedString {
        var result = AttributedString(voice.transcript)
        for highlight in VoiceTranscriptHighlights.ranges(in: voice.transcript) {
            if let range = Range(highlight, in: result) {
                result[range].foregroundColor = palette.accent
                result[range].inlinePresentationIntent = .stronglyEmphasized
            }
        }
        return result
    }

    private var status: LocalizedStringKey {
        switch voice.phase {
        case .idle: voice.target == .cancel ? "已取消这次听写。" : "正在整理转写"
        case .finishing: "正在整理转写"
        case .preparing: "正在准备听写"
        case .installing: "正在下载本机语音模型"
        case .listening: "正在听，请说话"
        }
    }

    private var releaseHint: LocalizedStringKey {
        switch voice.target {
        case .send: forTaskCreation ? "松手整理" : "松手发送"
        case .append: "松手追加到草稿"
        case .edit: "松手编辑"
        case .cancel: "松手取消"
        case .keep: "松手保留草稿"
        }
    }
}

private struct VoiceRecordingRibbon: View {
    let voice: VoiceComposerState
    let palette: WorkspacePalette

    var body: some View {
        if let releasedAt = voice.ribbonReleasedAt {
            let elapsed = releasedAt.timeIntervalSince(voice.recordingBeganAt ?? releasedAt)
            VoiceRibbon(palette: palette, level: voice.ribbonReleaseLevel, motion: .releasing(since: releasedAt),
                        cancelling: voice.target == .cancel, phaseOffset: max(0, elapsed * 1.5))
        } else if voice.phase == .listening, let beganAt = voice.recordingBeganAt {
            VoiceRibbon(palette: palette, level: 0, motion: .listening(since: beganAt),
                        meter: voice.meter, cancelling: voice.target == .cancel)
        } else if voice.phase != .finishing {
            VoiceRibbon(palette: palette, level: 0, motion: .still, cancelling: voice.target == .cancel)
        }
    }
}

struct VoiceRibbon: View {
    enum Motion {
        case still
        case listening(since: Date)
        case releasing(since: Date)
    }

    let palette: WorkspacePalette
    let level: Double
    var motion: Motion = .still
    var meter: VoiceMeter?
    var cancelling = false
    var phaseOffset = 0.0

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Group {
            if scenePhase == .active {
                if reduceMotion {
                    drawing(phase: 1, strength: 0.27, collapse: 1, particles: false)
                } else {
                    switch motion {
                    case .still:
                        drawing(phase: 1, strength: max(0.12, level), collapse: 1, particles: false)
                    case let .listening(since):
                        TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { context in
                            let elapsed = max(0, context.date.timeIntervalSince(since))
                            let measured = meter?.level(at: context.date) ?? level
                            let openness = min(1, 0.27 + elapsed * 4)
                            drawing(phase: elapsed * 1.5, strength: strength(for: measured),
                                    collapse: openness, particles: true)
                        }
                    case let .releasing(since):
                        TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { context in
                            let elapsed = max(0, context.date.timeIntervalSince(since))
                            let collapse = pow(max(0, 1 - elapsed / 0.25), 2)
                            drawing(phase: phaseOffset + elapsed * 1.5, strength: strength(for: level),
                                    collapse: collapse, particles: false)
                        }
                    }
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func strength(for measuredLevel: Double) -> Double {
        let normalized = max(0, min(1, (measuredLevel - 0.14) / 0.86))
        return 0.10 + normalized * 0.95
    }

    private var colors: [Color] {
        let rgb: [UInt32]
        if cancelling {
            rgb = [0xEC4264, 0xF45A80, 0xFFB18B, 0xF06082, 0xFE687E]
        } else {
            switch palette.theme {
            case .purple: rgb = [0x5334DD, 0x9855E5, 0xE165C6, 0x8171EF, 0xA680F7]
            case .darkPurple: rgb = [0x8054FF, 0xB68FFF, 0xF384E8, 0xA799FF, 0x67D9FF]
            case .pearlWhite: rgb = [0x455874, 0x746E91, 0x9795AD, 0x657993, 0x667993]
            case .midnightBlack: rgb = [0xA5B3CA, 0xDBE7F5, 0xF6F7FB, 0x97ACC8, 0xC4D4EB]
            case .blue: rgb = [0x285DD5, 0x48B9ED, 0x4062ED, 0x4188F0, 0x18BCCD]
            case .green: rgb = [0x138668, 0x21BD92, 0x59BC8E, 0x29B6AB, 0x168266]
            }
        }
        return rgb.map { value in
            Color(red: Double(value >> 16) / 255,
                  green: Double((value >> 8) & 0xFF) / 255, blue: Double(value & 0xFF) / 255)
        }
    }

    private func drawing(phase: Double, strength: Double, collapse: Double, particles: Bool) -> some View {
        let palette = colors
        let isDark = colorScheme == .dark
        return Canvas(rendersAsynchronously: true) { context, size in
            guard size.width > 1, size.height > 1, collapse > 0 else { return }
            let centerY = size.height * (0.54 + 0.30 * (1 - collapse))
            let glowHeight = max(1, min(size.height * 0.43, centerY - 3, size.height - centerY - 3))
            var glow = context
            glow.translateBy(x: size.width * (0.50 + sin(phase / 2) * 0.11), y: centerY)
            glow.scaleBy(x: size.width * 0.49, y: glowHeight)
            glow.fill(Path(ellipseIn: CGRect(x: -1, y: -1, width: 2, height: 2)), with: .radialGradient(
                Gradient(stops: [
                    .init(color: palette[2].opacity((isDark ? 0.41 : 0.26) * collapse), location: 0),
                    .init(color: palette[3].opacity(0.13 * collapse), location: 0.54),
                    .init(color: palette[3].opacity(0), location: 1)
                ]), center: .zero, startRadius: 0, endRadius: 1
            ))

            let stops = Gradient(colors: palette)
            let tint = GraphicsContext.Shading.linearGradient(
                stops, startPoint: .zero, endPoint: CGPoint(x: size.width, y: 0)
            )
            let reversedTint = GraphicsContext.Shading.linearGradient(
                Gradient(colors: Array(palette.reversed())), startPoint: .zero, endPoint: CGPoint(x: size.width, y: 0)
            )
            for layer in 0..<3 {
                drawRibbon(context, width: size.width, height: size.height, centerY: centerY, layer: layer,
                           phase: phase, strength: strength, collapse: collapse,
                           tint: layer == 1 ? reversedTint : tint, highlight: palette[4], isDark: isDark)
            }

            if particles {
                var dust = Path()
                var sparks = Path()
                for index in 0..<24 {
                    let seed = Double(index)
                    let x = (seed * 0.618_034 + phase * 0.017).truncatingRemainder(dividingBy: 1)
                    let offset = sin(seed * 5 + phase * 1.10) * sin(.pi * x) * size.height * strength * 0.50
                    let y = boundedY(offset, center: centerY, height: size.height)
                    let radius = 0.35 + 0.62 * (0.5 + 0.5 * sin(seed * 1.9 + phase * 1.7))
                    let dot = CGRect(x: x * size.width - radius, y: y - radius, width: radius * 2, height: radius * 2)
                    if index.isMultiple(of: 7) { sparks.addEllipse(in: dot) }
                    else { dust.addEllipse(in: dot) }
                }
                var particleContext = context
                particleContext.opacity = (0.20 + strength * 0.26) * collapse
                particleContext.fill(dust, with: tint)
                particleContext.opacity = (isDark ? 0.60 : 0.40) * collapse
                particleContext.fill(sparks, with: .color(palette[4]))
            }
        }
    }

    private func drawRibbon(_ context: GraphicsContext, width: Double, height: Double, centerY: Double,
                            layer: Int, phase: Double, strength: Double, collapse: Double,
                            tint: GraphicsContext.Shading, highlight: Color, isDark: Bool) {
        let samples = 64
        let layerPhase = Double(layer) * 2.35
        let direction = layer == 1 ? 1.0 : -1.0
        let scale = height * strength * collapse
        let points = (0...samples).map { step in
            let u = Double(step) / Double(samples)
            let envelope = pow(max(0, sin(.pi * u)), 0.67)
            let flow = 13 * u + direction * phase * 1.33 + layerPhase
            let center = envelope * (0.25 * sin(flow) + 0.12 * sin(flow * 0.49 + phase))
            let twist = envelope * (0.32 * cos(10 * u - phase * 1.2 + layerPhase) + 0.16 * sin(17 * u + phase))
            return (x: width * u, offset: center * scale + Double(layer - 1) * 0.045 * height * envelope * collapse,
                    twist: twist * scale)
        }
        for strand in 0...12 {
            let spread = Double(strand) / 12 - 0.5
            var path = Path()
            path.move(to: CGPoint(x: 0, y: centerY))
            for point in points.dropFirst() {
                let offset = point.offset + spread * point.twist
                path.addLine(to: CGPoint(x: point.x, y: boundedY(offset, center: centerY, height: height)))
            }
            let edge = strand == 0 || strand == 12
            var layerContext = context
            layerContext.opacity = collapse * (edge ? 0.76 : 0.26) * (layer == 2 ? 0.66 : 1)
            layerContext.stroke(path, with: tint, style: StrokeStyle(lineWidth: edge ? 1.5 : 0.6, lineCap: .round))
            if strand == 0 && layer < 2 {
                var glow = context
                glow.opacity = (isDark ? 0.55 : 0.34) * collapse
                glow.addFilter(.blur(radius: 2.3))
                glow.stroke(path, with: .color(highlight), lineWidth: 3.2)
                layerContext.opacity = (isDark ? 0.64 : 0.43) * collapse
                layerContext.stroke(path, with: .color(highlight), lineWidth: 0.8)
            }
        }
    }

    private func boundedY(_ offset: Double, center: Double, height: Double) -> Double {
        // A smooth limit preserves rounded peaks while leaving room for the stroke and glow.
        let room = max(1, (offset < 0 ? center : height - center) - 8)
        return center + tanh(offset / room) * room
    }
}
