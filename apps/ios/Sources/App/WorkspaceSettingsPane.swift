import SwiftUI
import UIKit

struct WorkspaceSettingsPane: View {
    private enum Section: String, Identifiable {
        case history, appearance, language, model, about

        var id: Self { self }

        var title: LocalizedStringKey {
            switch self {
            case .history: "已完成任务"
            case .appearance: "外观"
            case .language: "语言"
            case .model: "模型"
            case .about: "关于"
            }
        }

        var icon: String {
            switch self {
            case .history: "checkmark.circle"
            case .appearance: "paintbrush"
            case .language: "globe"
            case .model: "cpu"
            case .about: "info.circle"
            }
        }
    }

    let workspace: Workspace
    let models: TaskModelSettings
    @Binding var theme: WorkspaceTheme
    @Binding var language: AppLanguage
    let palette: WorkspacePalette
    let columns: WorkspaceColumns?
    let thumbnailLayout: WorkspaceThumbnail.Layout
    let opensModel: Bool
    var showsRootClose: Bool = true
    let close: () -> Void

    @State private var section: Section?
    @AppStorage("speechInputLanguage") private var speechLanguage: SpeechLanguagePreference = .system
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.locale) private var locale
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        let split = columns != nil

        ZStack(alignment: .topLeading) {
            if split || section == nil {
                column("设置", identifier: "settings.title", showsClose: !split && showsRootClose) {
                    menu
                }
                .frame(width: columns?.leadingWidth)
                .clipped()
            }
            if let detail = section ?? (split ? .history : nil) {
                column(detail.title, identifier: "settings.section.title", showsBack: !split, showsClose: showsRootClose) {
                    content(for: detail)
                }
                .id(detail)
                .frame(width: columns?.trailingWidth)
                .clipped()
                .offset(x: columns?.offset(onLeadingSide: false) ?? 0)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onAppear {
            if opensModel { section = .model }
        }
        .onChange(of: opensModel) { _, open in
            if open { section = .model }
            else if !split { section = nil }
        }
        .onChange(of: split, initial: true) { _, isSplit in
            if isSplit && section == nil { section = .history }
        }
    }

    private func column<Content: View>(
        _ title: LocalizedStringKey, identifier: String, showsBack: Bool = false, showsClose: Bool = true,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            header(title, identifier: identifier, showsBack: showsBack, showsClose: showsClose)
            WorkspaceSettingsDivider(palette: palette)
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    content()
                }
                .frame(maxWidth: 560)
                .padding(16)
                .frame(maxWidth: .infinity)
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .background(palette.paper)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .accessibilityAction(.escape) {
            if showsBack { section = nil }
            else if showsClose { close() }
        }
    }

    private func header(
        _ title: LocalizedStringKey, identifier: String, showsBack: Bool, showsClose: Bool
    ) -> some View {
        HStack(spacing: 4) {
            if showsBack {
                headerButton("返回设置", icon: "chevron.backward", identifier: "settings.back") { section = nil }
            }
            Text(title)
                .font(.title2.bold())
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier(identifier)
                .frame(minHeight: 44)
            Spacer(minLength: 0)
            if showsClose {
                headerButton("关闭设置", icon: "xmark", identifier: "settings.close", action: close)
            }
        }
        .padding(.leading, showsBack ? 6 : 16)
        .padding(.trailing, 8)
        .background(palette.surface)
    }

    private func headerButton(
        _ label: LocalizedStringKey, icon: String, identifier: String, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.subheadline.weight(.semibold))
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(palette.accent)
        .accessibilityLabel(Text(label))
        .accessibilityIdentifier(identifier)
    }

    @ViewBuilder
    private func content(for section: Section) -> some View {
        switch section {
        case .history:
            if let store = workspace.backupStore {
                TaskBackupView(store: store, reload: workspace.reloadTasks)
            }
            history
        case .appearance: appearance
        case .language: languageChoices
        case .model:
            WorkspaceModelSettings(models: models, palette: palette) {
                if opensModel { close() }
            }
        case .about: about
        }
    }

    private var menu: some View {
        Group {
            WorkspaceSettingsGroup("偏好设置", palette: palette) {
                menuRow(.appearance)
                WorkspaceSettingsDivider(palette: palette)
                menuRow(.language)
                WorkspaceSettingsDivider(palette: palette)
                menuRow(.model)
            }
            WorkspaceSettingsGroup("任务", palette: palette) { menuRow(.history) }
            WorkspaceSettingsGroup("应用信息", palette: palette) { menuRow(.about) }
        }
    }

    private func menuRow(_ item: Section) -> some View {
        let selected = section == item
        return Button {
            section = item
        } label: {
            HStack(spacing: 12) {
                Image(systemName: item.icon)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(palette.accent)
                    .frame(width: 28)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.title).font(.body.weight(.medium))
                    menuValue(item)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.forward")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
            .modifier(WorkspaceSettingsRow(palette: palette, selected: selected))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("settings.section.\(item.rawValue)")
    }

    @ViewBuilder
    private func menuValue(_ item: Section) -> some View {
        switch item {
        case .appearance:
            Text(theme.title)
        case .language:
            Text(language == .system ? "跟随系统" : "简体中文")
        case .model:
            if let active = models.assistantProvider {
                Text(verbatim: models.selectedModel(for: active).rawValue)
            } else {
                Text("尚未配置")
            }
        case .history, .about:
            EmptyView()
        }
    }

    @ViewBuilder
    private var history: some View {
        let days = workspace.completedHistory
        if let review = workspace.weeklyReview {
            DisclosureGroup("最近七天回顾") {
                VStack(alignment: .leading, spacing: 12) {
                    Text(verbatim: review).textSelection(.enabled)
                    ShareLink(item: review) { Label("分享回顾", systemImage: "square.and.arrow.up") }
                }.padding(.vertical, 8)
            }
        }
        if workspace.storageUnavailable {
            VStack(alignment: .leading, spacing: 8) {
                if let notice = workspace.storageNotice { Text(verbatim: notice) }
                Button("重新读取") { workspace.reloadTasks() }
                    .font(.body.weight(.semibold))
                    .foregroundStyle(palette.accent)
                    .frame(minHeight: 44)
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(palette.surface, in: .rect(cornerRadius: 14))
        } else if days.isEmpty {
            VStack(spacing: 10) {
                Image(systemName: "checkmark.circle")
                    .font(.largeTitle)
                    .foregroundStyle(palette.accent)
                    .accessibilityHidden(true)
                Text("暂无往日完成记录")
                    .foregroundStyle(.secondary)
            }
            .multilineTextAlignment(.center)
            .padding(.vertical, 28)
            .frame(maxWidth: .infinity)
            .accessibilityIdentifier("settings.history.empty")
        } else {
            LazyVStack(alignment: .leading, spacing: 18) {
                ForEach(days) { group in
                    WorkspaceSettingsGroup(palette: palette) {
                        Text(group.day, format: .dateTime.year().month().day().locale(locale))
                    } content: {
                        ForEach(group.tasks) { task in
                            if task.id != group.tasks.first?.id { WorkspaceSettingsDivider(palette: palette) }
                            Label {
                                Text(task.title)
                            } icon: {
                                Image(systemName: "checkmark")
                                    .foregroundStyle(palette.accent)
                                    .accessibilityHidden(true)
                            }
                            .modifier(WorkspaceSettingsRow(palette: palette))
                        }
                    }
                }
            }
        }
    }

    private var appearance: some View {
        let columns = Array(repeating: GridItem(.flexible(), spacing: 10), count: textSize.isAccessibilitySize ? 1 : 2)
        return VStack(alignment: .leading, spacing: 12) {
            Text("颜色主题")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
                .accessibilityAddTraits(.isHeader)
            LazyVGrid(columns: columns, spacing: 10) {
                ForEach(WorkspaceTheme.allCases) { option in
                    themeCard(option)
                }
            }
            WorkspaceThemeInteractionPreview(palette: theme.palette(in: theme.preferredScheme ?? colorScheme))
        }
    }

    private func themeCard(_ option: WorkspaceTheme) -> some View {
        let selected = theme == option
        return Button {
            theme = option
        } label: {
            VStack(alignment: .leading, spacing: 7) {
                WorkspaceThumbnail(layout: thumbnailLayout, palette: option.palette(in: option.preferredScheme ?? colorScheme))
                    .frame(height: textSize.isAccessibilitySize ? 108 : 84)
                    .frame(maxWidth: .infinity)
                    .accessibilityHidden(true)
                HStack(spacing: 4) {
                    Text(option.title)
                        .font(.callout.weight(selected ? .semibold : .medium))
                    Spacer(minLength: 0)
                    if selected {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(palette.accent)
                            .accessibilityHidden(true)
                    }
                }
            }
            .padding(10)
            .contentShape(Rectangle())
            .background(selected ? palette.wash : palette.surface, in: .rect(cornerRadius: 10))
            .overlay {
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(selected ? palette.accent : palette.line, lineWidth: selected ? 1.5 : 1)
                    .allowsHitTesting(false)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(option.title))
        .accessibilityValue(Text(thumbnailLayout.accessibilityDescription))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("appearance.theme.\(option.rawValue)")
    }

    private var languageChoices: some View {
        Group {
            WorkspaceSettingsGroup("界面语言", palette: palette) {
                choice("跟随系统", selected: language == .system) { language = .system }
                    .accessibilityIdentifier("settings.language.system")
                WorkspaceSettingsDivider(palette: palette)
                choice("简体中文", selected: language == .simplifiedChinese) { language = .simplifiedChinese }
                    .accessibilityIdentifier("settings.language.zh-Hans")
            }
            WorkspaceSettingsGroup("语音识别语言", palette: palette) {
                choice("跟随系统", selected: speechLanguage == .system) { speechLanguage = .system }
                    .accessibilityIdentifier("settings.speech.system")
                WorkspaceSettingsDivider(palette: palette)
                choice("普通话", selected: speechLanguage == .mandarin) { speechLanguage = .mandarin }
                    .accessibilityIdentifier("settings.speech.mandarin")
                WorkspaceSettingsDivider(palette: palette)
                choice("English (US)", selected: speechLanguage == .englishUS) { speechLanguage = .englishUS }
                    .accessibilityIdentifier("settings.speech.englishUS")
            }
        }
    }

    private func choice(_ title: LocalizedStringKey, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Text(title)
                    .font(.body.weight(selected ? .semibold : .regular))
                Spacer(minLength: 8)
                if selected {
                    Image(systemName: "checkmark")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(palette.accent)
                        .accessibilityHidden(true)
                }
            }
            .modifier(WorkspaceSettingsRow(palette: palette, selected: selected))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var about: some View {
        VStack(alignment: .leading, spacing: 16) {
            let identityLayout = textSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10))
                : AnyLayout(HStackLayout(spacing: 12))
            identityLayout {
                if let names = (Bundle.main.object(forInfoDictionaryKey: "CFBundleIcons") as? [String: Any])
                    .flatMap({ $0["CFBundlePrimaryIcon"] as? [String: Any] })?["CFBundleIconFiles"] as? [String],
                   let name = names.last, let icon = UIImage(named: name) {
                    Image(uiImage: icon)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 56, height: 56)
                        .clipShape(.rect(cornerRadius: 13))
                        .accessibilityHidden(true)
                }
                Text("Yohar Life").font(.title3.weight(.semibold))
            }
            WorkspaceSettingsGroup(palette: palette) {
                versionRow("版本", key: "CFBundleShortVersionString")
                WorkspaceSettingsDivider(palette: palette)
                versionRow("构建号", key: "CFBundleVersion")
            }
            Text("© 2026 Yohar Life. 保留所有权利。")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func versionRow(_ title: LocalizedStringKey, key: String) -> some View {
        let layout = textSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout(spacing: 12))
        return layout {
            Text(title).frame(maxWidth: .infinity, alignment: .leading)
            Text(verbatim: Bundle.main.object(forInfoDictionaryKey: key) as? String ?? "—")
                .foregroundStyle(.secondary)
        }
        .modifier(WorkspaceSettingsRow(palette: palette))
        .accessibilityElement(children: .combine)
    }
}

private struct WorkspaceThemeInteractionPreview: View {
    let palette: WorkspacePalette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @State private var waveStarted: Date?
    @State private var exampleCompleted = false
    @State private var showsExampleReply = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("主题互动预览")
                .font(.subheadline.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
            VoiceRibbon(palette: palette, level: 0.42, motion: waveMotion)
                .frame(height: 74)
                .frame(maxWidth: .infinity)
                .background(palette.surface, in: .rect(cornerRadius: 11))
                .accessibilityHidden(true)
            Button {
                waveStarted = waveStarted == nil && scenePhase == .active ? .now : nil
            } label: {
                Label(waveStarted == nil ? "播放语音波形" : "停止波形", systemImage: waveStarted == nil ? "play.fill" : "stop.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(palette.accent)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("appearance.preview.wave")
            Divider().overlay(palette.line).accessibilityHidden(true)
            exampleTask
            Divider().overlay(palette.line).accessibilityHidden(true)
            Text("周六去散步")
                .font(.subheadline)
                .foregroundStyle(palette.accent)
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(palette.wash, in: .rect(cornerRadius: 12))
                .frame(maxWidth: .infinity, alignment: .trailing)
            if showsExampleReply {
                Text("可以把出发时间也记下来。")
                    .font(.subheadline)
                    .accessibilityIdentifier("appearance.preview.reply")
            }
            Button {
                showsExampleReply = true
            } label: {
                Text("发送示例")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(palette.onAccent)
                    .padding(.horizontal, 13)
                    .frame(minHeight: 44)
                    .background(palette.accent, in: .capsule)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("appearance.preview.send")
        }
        .padding(11)
        .background(palette.paper, in: .rect(cornerRadius: 14))
        .overlay { RoundedRectangle(cornerRadius: 14).strokeBorder(palette.line).allowsHitTesting(false) }
        .task(id: waveStarted) {
            guard waveStarted != nil else { return }
            try? await Task.sleep(for: .seconds(1.9))
            if !Task.isCancelled { waveStarted = nil }
        }
        .onChange(of: palette.theme) { _, _ in waveStarted = nil }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { waveStarted = nil }
        }
        .onDisappear { waveStarted = nil }
    }

    private var waveMotion: VoiceRibbon.Motion {
        if scenePhase == .active, !reduceMotion, let waveStarted { return .listening(since: waveStarted) }
        return .still
    }

    private var exampleTask: some View {
        Button {
            withAnimation(reduceMotion ? nil : .spring(response: 0.27, dampingFraction: 0.68)) {
                exampleCompleted.toggle()
            }
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: exampleCompleted ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(palette.accent)
                    .contentTransition(reduceMotion ? .identity : .symbolEffect(.replace))
                    .accessibilityHidden(true)
                Text("准备周末计划")
                    .font(.subheadline)
                    .strikethrough(exampleCompleted)
                    .foregroundStyle(exampleCompleted ? .secondary : .primary)
            }
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityValue(exampleCompleted ? Text("已完成") : Text("未完成"))
        .accessibilityHint(exampleCompleted ? Text("还原示例任务") : Text("完成示例任务"))
        .accessibilityIdentifier("appearance.preview.task")
    }
}

struct WorkspaceSettingsRow: ViewModifier {
    let palette: WorkspacePalette
    var selected = false

    func body(content: Content) -> some View {
        content
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
            .contentShape(Rectangle())
            .background(selected ? palette.wash : palette.surface)
    }
}

struct WorkspaceSettingsDivider: View {
    let palette: WorkspacePalette

    var body: some View { Divider().overlay(palette.line).accessibilityHidden(true) }
}

struct WorkspaceSettingsGroup<Header: View, Content: View>: View {
    let palette: WorkspacePalette
    @ViewBuilder let header: Header
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            header
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
                .accessibilityAddTraits(.isHeader)
                .padding(.horizontal, 4)
            VStack(spacing: 0) { content }
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(palette.surface)
                .clipShape(.rect(cornerRadius: 14))
                .overlay { RoundedRectangle(cornerRadius: 14).strokeBorder(palette.line).allowsHitTesting(false) }
        }
    }
}

extension WorkspaceSettingsGroup where Header == Text {
    init(_ title: LocalizedStringKey, palette: WorkspacePalette, @ViewBuilder content: () -> Content) {
        self.init(palette: palette, header: { Text(title) }, content: content)
    }
}

extension WorkspaceSettingsGroup where Header == EmptyView {
    init(palette: WorkspacePalette, @ViewBuilder content: () -> Content) {
        self.init(palette: palette, header: { EmptyView() }, content: content)
    }
}
