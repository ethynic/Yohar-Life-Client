import AppKit
import SwiftUI

struct TaskSettings: View {
    enum Section: CaseIterable, Identifiable {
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

    let history: [TaskWorkspace.CompletedDay]
    let workspace: TaskWorkspace
    let weeklyReview: String?
    let updates: AppUpdates
    let models: TaskModelSettings
    @Binding var theme: AppTheme
    @Binding var language: AppLanguage
    @Binding var speechLanguage: SpeechLanguagePreference
    @Binding var section: Section
    var onUseModel: () -> Void = {}
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.locale) private var locale

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            Text("设置")
                .font(.system(size: 38, design: .serif))
                .accessibilityAddTraits(.isHeader)
            HStack(alignment: .top, spacing: 20) {
                navigation
                Divider()
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        Text(section.title)
                            .font(.title2.weight(.semibold))
                            .accessibilityAddTraits(.isHeader)
                        switch section {
                        case .history:
                            TaskBackupView(store: workspace.backupStore, reload: workspace.reload)
                            historyContent
                        case .appearance: appearanceContent
                        case .language: languageContent
                        case .model: TaskModelSettingsView(models: models, onUse: onUseModel)
                        case .about: aboutContent
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 2)
                    .padding(.trailing, 2)
                }
                .frame(maxHeight: .infinity)
            }
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 20)
    }

    private var navigation: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(Section.allCases) { item in
                Button {
                    section = item
                } label: {
                    Label(item.title, systemImage: item.icon)
                        .font(.body.weight(section == item ? .semibold : .regular))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 8)
                        .background(.tint.opacity(section == item ? 0.13 : 0), in: .rect(cornerRadius: 7))
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(section == item ? .isSelected : [])
            }
        }
        .frame(width: 128)
    }

    @ViewBuilder
    private var historyContent: some View {
        if let review = weeklyReview {
            DisclosureGroup("最近七天回顾") {
                VStack(alignment: .leading, spacing: 12) {
                    Text(verbatim: review).textSelection(.enabled)
                    ShareLink(item: review) { Label("分享回顾", systemImage: "square.and.arrow.up") }
                }.padding(.vertical, 8)
            }
        }
        if history.isEmpty {
            Text("暂无往日完成记录")
                .foregroundStyle(.secondary)
        } else {
            LazyVStack(alignment: .leading, spacing: 12) {
                ForEach(history) { group in
                    VStack(alignment: .leading, spacing: 1) {
                        if let date = group.day.date() {
                            Text(date.formatted(.dateTime.year().month().day().locale(locale)))
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .padding(.bottom, 3)
                                .accessibilityAddTraits(.isHeader)
                        }
                        ForEach(group.tasks) { record in
                            HStack(spacing: 8) {
                                Image(systemName: "checkmark")
                                    .font(.caption)
                                    .foregroundStyle(.tint)
                                    .accessibilityHidden(true)
                                Text(verbatim: record.title)
                                    .lineLimit(1)
                                    .help(record.title)
                                Spacer()
                            }
                            .frame(minHeight: 24)
                        }
                    }
                }
            }
        }
    }

    private var appearanceContent: some View {
        VStack(alignment: .leading, spacing: 18) {
            themeOptions
            DesktopAppearancePreview(theme: theme, palette: theme.palette(in: colorScheme))
        }
    }

    private var themeOptions: some View {
        let systemAppearance = NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua])
        let systemScheme: ColorScheme = systemAppearance == .darkAqua ? .dark : .light
        return LazyVGrid(columns: [GridItem(.adaptive(minimum: 136), spacing: 12)], spacing: 12) {
            ForEach(AppTheme.allCases) { item in
                Button {
                    theme = item
                } label: {
                    VStack(alignment: .leading, spacing: 8) {
                        TodayThumbnail(palette: item.palette(in: systemScheme))
                            .accessibilityHidden(true)
                        HStack {
                            Text(item.name)
                                .font(.callout.weight(.medium))
                            Spacer()
                            if item == theme {
                                Image(systemName: "checkmark.circle.fill")
                                    .foregroundStyle(.tint)
                                    .accessibilityHidden(true)
                            }
                        }
                    }
                    .padding(7)
                    .background(.tint.opacity(item == theme ? 0.10 : 0.025), in: .rect(cornerRadius: 10))
                    .overlay {
                        RoundedRectangle(cornerRadius: 10)
                            .strokeBorder(item == theme ? AnyShapeStyle(.tint) : AnyShapeStyle(.quaternary),
                                          lineWidth: item == theme ? 1.5 : 1)
                    }
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(item.name))
                .accessibilityIdentifier("desktopTheme.\(item.rawValue)")
                .accessibilityAddTraits(item == theme ? .isSelected : [])
            }
        }
    }

    private var languageContent: some View {
        VStack(alignment: .leading, spacing: 15) {
            Picker("界面语言", selection: $language) {
                Text("跟随系统").tag(AppLanguage.system)
                Text("简体中文").tag(AppLanguage.simplifiedChinese)
            }
            .pickerStyle(.radioGroup)
            Divider()
            VStack(alignment: .leading, spacing: 7) {
                Picker("语音识别语言", selection: $speechLanguage) {
                    Text("跟随系统").tag(SpeechLanguagePreference.system)
                    Text(SpeechInput.Language.mandarin.label).tag(SpeechLanguagePreference.mandarin)
                    Text(SpeechInput.Language.englishUS.label).tag(SpeechLanguagePreference.englishUS)
                }
                .pickerStyle(.radioGroup)
                VStack(alignment: .leading, spacing: 4) {
                    Text("跟随系统时，按 macOS 的首选语言顺序选择识别语言。没有匹配项时使用普通话。")
                    Text("录音并转写为文字。设备不支持本机转写时，Apple 可能在线处理音频。")
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var aboutContent: some View {
        VStack(alignment: .leading, spacing: 15) {
            HStack(spacing: 12) {
                Image(nsImage: NSApplication.shared.applicationIconImage)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 57, height: 57)
                    .accessibilityLabel("Yohar Life 标志")
                Text("Yohar Life")
                    .font(.title3.weight(.semibold))
            }
            LabeledContent("版本", value: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "—")
            LabeledContent("构建号", value: Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "—")
            Text("© 2026 Yohar Life. 保留所有权利。")
                .foregroundStyle(.secondary)
            Divider()
            Text("软件更新")
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            VStack(alignment: .leading, spacing: 9) {
                Toggle("自动检查更新", isOn: Binding(get: { updates.automaticChecks }, set: updates.setAutomaticChecks))
                Toggle("自动下载并安装更新", isOn: Binding(get: { updates.automaticInstall }, set: updates.setAutomaticInstall))
            }
            .disabled(!updates.ready)
            Button("检查新版本", action: updates.check)
                .disabled(!updates.canCheck)
            if let notice = updates.notice {
                Text(verbatim: notice)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

private struct DesktopAppearancePreview: View {
    let theme: AppTheme
    let palette: AppPalette

    @State private var playback: Date?
    @State private var taskCompleted = false
    @State private var showsAnswer = false
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("互动预览").font(.headline).accessibilityAddTraits(.isHeader)
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: 16) {
                    recording.frame(minWidth: 160)
                    example.frame(minWidth: 190)
                }
                VStack(alignment: .leading, spacing: 14) {
                    recording
                    example
                }
            }
        }
        .padding(12)
        .background(palette.wash.opacity(0.22), in: .rect(cornerRadius: 12))
        .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(palette.accent.opacity(0.16)).allowsHitTesting(false) }
        .task(id: playback) {
            guard playback != nil else { return }
            try? await Task.sleep(for: .milliseconds(1700))
            guard !Task.isCancelled else { return }
            playback = nil
        }
        .onChange(of: theme) { playback = nil }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { playback = nil }
        }
        .onDisappear { playback = nil }
    }

    private var recording: some View {
        VStack(alignment: .leading, spacing: 8) {
            DesktopVoiceWave(palette: palette, active: playback != nil) { date in
                guard let playback else { return 0 }
                let pulse = sin(date.timeIntervalSince(playback) * 9)
                return 0.24 + 0.56 * pulse * pulse
            }
            .frame(height: 60)
            Button(playback == nil ? "播放语音波形" : "停止播放") {
                playback = playback == nil ? .now : nil
            }
            .accessibilityIdentifier("desktopAppearancePreviewWave")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var example: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                taskCompleted.toggle()
            } label: {
                Label("核对发布清单", systemImage: taskCompleted ? "checkmark.circle.fill" : "circle")
                    .strikethrough(taskCompleted)
            }
            .buttonStyle(.plain)
            .foregroundStyle(palette.accent)
            .accessibilityAddTraits(taskCompleted ? .isSelected : [])
            .accessibilityIdentifier("desktopAppearancePreviewTask")
            Text("发布前先做什么？")
                .padding(6)
                .background(palette.wash.opacity(0.70), in: .rect(cornerRadius: 6))
            if showsAnswer {
                Text("先在一台干净的 Mac 上试装，然后确认应用能启动。")
                    .foregroundStyle(.secondary)
            }
            Button("发送示例") { showsAnswer = true }
                .buttonStyle(.borderedProminent)
                .tint(palette.accent)
                .accessibilityIdentifier("desktopAppearancePreviewSend")
        }
        .font(.callout)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct TodayThumbnail: View {
    let palette: AppPalette

    var body: some View {
        GeometryReader { geometry in
            HStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 2) {
                        ForEach([Color.red, .orange, .green], id: \.self) { color in
                            Circle().fill(color).frame(width: 3, height: 3)
                        }
                    }
                    Capsule().fill(palette.sidebarInk.opacity(0.64)).frame(width: 18, height: 2)
                    RoundedRectangle(cornerRadius: 2).fill(palette.selection).frame(height: 6)
                    Capsule().fill(palette.sidebarInk.opacity(0.4)).frame(width: 12, height: 2)
                    Spacer()
                    Capsule().fill(palette.sidebarInk.opacity(0.43)).frame(width: 10, height: 2)
                }
                .padding(5)
                .frame(width: geometry.size.width * 0.25)
                .background(palette.sidebar)

                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .firstTextBaseline) {
                        Text("Today").font(.system(size: 12, design: .serif))
                        Spacer()
                        Text(verbatim: "20").font(.system(size: 7, design: .serif))
                    }
                    .foregroundStyle(palette.accent)
                    ForEach(0..<3) { index in
                        HStack(spacing: 3) {
                            Circle().strokeBorder(palette.accent.opacity(0.55)).frame(width: 4, height: 4)
                            Capsule().fill(palette.accent.opacity(0.30))
                                .frame(width: index == 1 ? 13 : 20, height: 2)
                        }
                    }
                    Spacer(minLength: 0)
                    RoundedRectangle(cornerRadius: 3)
                        .strokeBorder(palette.accent.opacity(0.26))
                        .frame(height: 8)
                }
                .padding(6)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background(palette.paper)
                .overlay(alignment: .top) {
                    LinearGradient(colors: [palette.wash.opacity(0.4), .clear],
                                   startPoint: .top, endPoint: .bottom)
                        .frame(height: 25)
                        .allowsHitTesting(false)
                }
            }
        }
        .aspectRatio(1.63, contentMode: .fit)
        .clipShape(.rect(cornerRadius: 6))
        .overlay {
            RoundedRectangle(cornerRadius: 6)
                .strokeBorder(palette.accent.opacity(0.17))
        }
    }
}
