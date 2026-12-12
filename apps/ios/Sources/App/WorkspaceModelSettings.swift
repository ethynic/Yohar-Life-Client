import SwiftUI

struct WorkspaceModelSettings: View {
    private enum Notice {
        case success(LocalizedStringKey)
        case failure(LocalizedStringKey)

        var title: LocalizedStringKey {
            switch self {
            case let .success(title), let .failure(title): title
            }
        }

        var isFailure: Bool {
            if case .failure = self { return true }
            return false
        }
    }

    let models: TaskModelSettings
    let palette: WorkspacePalette
    let onSave: () -> Void

    @State private var provider: CloudTaskModelProvider = .deepSeek
    @State private var model: CloudTaskModel = .deepSeekFlash
    @State private var keyInput = ""
    @State private var replacingKey = false
    @State private var confirmsRemoval = false
    @State private var notice: Notice?
    @State private var connectionTest: Task<Void, Never>?
    @FocusState private var keyFocused: Bool
    @Environment(\.dynamicTypeSize) private var textSize

    private var hasKey: Bool { models.savedKeys.contains(provider) }
    private var needsKey: Bool { replacingKey || !hasKey }
    private var trimmedKey: String { keyInput.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var canSave: Bool {
        if models.keyStorageUnavailable { return false }
        if needsKey { return !trimmedKey.isEmpty }
        return models.assistantProvider != provider || models.selectedModel(for: provider) != model
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            currentModel

            WorkspaceSettingsGroup("服务商与模型", palette: palette) {
                Menu {
                    Picker("服务商", selection: $provider) {
                        ForEach(CloudTaskModelProvider.allCases) { option in
                            Text(verbatim: option.name).tag(option)
                        }
                    }
                    .pickerStyle(.inline)
                } label: {
                    menuRow("服务商", value: provider.name)
                }
                .accessibilityIdentifier("settings.model.provider")

                WorkspaceSettingsDivider(palette: palette)

                Menu {
                    Picker("模型", selection: $model) {
                        ForEach(provider.models) { option in
                            Text(verbatim: option.rawValue).tag(option)
                        }
                    }
                    .pickerStyle(.inline)
                } label: {
                    menuRow("模型", value: model.rawValue)
                }
                .accessibilityIdentifier("settings.model.choice")
            }
            .menuStyle(.borderlessButton)
            .disabled(models.keyStorageUnavailable)

            if models.keyStorageUnavailable {
                WorkspaceSettingsGroup("API Key", palette: palette) {
                    Label("无法访问本机钥匙串。", systemImage: "exclamationmark.circle")
                        .modifier(WorkspaceSettingsRow(palette: palette))
                        .accessibilityIdentifier("settings.model.storageUnavailable")
                    WorkspaceSettingsDivider(palette: palette)
                    actionRow("重新检查", icon: "arrow.clockwise") { models.refreshKeyStatus() }
                        .accessibilityIdentifier("settings.model.refreshKeyStatus")
                }
            } else {
                WorkspaceSettingsGroup("API Key", palette: palette) { credentials }
                if models.assistantProvider == provider {
                    Toggle("本次运行允许 \(provider.name) 讨论任务", isOn: Binding(
                        get: { models.allowsDiscussion }, set: { models.allowsDiscussion = $0 }))
                    Text("发送当前标题、截止日、参考日和最近 20 条对话。对话可能包含你输入的隐私内容。费用计入服务商账户。")
                        .font(.caption).foregroundStyle(.secondary)
                    Toggle("同时发送任务备注（最多 6000 字）", isOn: Binding(
                        get: { models.includesNotes }, set: { models.includesNotes = $0 }))
                        .disabled(!models.allowsDiscussion)
                }
                Text("主动发送的对话文字和日期参考由所选服务商处理。语音在设备上转写，模型费用计入服务商账户。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let notice {
                Label(notice.title, systemImage: notice.isFailure ? "exclamationmark.circle" : "checkmark.circle")
                    .font(.subheadline)
                    .foregroundStyle(notice.isFailure ? Color.primary : palette.accent)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("settings.model.notice")
            }
            if !models.keyStorageUnavailable {
                Button(action: save) {
                    Text("保存并使用")
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.borderedProminent)
                .disabled(!canSave)
                .accessibilityIdentifier("settings.model.save")
            }
        }
        .onAppear {
            models.refreshKeyStatus()
            provider = models.defaultProvider ?? .deepSeek
            model = models.selectedModel(for: provider)
        }
        .onChange(of: provider) { _, provider in
            resetCredentials()
            model = models.selectedModel(for: provider)
            notice = nil
        }
        .onChange(of: model) { _, _ in
            cancelTest()
            notice = nil
        }
        .onChange(of: models.connectionRevision) { _, _ in cancelTest() }
        .onChange(of: models.keyStorageUnavailable) { _, unavailable in
            if unavailable {
                cancelTest()
                keyFocused = false
            }
        }
        .onDisappear { resetCredentials() }
        .alert("移除此设备上的 API Key？", isPresented: $confirmsRemoval) {
            Button("移除密钥", role: .destructive, action: remove)
            Button("取消", role: .cancel) {}
        } message: {
            Text("如果这是当前模型，助理会返回添加模型页面。")
        }
    }

    private var currentModel: some View {
        VStack(alignment: .leading, spacing: 5) {
            Label("当前模型", systemImage: "cpu").font(.footnote).foregroundStyle(palette.accent)
            if let current = models.assistantProvider {
                Text(verbatim: "\(current.name) · \(models.selectedModel(for: current).rawValue)")
                    .font(.headline)
            } else {
                Text("尚未配置").font(.headline)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(palette.wash, in: .rect(cornerRadius: 12))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("settings.model.current")
    }

    @ViewBuilder private var credentials: some View {
        if needsKey {
            let layout = textSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2))
                : AnyLayout(HStackLayout(spacing: 8))
            layout {
                SecureField(provider == .bigModel ? "输入标准 API Key" : "输入 API Key", text: $keyInput)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.done)
                    .onSubmit { keyFocused = false }
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .focused($keyFocused)
                    .onAppear { if replacingKey { keyFocused = true } }
                    .accessibilityIdentifier("settings.model.key")
                if keyFocused {
                    Button {
                        keyFocused = false
                    } label: {
                        Text("完成")
                            .font(.body.weight(.semibold))
                            .foregroundStyle(palette.accent)
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("settings.model.keyDone")
                }
            }
            .modifier(WorkspaceSettingsRow(palette: palette))
            if replacingKey {
                WorkspaceSettingsDivider(palette: palette)
                actionRow("取消更换", icon: "xmark") {
                    resetCredentials()
                    notice = nil
                }
            }
        } else {
            Label("密钥已存入钥匙串", systemImage: "lock")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .modifier(WorkspaceSettingsRow(palette: palette))
            WorkspaceSettingsDivider(palette: palette)
            Button(action: testConnection) {
                Group {
                    if connectionTest != nil {
                        ProgressView("正在测试连接")
                    } else {
                        Label("测试连接", systemImage: "network")
                    }
                }
                .modifier(WorkspaceSettingsRow(palette: palette))
            }
            .buttonStyle(.plain)
            .disabled(connectionTest != nil || model != models.selectedModel(for: provider))
            .foregroundStyle(model == models.selectedModel(for: provider) ? palette.accent : Color.secondary)
            .accessibilityIdentifier("settings.model.test")
            WorkspaceSettingsDivider(palette: palette)
            Menu {
                Button("更换密钥") {
                    resetCredentials()
                    notice = nil
                    replacingKey = true
                }
                Button("移除密钥", role: .destructive) { confirmsRemoval = true }
            } label: {
                HStack(spacing: 8) {
                    Label("管理密钥", systemImage: "key")
                    Spacer(minLength: 8)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.footnote.weight(.semibold))
                        .accessibilityHidden(true)
                }
                .modifier(WorkspaceSettingsRow(palette: palette))
            }
            .menuStyle(.borderlessButton)
            .foregroundStyle(palette.accent)
            .accessibilityIdentifier("settings.model.manageKey")
        }
    }

    private func actionRow(
        _ title: LocalizedStringKey, icon: String, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .modifier(WorkspaceSettingsRow(palette: palette))
        }
        .buttonStyle(.plain)
        .foregroundStyle(palette.accent)
    }

    private func menuRow(_ title: LocalizedStringKey, value: String) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .foregroundStyle(.secondary)
                    .font(.subheadline)
                Text(verbatim: value).foregroundStyle(.primary)
            }
            Spacer(minLength: 8)
            Image(systemName: "chevron.up.chevron.down")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(palette.accent)
                .accessibilityHidden(true)
        }
        .modifier(WorkspaceSettingsRow(palette: palette))
        .accessibilityElement(children: .combine)
    }

    private func cancelTest() {
        connectionTest?.cancel()
        connectionTest = nil
    }

    private func resetCredentials() {
        cancelTest()
        keyInput = ""
        replacingKey = false
        keyFocused = false
    }

    private func save() {
        guard canSave else { return }
        do {
            if needsKey { try models.saveKey(trimmedKey, for: provider) }
            try models.useDefault(provider)
            models.selectModel(model, for: provider)
            resetCredentials()
            notice = .success("已保存，助理正在使用此模型。")
            onSave()
        } catch {
            showFailure(error, fallback: "保存失败，请重试。")
        }
    }

    private func remove() {
        do {
            try models.removeKey(for: provider)
            resetCredentials()
            notice = .success("已移除本机密钥。")
        } catch {
            showFailure(error, fallback: "移除失败，请重试。")
        }
    }

    private func testConnection() {
        let testedProvider = provider
        notice = nil
        connectionTest = Task {
            do {
                try await models.testConnection(for: testedProvider)
                guard !Task.isCancelled else { return }
                notice = .success("连接成功。")
            } catch {
                guard !Task.isCancelled else { return }
                showFailure(error, fallback: "连接失败，请检查网络后重试。")
            }
            connectionTest = nil
        }
    }

    private func showFailure(_ error: Error, fallback: LocalizedStringKey) {
        switch error as? CloudTaskModelError {
        case .invalidKey, .rejectedKey: notice = .failure("API Key 无效，请检查后重试。")
        case .keyMissing, .keyStorage:
            models.refreshKeyStatus()
            notice = .failure("无法读取此服务商的密钥。")
        case .quota: notice = .failure("模型额度或请求频率受限，请检查服务商账户。")
        case .invalidResponse, .unclear: notice = .failure("服务商返回了无法识别的结果，请重试。")
        default: notice = .failure(fallback)
        }
    }
}
