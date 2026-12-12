import SwiftUI

struct TaskModelSettingsView: View {
    let models: TaskModelSettings
    var onUse: () -> Void = {}

    @State private var selected: CloudTaskModelProvider = .deepSeek
    @State private var editingKey = false
    @State private var keyInput = ""
    @State private var notice: LocalizedStringKey?
    @State private var testTask: Task<Void, Never>?
    @State private var confirmsDefault = false
    @FocusState private var keyFocused: Bool

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: 13) {
                providers.frame(width: 146)
                providerSettings.frame(minWidth: 278)
            }
            VStack(alignment: .leading, spacing: 12) {
                providers
                providerSettings
            }
        }
        .onAppear {
            selected = models.defaultProvider ?? .deepSeek
            models.refreshKeyStatus()
        }
        .onDisappear {
            stopTest()
            stopEditingKey()
        }
    }

    private var providers: some View {
        VStack(spacing: 5) {
            ForEach(CloudTaskModelProvider.allCases) { provider in
                Button {
                    stopTest()
                    stopEditingKey()
                    notice = nil
                    selected = provider
                } label: {
                    HStack(spacing: 7) {
                        Image(systemName: provider == .deepSeek ? "sparkle" : "circle.grid.cross")
                            .font(.callout)
                            .foregroundStyle(.tint)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(verbatim: provider.name)
                                .font(.callout.weight(.medium))
                            Text(models.savedKeys.contains(provider) ? "已配置" : "未配置")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        .lineLimit(1)
                        Spacer(minLength: 0)
                        if models.defaultProvider == provider && models.savedKeys.contains(provider) {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.caption)
                                .foregroundStyle(.tint)
                                .accessibilityLabel("默认")
                        }
                    }
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(.tint.opacity(selected == provider ? 0.13 : 0.035), in: .rect(cornerRadius: 7))
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected == provider ? .isSelected : [])
            }
        }
    }

    private var providerSettings: some View {
        let provider = selected
        let configured = models.savedKeys.contains(provider)
        return VStack(alignment: .leading, spacing: 11) {
            HStack {
                Text(verbatim: provider.name)
                    .font(.headline)
                Spacer()
                if models.defaultProvider == provider && configured {
                    Label("当前默认", systemImage: "checkmark.circle.fill")
                        .font(.caption)
                        .foregroundStyle(.tint)
                }
            }
            Picker("模型", selection: Binding(
                get: { models.selectedModel(for: provider) },
                set: {
                    stopTest()
                    notice = nil
                    models.selectModel($0, for: provider)
                }
            )) {
                ForEach(provider.models) { model in
                    Text(verbatim: model.rawValue).tag(model)
                }
            }

            if configured {
                HStack(spacing: 8) {
                    Text(verbatim: "••••••••••••")
                        .font(.callout.monospaced())
                        .accessibilityHidden(true)
                    Label("已配置", systemImage: "lock")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            if editingKey {
                keyEditor(for: provider)
            } else if configured {
                keyActions(for: provider)
            } else {
                Button("添加密钥", action: startEditingKey)
            }
            if configured && !editingKey && models.defaultProvider != provider {
                Button("设为默认") { confirmsDefault = true }
                    .buttonStyle(.borderedProminent)
            }
            if testTask != nil {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("正在测试连接")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            if models.keyStorageUnavailable {
                Text("无法访问本机密钥。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if let notice {
                Text(notice)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            if models.assistantProvider == provider {
                Toggle("本次运行允许 \(provider.name) 讨论任务", isOn: Binding(
                    get: { models.allowsDiscussion }, set: { models.allowsDiscussion = $0 }))
                Text("发送当前标题、截止日、参考日和最近 20 条对话。对话可能包含你输入的隐私内容。费用计入服务商账户。")
                    .font(.caption).foregroundStyle(.secondary)
                Toggle("同时发送任务备注（最多 6000 字）", isOn: Binding(
                    get: { models.includesNotes }, set: { models.includesNotes = $0 }))
                    .disabled(!models.allowsDiscussion)
            }
            Text("API Key 保存在本机钥匙串。")
                .font(.caption)
                .foregroundStyle(.secondary)
            Text("设为默认后，所选服务会收到本次待办对话的消息和日期参考。专属任务讨论需单独授权。测试连接只发送示例文字。费用计入你的服务商账户。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.tint.opacity(0.035), in: .rect(cornerRadius: 10))
        .alert("使用 \(provider.name) 处理待办？", isPresented: $confirmsDefault) {
            Button("设为默认") {
                perform {
                    try models.useDefault(provider)
                    onUse()
                }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("服务商会处理本次待办对话的消息或本次修改指令，以及日期参考。费用计入你的服务商账户。")
        }
    }

    private func keyActions(for provider: CloudTaskModelProvider) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 7) { keyButtons(for: provider) }
            VStack(alignment: .leading, spacing: 6) { keyButtons(for: provider) }
        }
    }

    @ViewBuilder
    private func keyButtons(for provider: CloudTaskModelProvider) -> some View {
        Button("更换密钥", action: startEditingKey)
        Button("测试连接") { test(provider) }.disabled(testTask != nil)
        Button("移除密钥", role: .destructive) {
            perform {
                try models.removeKey(for: provider)
                notice = "已移除此设备上的密钥。"
            }
        }
    }

    private func keyEditor(for provider: CloudTaskModelProvider) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            SecureField(provider == .bigModel ? "标准 API Key" : "API Key", text: $keyInput)
                .textFieldStyle(.roundedBorder)
                .focused($keyFocused)
                .onAppear { keyFocused = true }
            ViewThatFits(in: .horizontal) {
                HStack { keySaveButtons(for: provider) }
                VStack(alignment: .leading, spacing: 7) { keySaveButtons(for: provider) }
            }
        }
    }

    @ViewBuilder
    private func keySaveButtons(for provider: CloudTaskModelProvider) -> some View {
        let hasInput = !keyInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        Button("保存密钥") {
            perform {
                try models.saveKey(keyInput, for: provider)
                stopEditingKey()
                notice = "密钥已保存到本机。"
            }
        }
        .disabled(!hasInput)
        Button("保存并使用") {
            perform {
                try models.saveKeyAndUse(keyInput, for: provider)
                stopEditingKey()
                notice = "当前模型已启用。"
                onUse()
            }
        }
        .buttonStyle(.borderedProminent)
        .disabled(!hasInput)
        .accessibilityIdentifier("saveAndUseTaskModel")
        Button("取消", action: stopEditingKey)
    }

    private func startEditingKey() {
        stopTest()
        notice = nil
        keyInput = ""
        editingKey = true
    }

    private func stopEditingKey() {
        keyInput = ""
        editingKey = false
    }

    private func perform(_ action: () throws -> Void) {
        stopTest()
        notice = nil
        do {
            try action()
        } catch {
            notice = message(for: error)
        }
    }

    private func test(_ provider: CloudTaskModelProvider) {
        notice = nil
        testTask = Task {
            do {
                try await models.testConnection(for: provider)
                guard !Task.isCancelled else { return }
                notice = "连接成功，模型已返回有效的示例待办。"
            } catch {
                guard !Task.isCancelled else { return }
                notice = message(for: error)
            }
            testTask = nil
        }
    }

    private func stopTest() {
        testTask?.cancel()
        testTask = nil
    }

    private func message(for error: any Error) -> LocalizedStringKey {
        switch error as? CloudTaskModelError {
        case .invalidKey: "请输入有效的 API Key。"
        case .keyMissing: "找不到已保存的 API Key，请重新保存。"
        case .keyStorage: "无法访问本机密钥，请重试。"
        case .rejectedKey: "服务商拒绝访问，请检查 API Key 和账号权限。"
        case .quota: "服务商报告余额、额度或请求频率受限。"
        case .invalidResponse, .unclear: "模型暂未返回可用的示例待办。"
        case .requestFailed: "连接测试失败，请检查网络或稍后重试。"
        case nil: "未能完成操作，请重试。"
        }
    }
}
