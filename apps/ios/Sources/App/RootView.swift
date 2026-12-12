import Darwin
import SwiftUI
import UIKit

struct RootView: View {
    @State private var confirmsRecovery = false
    let workspace: Workspace
    @State private var showsSettings = false
    @State private var opensModelSettings = false
    @State private var voice = VoiceComposerState(makeCapture: { AppleVoiceCapture() })
    @State private var todayVoice = VoiceComposerState(makeCapture: { AppleVoiceCapture() }, preservesInterruptedTranscript: false)
    @State private var weather = WorkspaceWeather()
    @State private var reminderRequest: UUID?
    @AppStorage("workspace.assistantOnLeadingSide") private var assistantOnLeadingSide = false
    @AppStorage("workspace.theme") private var theme: WorkspaceTheme = .purple
    @AppStorage("language") private var language: AppLanguage = .system
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.dynamicTypeSize) private var textSize
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.scenePhase) private var scenePhase

    private var activeTab: WorkspaceTab {
        if showsSettings { return .settings }
        if workspace.pane == .assistant { return .assistant }
        return workspace.scope == .today ? .today : .list
    }

    var body: some View {
        let palette = theme.palette(in: theme.preferredScheme ?? colorScheme)
        GeometryReader { geometry in
            let width = geometry.size.width
            let split = !textSize.isAccessibilitySize &&
                (sizeClass == .regular ? width >= 580 : width >= 740)
            let layout = WorkspaceColumns(geometry: geometry)
            let usesSideToolbar = WorkspaceDevice.isDuo || layout.hasHinge

            Group {
                if usesSideToolbar || split {
                    NavigationStack {
                        duoAndSplitLayout(width: width, height: geometry.size.height, split: split, layout: layout,
                                          usesSideToolbar: usesSideToolbar, palette: palette)
                    }
                    .navigationBarTitleDisplayMode(.inline)
                } else {
                    phoneTabLayout(palette: palette)
                }
            }
            .onChange(of: split) { _, _ in
                voice.interrupt()
                todayVoice.interrupt()
            }
        }
        .preferredColorScheme(theme.preferredScheme)
        .tint(palette.accent)
        .environment(\.locale, language.locale)
        .task { weather.refresh() }
        .onChange(of: workspace.scope) { _, scope in
            if scope == .today { weather.refresh() }
            else { todayVoice.interrupt() }
        }
        .onChange(of: workspace.taskDetail?.id) { _, _ in todayVoice.interrupt() }
        .onChange(of: activeTab) { _, _ in todayVoice.interrupt() }
        .onChange(of: assistantOnLeadingSide) { _, _ in
            voice.interrupt()
            todayVoice.interrupt()
        }
        .onChange(of: workspace.models?.connectionRevision) { _, _ in todayVoice.interrupt() }
        .onChange(of: showsSettings) { _, shown in
            if !shown { opensModelSettings = false }
        }
        .onChange(of: workspace.models?.assistantProvider) { _, provider in
            if provider == nil { voice.interrupt() }
            workspace.assistantConfigurationChanged()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIScene.willDeactivateNotification)) { _ in
            workspace.flushTaskDetailForBackground()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIScene.didEnterBackgroundNotification)) { _ in
            workspace.flushTaskDetailForBackground()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                weather.refresh()
                workspace.models?.refreshKeyStatus()
            } else {
                workspace.flushTaskDetailForBackground()
                voice.interrupt()
                todayVoice.interrupt()
            }
        }
    }

    @ViewBuilder
    private func phoneTabLayout(palette: WorkspacePalette) -> some View {
        let detailVisible = !showsSettings && workspace.taskDetail != nil && workspace.pane == .tasks
        let assistantVisible = !showsSettings && !detailVisible && workspace.pane == .assistant
        let selection = Binding<WorkspaceTab> {
            activeTab
        } set: { tab in
            selectTab(tab)
        }

        ZStack {
            TabView(selection: selection) {
                Tab("Today", systemImage: activeTab == .today ? "sun.max.fill" : "sun.max", value: WorkspaceTab.today) {
                    TaskPane(workspace: workspace, weather: weather, split: false, palette: palette, voice: todayVoice,
                             visible: activeTab == .today && !detailVisible, reminderRequest: $reminderRequest,
                             configureModel: openModelSettings)
                        .safeAreaInset(edge: .bottom, spacing: 0) { workspaceNotice(palette) }
                        .background { palette.taskBackground.ignoresSafeArea() }
                        .accessibilityHidden(detailVisible)
                }

                Tab("清单", systemImage: "list.bullet", value: WorkspaceTab.list) {
                    TaskPane(workspace: workspace, weather: weather, split: false, palette: palette, voice: todayVoice,
                             visible: activeTab == .list && !detailVisible, reminderRequest: $reminderRequest,
                             configureModel: openModelSettings)
                        .safeAreaInset(edge: .bottom, spacing: 0) { workspaceNotice(palette) }
                        .background { palette.taskBackground.ignoresSafeArea() }
                        .accessibilityHidden(detailVisible)
                }

                Tab("助理", systemImage: activeTab == .assistant ? "bubble.left.fill" : "bubble.left", value: WorkspaceTab.assistant) {
                    AssistantPane(workspace: workspace, voice: voice, isVisible: assistantVisible, palette: palette) {
                        workspace.pane = .assistant
                        opensModelSettings = true
                        showsSettings = true
                    }
                    .safeAreaInset(edge: .bottom, spacing: 0) { workspaceNotice(palette) }
                    .background { palette.paper.ignoresSafeArea() }
                    .accessibilityHidden(detailVisible)
                }

                Tab("设置", systemImage: activeTab == .settings ? "gearshape.fill" : "gearshape", value: WorkspaceTab.settings) {
                    Group {
                        if let models = workspace.models {
                            WorkspaceSettingsPane(workspace: workspace, models: models, theme: $theme,
                                                  language: $language, palette: palette, columns: nil,
                                                  thumbnailLayout: WorkspaceThumbnail.Layout(
                                                    split: false, assistantOnLeadingSide: assistantOnLeadingSide,
                                                    pane: workspace.pane, scope: workspace.scope, sideControls: false
                                                  ), opensModel: opensModelSettings, showsRootClose: opensModelSettings) {
                                showsSettings = false
                            }
                        }
                    }
                    .background { palette.paper.ignoresSafeArea() }
                    .accessibilityHidden(detailVisible)
                }
            }
            .paneVisibility(!detailVisible)

            if detailVisible, let detail = workspace.taskDetail {
                TaskDetailPane(workspace: workspace, detail: detail, split: false, palette: palette,
                               visible: detailVisible, reminderRequest: $reminderRequest, configureModel: openModelSettings)
                    .id(detail.id)
                    .transition(.opacity)
            }
        }
    }

    private func openModelSettings() {
        opensModelSettings = true
        showsSettings = true
    }

    private func duoAndSplitLayout(
        width: CGFloat, height: CGFloat, split: Bool, layout: WorkspaceColumns,
        usesSideToolbar: Bool, palette: WorkspacePalette
    ) -> some View {
        let tasksOnLeadingSide = !assistantOnLeadingSide
        let detailVisible = !showsSettings && workspace.taskDetail != nil && (split || workspace.pane == .tasks)
        let tasksVisible = !showsSettings && (split || (workspace.pane == .tasks && !detailVisible))
        let assistantVisible = !showsSettings && !detailVisible && (split || workspace.pane == .assistant)

        return ZStack(alignment: .topLeading) {
            TaskPane(workspace: workspace, weather: weather, split: split, palette: palette, voice: todayVoice,
                     visible: tasksVisible, reminderRequest: $reminderRequest, configureModel: openModelSettings)
                .safeAreaInset(edge: .bottom, spacing: 0) { workspaceNotice(palette) }
                .frame(width: split ? layout.width(onLeadingSide: tasksOnLeadingSide) : width)
                .clipped()
                .offset(x: split ? layout.offset(onLeadingSide: tasksOnLeadingSide) : 0)
                .paneVisibility(tasksVisible)

            AssistantPane(workspace: workspace, voice: voice, isVisible: assistantVisible, palette: palette) {
                workspace.pane = .assistant
                opensModelSettings = true
                showsSettings = true
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if !tasksVisible && assistantVisible { workspaceNotice(palette) }
            }
            .frame(width: split ? layout.width(onLeadingSide: assistantOnLeadingSide) : width)
            .clipped()
            .offset(x: split ? layout.offset(onLeadingSide: assistantOnLeadingSide) : 0)
            .paneVisibility(assistantVisible)

            if let detail = workspace.taskDetail {
                TaskDetailPane(workspace: workspace, detail: detail, split: split, palette: palette,
                               visible: detailVisible, reminderRequest: $reminderRequest, configureModel: openModelSettings)
                    .id(detail.id)
                    .frame(width: split ? layout.width(onLeadingSide: assistantOnLeadingSide) : width)
                    .clipped()
                    .offset(x: split ? layout.offset(onLeadingSide: assistantOnLeadingSide) : 0)
                    .paneVisibility(detailVisible)
            }

            if showsSettings, let models = workspace.models {
                WorkspaceSettingsPane(workspace: workspace, models: models, theme: $theme,
                                      language: $language, palette: palette, columns: split ? layout : nil,
                                      thumbnailLayout: WorkspaceThumbnail.Layout(
                                        split: split, assistantOnLeadingSide: assistantOnLeadingSide,
                                        pane: workspace.pane, scope: workspace.scope, sideControls: usesSideToolbar
                                      ), opensModel: opensModelSettings) {
                    showsSettings = false
                }
            }
        }
        .frame(width: width, height: max(0, height), alignment: .topLeading)
        .background {
            workspaceBackground(split: split, layout: layout, palette: palette)
        }
        .toolbar { workspaceToolbar(split: split, sideControls: usesSideToolbar, accent: palette.accent) }
        .toolbarVisibility(split ? .visible : .hidden, for: .navigationBar)
        .toolbarVisibility(usesSideToolbar ? .visible : .hidden, for: .bottomBar)
    }

    private func selectTab(_ tab: WorkspaceTab) {
        if tab == .settings {
            voice.interrupt()
            showsSettings = true
            return
        }
        if tab == .assistant {
            voice.interrupt()
            workspace.openMainAssistant()
            if workspace.taskDetail == nil { showsSettings = false }
            return
        }
        if !showsSettings, tab != activeTab, tab.pane == .tasks, workspace.pane == .tasks, workspace.taskDetail != nil {
            workspace.closeTaskDetail()
            if workspace.taskDetail != nil { return }
        }
        showsSettings = false
        workspace.pane = tab.pane
        if tab == .today { workspace.scope = .today }
        if tab == .list { workspace.scope = .all }
    }

    @ViewBuilder
    private func workspaceNotice(_ palette: WorkspacePalette) -> some View {
        if let notice = workspace.storageNotice ?? workspace.reminderNotice {
            HStack(spacing: 8) {
                Text(verbatim: notice)
                    .font(.footnote)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("workspace.notice")
                if workspace.needsRecovery {
                    Button("恢复上一版") { confirmsRecovery = true }
                        .alert("恢复上一版？", isPresented: $confirmsRecovery) {
                            Button("取消", role: .cancel) {}
                            Button("恢复") { workspace.restorePrevious() }
                        } message: {
                            Text("最近的修改可能丢失。将保留损坏的原件并校验附件。")
                        }
                } else if workspace.storageUnavailable {
                    Button("重新读取") { workspace.reloadTasks() }
                } else {
                    Button {
                        workspace.dismissNotices()
                    } label: {
                        Image(systemName: "xmark").frame(width: 44, height: 44)
                    }
                    .accessibilityLabel("关闭提示")
                }
            }
            .padding(.leading, 12)
            .padding(.trailing, 4)
            .background(palette.surface)
            .overlay(alignment: .top) { Divider() }
        }
    }

    @ViewBuilder
    private func workspaceBackground(split: Bool, layout: WorkspaceColumns, palette: WorkspacePalette) -> some View {
        Group {
            if split {
                HStack(spacing: 0) {
                    paneBackground(task: showsSettings || !assistantOnLeadingSide, palette: palette)
                        .frame(width: layout.leadingBackgroundWidth)
                    Rectangle()
                        .fill(palette.line)
                        .frame(width: WorkspaceColumns.separatorWidth)
                    paneBackground(task: assistantOnLeadingSide && !showsSettings, palette: palette)
                }
            } else {
                paneBackground(task: workspace.pane == .tasks && workspace.taskDetail == nil && !showsSettings,
                               palette: palette)
            }
        }
        .ignoresSafeArea(.container)
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private func paneBackground(task: Bool, palette: WorkspacePalette) -> some View {
        if task { palette.taskBackground } else { palette.paper }
    }

    @ToolbarContentBuilder
    private func workspaceToolbar(split: Bool, sideControls: Bool, accent: Color) -> some ToolbarContent {
        if split && !showsSettings {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    assistantOnLeadingSide.toggle()
                } label: {
                    Label("左右互换", systemImage: "arrow.left.arrow.right")
                }
                .accessibilityIdentifier("pane.swap")
            }
        }
        if sideControls {
            ToolbarItemGroup(placement: .bottomBar) {
                if !split {
                    navigationButton(.today, in: nil, accent: accent)
                    navigationButton(.list, in: nil, accent: accent)
                    navigationButton(.assistant, in: nil, accent: accent)
                } else if !showsSettings {
                    priorityButton(TaskTag.importantId, title: "重要", icon: "star", selectedIcon: "star.fill", accent: accent)
                    priorityButton(TaskTag.urgentId, title: "紧急", icon: "bolt", selectedIcon: "bolt.fill", accent: accent)
                }
                navigationButton(.settings, in: nil, accent: accent)
            }
        }
    }

    private func priorityButton(_ tag: String, title: LocalizedStringKey, icon: String, selectedIcon: String,
                                accent: Color) -> some View {
        let selected = workspace.scope == .all && workspace.tagFilterID == tag
        return Button {
            workspace.scope = .all
            workspace.tagFilterID = tag
            workspace.pane = .tasks
        } label: {
            Label(title, systemImage: selected ? selectedIcon : icon)
        }
        .tint(selected ? accent : Color.primary)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("pane.priority.\(tag)")
    }

    private func navigationButton(_ tab: WorkspaceTab, in palette: WorkspacePalette?, accent: Color) -> some View {
        let selected = tab == activeTab
        return Button {
            if tab == .settings {
                voice.interrupt()
                showsSettings.toggle()
                return
            }
            selectTab(tab)
        } label: {
            Label(tab.title, systemImage: tab.icon(selected))
        }
        .tint(selected ? accent : Color.primary)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier(tab.identifier)
    }
}

private enum WorkspaceTab: CaseIterable {
    case today, list, assistant, settings

    var pane: WorkspacePane { self == .assistant ? .assistant : .tasks }

    var title: LocalizedStringKey {
        switch self {
        case .today: "Today"
        case .list: "清单"
        case .assistant: "助理"
        case .settings: "设置"
        }
    }

    var identifier: String {
        switch self {
        case .today: "pane.tasks"
        case .list: "pane.list"
        case .assistant: "pane.assistant"
        case .settings: "pane.settings"
        }
    }

    func icon(_ selected: Bool) -> String {
        switch self {
        case .today: selected ? "sun.max.fill" : "sun.max"
        case .list: "list.bullet"
        case .assistant: selected ? "bubble.left.fill" : "bubble.left"
        case .settings: selected ? "gearshape.fill" : "gearshape"
        }
    }
}

private enum WorkspaceDevice {
    static let isDuo: Bool = {
        // The outer display has no hinge region. The model identifies its system sidebar.
#if targetEnvironment(simulator)
        ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] == "iPhone19,4"
#else
        var device = utsname()
        guard uname(&device) == 0 else { return false }
        return withUnsafeBytes(of: &device.machine) {
            String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) == "iPhone19,4"
        }
#endif
    }()
}

struct WorkspaceColumns {
    static let separatorWidth: CGFloat = 1

    let leadingWidth: CGFloat
    let trailingWidth: CGFloat
    let dividerWidth: CGFloat
    let leadingBackgroundWidth: CGFloat
    let hasHinge: Bool

    init(geometry: GeometryProxy) {
        let insets = geometry.safeAreaInsets
        let width = geometry.size.width
        var center = (width + insets.leading + insets.trailing) / 2 - insets.leading
        var gap = Self.separatorWidth
        var hasHinge = false
        if #available(iOS 27.1, *) {
            let hinge = geometry.reservedRegions(kind: .division, options: .includeInactive)
                .first { region in
                    let frame = region.frame
                    return frame.height > frame.width && frame.midX > 0 && frame.midX < width
                }
            if let hinge {
                hasHinge = true
                center = hinge.frame.midX
                if hinge.isActive { gap = max(gap, hinge.frame.width) }
            }
        }

        self.hasHinge = hasHinge
        dividerWidth = gap
        leadingWidth = max(0, center - gap / 2)
        trailingWidth = max(0, width - center - gap / 2)
        leadingBackgroundWidth = center + insets.leading - Self.separatorWidth / 2
    }

    func width(onLeadingSide: Bool) -> CGFloat {
        onLeadingSide ? leadingWidth : trailingWidth
    }

    func offset(onLeadingSide: Bool) -> CGFloat {
        onLeadingSide ? 0 : leadingWidth + dividerWidth
    }
}

private extension View {
    func paneVisibility(_ visible: Bool) -> some View {
        opacity(visible ? 1 : 0)
            .allowsHitTesting(visible)
            .accessibilityHidden(!visible)
    }
}

private struct TaskPane: View {
    let workspace: Workspace
    let weather: WorkspaceWeather
    let split: Bool
    let palette: WorkspacePalette
    let voice: VoiceComposerState
    let visible: Bool
    @Binding var reminderRequest: UUID?
    let configureModel: () -> Void
    @AppStorage("speechInputLanguage") private var speechLanguage: SpeechLanguagePreference = .system
    @Environment(\.locale) private var locale
    @Environment(\.dynamicTypeSize) private var size
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .largeTitle) private var dateSize = 38.0
    @State private var showsAllPending = false
    @State private var showsCompleted = false
    @State private var choosingWeatherCity = false
    @State private var completing: [UUID: CompletingRow] = [:]
    @State private var listEditMode: EditMode = .inactive
    @State private var deleteTarget: WorkspaceTaskListTarget?
    private let previewLimit = 6
    private struct CompletingRow {
        let task: WorkspaceTask
        let index: Int
        var drawCheck = false
    }
    private var showsFirstTask: Bool {
        workspace.scope == .today && workspace.tasks.isEmpty && !workspace.storageUnavailable
    }
    private var showsVoiceComposer: Bool { visible && workspace.scope == .today && workspace.taskDetail == nil }

    var body: some View {
        TimelineView(.everyMinute) { _ in
            Group {
                if workspace.scope == .today {
                    todayPage
                } else {
                    listContent
                        .overlay(alignment: .bottomTrailing) {
                            if !split && !listEditMode.isEditing { newTaskButton.padding([.trailing, .bottom], 14) }
                        }
                }
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .allowsHitTesting(!choosingWeatherCity || !split)
        .accessibilityHidden(choosingWeatherCity && split)
        .overlay {
            if choosingWeatherCity && split { weatherCityPicker }
        }
        .sheet(isPresented: Binding {
            choosingWeatherCity && !split
        } set: { presented in
            if !presented && !split { choosingWeatherCity = false }
        }) {
            weatherCityPicker
        }
        .onChange(of: workspace.scope) { _, scope in
            if scope != .today { choosingWeatherCity = false }
            if scope != .all { listEditMode = .inactive }
        }
        .onChange(of: choosingWeatherCity) { _, shown in
            if shown { voice.interrupt() }
        }
        .alert("删除任务？", isPresented: Binding {
            deleteTarget != nil
        } set: { shown in
            if !shown { deleteTarget = nil }
        }, presenting: deleteTarget) { target in
            Button("删除", role: .destructive) { workspace.deleteListTask(target) }
            Button("取消", role: .cancel) {}
        } message: { target in
            Text("将从清单移除「\(target.record.title)」。")
        }
    }

    private var todayPage: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 6) {
                if split { splitControls }
                todayContent
            }
            .padding(.horizontal, 14)
            .padding(.top, split ? 8 : 14)
            .padding(.bottom, 14)
        }
        .accessibilityIdentifier("task.list")
        .blur(radius: showsVoiceComposer && voice.isPresentingRecording && !reduceMotion ? 3 : 0)
        .allowsHitTesting(voice.phase == .idle)
        .accessibilityHidden(showsVoiceComposer && voice.phase != .idle)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if showsVoiceComposer { todayComposer }
        }
    }

    private var splitControls: some View {
        HStack(spacing: 9) {
            Picker("任务视图", selection: Binding {
                workspace.scope
            } set: { scope in
                workspace.pane = .tasks
                workspace.scope = scope
            }) {
                Text("Today").tag(TaskScope.today)
                Text("清单").tag(TaskScope.all)
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("task.scope")
            if (workspace.scope == .all && !listEditMode.isEditing) || workspace.taskDetail != nil {
                newTaskButton
            }
        }
        .padding(.bottom, 3)
    }

    @ViewBuilder private var todayContent: some View {
        todayHeader
        if showsFirstTask {
            firstTaskGuide
        } else {
            populatedToday
        }
    }

    private var firstTaskGuide: some View {
        ContentUnavailableView {
            Label("添加第一项任务", systemImage: "checklist")
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("task.today.firstTask")
        } description: {
            Text("记下今天要做的一件事，保存后就能在 Today 看到它。")
        } actions: {
            Button {
                workspace.openTaskDetail()
            } label: {
                Label("新建任务", systemImage: "plus")
                    .frame(minHeight: 36)
            }
            .buttonStyle(.borderedProminent)
            .accessibilityIdentifier("task.today.firstAdd")
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 14)
    }

    @ViewBuilder private var populatedToday: some View {
        let pending = workspace.openTasks
        let remaining = max(0, pending.count - previewLimit)
        let visibleRows = todayRows(pending)
        let completed = workspace.completedToday.filter { completing[$0.id] == nil }
        Text("待处理 \(pending.count)")
            .font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
            .monospacedDigit()
            .accessibilityAddTraits(.isHeader)
            .accessibilityIdentifier("task.today.pendingCount")
        if visibleRows.isEmpty { emptyTasks }
        VStack(spacing: 0) {
            ForEach(visibleRows) { taskRow($0) }
        }
        if remaining > 0 {
            Button {
                showsAllPending.toggle()
            } label: {
                Label(showsAllPending ? "收起" : "更多（\(remaining)）", systemImage: showsAllPending ? "chevron.up" : "chevron.down")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(palette.accent)
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("task.today.more")
        }
        recommendationSection
        if !completed.isEmpty {
            DisclosureGroup(isExpanded: $showsCompleted) {
                VStack(spacing: 0) {
                    ForEach(completed) { taskRow($0) }
                }
                .padding(.top, 4)
            } label: {
                Text("今日已完成 · \(completed.count)")
                    .font(.subheadline.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
            }
            .padding(.top, 4)
        }
    }

    private func todayRows(_ pending: [WorkspaceTask]) -> [WorkspaceTask] {
        var rows = pending
        for row in completing.values.sorted(by: { $0.index < $1.index }) {
            rows.insert(row.task, at: min(row.index, rows.count))
        }
        return showsAllPending ? rows : Array(rows.prefix(previewLimit))
    }

    private var todayHeader: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) {
                dateHeading
                Spacer(minLength: 2)
                weatherButton
            }
            VStack(alignment: .leading, spacing: 3) {
                dateHeading
                weatherButton
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
        .padding(.bottom, split ? 1 : 7)
    }

    private var weatherButton: some View {
        TodayWeatherButton(weather: weather, palette: palette) { choosingWeatherCity = true }
    }

    private var weatherCityPicker: some View {
        WeatherCityPicker(weather: weather) { choosingWeatherCity = false }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(palette.paper)
    }

    private var dateHeading: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(workspace.now, format: .dateTime.month().day().locale(locale))
                .font(.system(size: dateSize, weight: .semibold))
            Text(workspace.now, format: .dateTime.weekday(.wide).locale(locale))
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
        .accessibilityIdentifier("task.today.date")
    }

    @ViewBuilder private var recommendationSection: some View {
        let recommendations = workspace.recommendations
        if !recommendations.isEmpty || workspace.canUndoRecommendation {
            VStack(alignment: .leading, spacing: 6) {
                Text("今日推荐")
                    .font(.subheadline.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("task.today.recommendations")
                ForEach(recommendations) { recommendation in
                    HStack(spacing: 8) {
                        Button {
                            workspace.openTaskDetail(recommendation.id)
                        } label: {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(verbatim: recommendation.task.title).font(.subheadline.weight(.semibold))
                                Text(verbatim: recommendation.reason).font(.footnote).foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("打开任务详情 \(recommendation.task.title)")
                        .accessibilityHint(Text(verbatim: recommendation.reason))
                        .accessibilityIdentifier("task.today.openRecommendation")
                        Button {
                            workspace.acceptRecommendation(recommendation.id)
                        } label: {
                            Image(systemName: "plus").font(.headline)
                                .frame(width: 44, height: 44)
                                .background(palette.wash, in: Circle())
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(palette.accent)
                        .accessibilityLabel("添加到今天 \(recommendation.task.title)")
                        .accessibilityIdentifier("task.today.acceptRecommendation")
                    }
                    .padding(.horizontal, 9).padding(.vertical, 5)
                    .background(palette.surface, in: RoundedRectangle(cornerRadius: 12))
                }
                if workspace.canUndoRecommendation {
                    HStack {
                        Text("已添加到今天").foregroundStyle(.secondary)
                        Spacer()
                        Button {
                            workspace.undoRecommendation()
                        } label: {
                            Text("撤销").frame(minWidth: 44, minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(palette.accent)
                        .accessibilityIdentifier("task.today.undoRecommendation")
                    }
                    .font(.subheadline)
                }
            }
        }
    }

    @State private var search = ""
    private var query: String { search.trimmingCharacters(in: .whitespacesAndNewlines) }
    private func matches(in group: WorkspaceTaskListGroup) -> [WorkspaceTask] {
        workspace.taskListTasks(in: group).filter {
            query.isEmpty || $0.title.localizedCaseInsensitiveContains(query) || $0.notes.localizedCaseInsensitiveContains(query)
        }
    }

    private var listContent: some View {
        VStack(alignment: .leading, spacing: 6) {
            VStack(alignment: .leading, spacing: 5) {
                if split { splitControls }
                Text("清单").font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
                TextField("搜索标题或备注", text: $search)
                    .textFieldStyle(.roundedBorder)
                    .onChange(of: search) { _, _ in listEditMode = .inactive }
                HStack(spacing: 8) {
                    tagFilters
                    Button(listEditMode.isEditing ? "完成" : "排序") {
                        withAnimation(reduceMotion ? nil : .default) {
                            listEditMode = listEditMode.isEditing ? .inactive : .active
                        }
                    }
                    .font(.subheadline.weight(.semibold))
                    .buttonStyle(.plain)
                    .foregroundStyle(palette.accent)
                    .padding(.horizontal, 4)
                    .frame(minWidth: 44, minHeight: 44)
                    .disabled(!query.isEmpty)
                    .accessibilityIdentifier("task.list.reorder")
                }
            }
            .padding(.horizontal, 14)
            .padding(.top, split ? 8 : 14)

            List {
                let groups = WorkspaceTaskListGroup.allCases.filter { !matches(in: $0).isEmpty }
                if groups.isEmpty {
                    if query.isEmpty { emptyTasks.listRowBackground(Color.clear) }
                    else { Text("没有匹配的任务").listRowBackground(Color.clear) }
                }
                ForEach(groups) { listSection($0) }
            }
            .accessibilityIdentifier("task.list")
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .safeAreaPadding(.bottom, split ? 8 : 72)
            .environment(\.editMode, $listEditMode)
        }
    }

    private func listTitle(for group: WorkspaceTaskListGroup) -> LocalizedStringKey {
        switch group {
        case .overdue: "逾期"
        case .pending: "其他待办"
        case .future: "未来"
        case .completed: "已完成"
        }
    }

    private func listSection(_ group: WorkspaceTaskListGroup) -> some View {
        let tasks = matches(in: group)
        let filter = workspace.tagFilterID
        let ids = tasks.map(\.id)
        return Section {
            ForEach(tasks) { task in
                listRow(task, group: group, ids: ids, filter: filter)
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                    .listRowInsets(EdgeInsets(top: 0, leading: 14, bottom: 0, trailing: 14))
                    .moveDisabled(!query.isEmpty || group == .completed || tasks.count < 2)
            }
            .onMove { offsets, destination in
                workspace.moveTaskListTasks(in: group, from: offsets, to: destination, expectedIDs: ids, expectedFilter: filter)
            }
        } header: {
            Text(listTitle(for: group))
                .foregroundStyle(group == .overdue ? Color.red : .secondary)
                .accessibilityAddTraits(.isHeader)
        }
    }

    private func listRow(_ task: WorkspaceTask, group: WorkspaceTaskListGroup, ids: [UUID], filter: String?) -> some View {
        let target = workspace.taskListTarget(task.id)
        return taskRow(task)
            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                if let target, !listEditMode.isEditing {
                    listRowActions(target, canPlanToday: !workspace.isOnToday(task), swipe: true)
                }
            }
            .contextMenu {
                if let target, !listEditMode.isEditing {
                    listRowActions(target, canPlanToday: !workspace.isOnToday(task), swipe: false)
                }
            }
            .accessibilityActions {
                if listEditMode.isEditing && group != .completed, let index = ids.firstIndex(of: task.id) {
                    if index > 0 {
                        Button("向上移动") {
                            workspace.moveTaskListTasks(in: group, from: IndexSet(integer: index), to: index - 1,
                                                        expectedIDs: ids, expectedFilter: filter)
                        }
                    }
                    if index < ids.count - 1 {
                        Button("向下移动") {
                            workspace.moveTaskListTasks(in: group, from: IndexSet(integer: index), to: index + 2,
                                                        expectedIDs: ids, expectedFilter: filter)
                        }
                    }
                } else if let target, !listEditMode.isEditing {
                    listRowActions(target, canPlanToday: !workspace.isOnToday(task), swipe: false)
                }
            }
    }

    @ViewBuilder private func listRowActions(_ target: WorkspaceTaskListTarget, canPlanToday: Bool, swipe: Bool) -> some View {
        if target.record.completedAt == nil {
            Button {
                reminderRequest = workspace.openListTaskReminder(target)
            } label: {
                Label("提醒", systemImage: "bell")
            }
            .tint(palette.accent)
            .accessibilityIdentifier("task.list.action.reminder")
            if canPlanToday {
                Button {
                    workspace.planListTaskToday(target)
                } label: {
                    Label("安排到今天", systemImage: "calendar.badge.plus")
                }
                .tint(.blue)
                .accessibilityIdentifier("task.list.action.planToday")
            }
        }
        Button(role: swipe ? nil : .destructive) {
            deleteTarget = target
        } label: {
            Label("删除", systemImage: "trash")
        }
        .tint(.red)
        .accessibilityIdentifier("task.list.action.delete")
    }

    private var emptyTasks: some View {
        Text("没有待处理任务")
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
    }

    private var todayComposer: some View {
        VStack(alignment: .leading, spacing: 6) {
            todayVoiceStatus
            HStack(spacing: 9) {
                TaskVoiceHoldButton(voice: voice, palette: palette, visible: showsVoiceComposer, allowsEditing: false,
                                    identifier: "today.voice.entry", title: "按住告诉 Yohar",
                                    trailingCoverage: showsFirstTask ? 0 : 63) {
                    guard workspace.prepareTodayVoice() else { return }
                    UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                    voice.begin(language: speechLanguage.resolvedLanguage(), hasDraft: false) { text, action in
                        guard action == .send else { return }
                        Task { await workspace.createTodayTaskFromVoice(text) }
                    }
                }
                .disabled(workspace.hasPendingTodayVoiceTask || workspace.storageUnavailable)
                if !showsFirstTask {
                    newTaskButton.disabled(voice.phase != .idle || workspace.isPreparingTodayVoice)
                        .opacity(voice.isPresentingRecording ? 0 : 1)
                        .accessibilityHidden(voice.isPresentingRecording)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .background(alignment: .bottom) {
            palette.paper.opacity(0.90).ignoresSafeArea(edges: .bottom)
        }
    }

    @ViewBuilder private var todayVoiceStatus: some View {
        if workspace.isPreparingTodayVoice {
            ProgressView("正在整理任务…").accessibilityIdentifier("today.voice.processing")
        } else if let result = workspace.todayVoiceResult, result == .created || result == .createdReminderExpired {
            todayVoiceReceipt(result)
        } else if let result = workspace.todayVoiceResult {
            VStack(alignment: .leading, spacing: 2) {
                Text(todayVoiceMessage(result))
                    .font(.footnote)
                    .accessibilityIdentifier("today.voice.status")
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 9) { todayVoiceActions(result) }
                    VStack(alignment: .leading, spacing: 0) { todayVoiceActions(result) }
                }
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(palette.accent)
            }
        } else if let notice = voice.notice {
            Text(verbatim: notice).font(.footnote).foregroundStyle(.secondary)
                .accessibilityIdentifier("today.voice.status")
        }
    }

    private func todayVoiceReceipt(_ result: Workspace.TodayVoiceResult) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 6) {
                todayVoiceReceiptLabel(result).fixedSize(horizontal: true, vertical: false)
                Spacer(minLength: 0)
                todayVoiceReceiptButtons
            }
            VStack(alignment: .leading, spacing: 0) {
                todayVoiceReceiptLabel(result)
                todayVoiceReceiptButtons
            }
        }
    }

    private func todayVoiceReceiptLabel(_ result: Workspace.TodayVoiceResult) -> some View {
        Label(todayVoiceMessage(result), systemImage: "checkmark.circle")
            .font(.footnote)
            .accessibilityIdentifier("today.voice.status")
    }

    private var todayVoiceReceiptButtons: some View {
        HStack(spacing: 0) {
            Button { workspace.openTodayVoiceReceipt() } label: {
                Text("查看任务").padding(.horizontal, 4).frame(minHeight: 44)
            }
            .accessibilityIdentifier("today.voice.openTask")
            Button { workspace.dismissTodayVoiceReceipt() } label: {
                Image(systemName: "xmark")
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("关闭提示")
            .accessibilityIdentifier("today.voice.dismiss")
        }
        .buttonStyle(.plain)
        .font(.footnote.weight(.semibold))
        .foregroundStyle(palette.accent)
    }

    private func todayVoiceMessage(_ result: Workspace.TodayVoiceResult) -> LocalizedStringKey {
        switch result {
        case .created: "已创建任务"
        case .createdReminderExpired: "已创建任务，提醒时间已过。"
        case .configureModel: "请先添加模型，再使用语音新建任务。"
        case .retryCapture: "没能整理刚才的语音，请重试。"
        case .retrySave: "任务尚未保存，已保留整理后的内容。"
        case .replacedLibrary: "任务库已更换。请放弃并重新录入。"
        }
    }

    @ViewBuilder private func todayVoiceActions(_ result: Workspace.TodayVoiceResult) -> some View {
        switch result {
        case .created, .createdReminderExpired:
            EmptyView()
        case .configureModel:
            if workspace.models?.assistantProvider == nil {
                Button(action: configureModel) {
                    Text("设置模型").frame(minHeight: 44)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("today.voice.configure")
            } else if workspace.hasPendingTodayVoiceTask {
                todayVoiceRetry("重试整理")
            }
            if workspace.hasPendingTodayVoiceTask { todayVoiceDiscard }
        case .retryCapture, .retrySave:
            todayVoiceRetry(result == .retrySave ? "重试保存" : "重试整理")
            todayVoiceDiscard
        case .replacedLibrary:
            todayVoiceDiscard
        }
    }

    private func todayVoiceRetry(_ label: LocalizedStringKey) -> some View {
        Button {
            Task { await workspace.retryTodayVoiceTask() }
        } label: {
            Text(label).frame(minHeight: 44)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("today.voice.retry")
    }

    private var todayVoiceDiscard: some View {
        Button(role: .cancel) { workspace.discardTodayVoiceTask() } label: {
            Text("放弃").frame(minHeight: 44)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("today.voice.discard")
    }

    private var newTaskButton: some View {
        Button {
            workspace.openTaskDetail()
        } label: {
            if split && (workspace.scope == .all || workspace.taskDetail != nil) {
                Label("新建任务", systemImage: "plus")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(palette.onAccent)
                    .padding(.horizontal, 13)
                    .frame(minHeight: 44)
                    .background(palette.accent, in: Capsule())
            } else {
                Image(systemName: "plus")
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(palette.onAccent)
                    .frame(width: 54, height: 54)
                    .contentShape(Circle())
                    .glassEffect(.regular.tint(palette.accent).interactive(), in: .circle)
            }
        }
        .buttonStyle(.plain)
        .disabled(workspace.storageUnavailable)
        .accessibilityLabel("新建任务")
        .accessibilityIdentifier("task.new")
    }

    private var tagFilters: some View {
        ScrollViewReader { reader in
            ScrollView(.horizontal) {
                HStack(spacing: 6) {
                    tagFilter(nil, name: String(localized: "全部")).id("all")
                    ForEach(workspace.tags) { tag in tagFilter(tag, name: tag.name).id(tag.id) }
                }
            }
            .scrollIndicators(.hidden)
            .accessibilityLabel("按标签筛选")
            .onChange(of: workspace.tagFilterID, initial: true) { _, tag in
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) {
                    reader.scrollTo(tag ?? "all", anchor: .center)
                }
            }
        }
    }

    private func tagFilter(_ tag: TaskTag?, name: String) -> some View {
        let selected = workspace.tagFilterID == tag?.id
        return Button {
            workspace.tagFilterID = tag?.id
            workspace.pane = .tasks
        } label: {
            Text(verbatim: name)
                .font(.footnote.weight(selected ? .semibold : .regular))
                .padding(.horizontal, 9)
                .frame(minHeight: 44)
                .background {
                    Capsule().fill((tag?.color.tint ?? palette.accent).opacity(selected ? 0.25 : 0.10))
                        .padding(.vertical, 6)
                }
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("task.filter.\(tag?.id ?? "all")")
    }

    private func taskRow(_ task: WorkspaceTask) -> some View {
        let selected = workspace.taskDetail?.taskID == task.id
        let done = task.completedAt != nil
        let completion = workspace.scope == .today ? completing[task.id] : nil
        return HStack(spacing: 0) {
            Button {
                complete(task)
            } label: {
                ZStack {
                    Image(systemName: done ? "checkmark.circle.fill" : "circle")
                        .font(.title3)
                        .foregroundStyle(done ? Color.green : palette.accent)
                    if let completion {
                        Path { checkmark in
                            checkmark.move(to: CGPoint(x: 3, y: 8))
                            checkmark.addLine(to: CGPoint(x: 7, y: 12))
                            checkmark.addLine(to: CGPoint(x: 14, y: 4))
                        }
                        .trim(from: 0, to: completion.drawCheck ? 1 : 0)
                        .stroke(Color.green, style: StrokeStyle(lineWidth: 1.8, lineCap: .round, lineJoin: .round))
                        .frame(width: 17, height: 16)
                    }
                }
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(done ? "撤销完成 \(task.title)" : "完成 \(task.title)")

            Button {
                workspace.openTaskDetail(task.id)
            } label: {
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: task.title).font(.body.weight(.medium)).strikethrough(done)
                        .lineLimit(size.isAccessibilitySize ? nil : 1)
                        .opacity(completion?.drawCheck == true ? 0.2 : (done ? 0.65 : 1))
                    taskMetadata(task)
                }
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .padding(.trailing, 8)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("task.row")
            .accessibilityAddTraits(selected ? .isSelected : [])
        }
        .padding(.vertical, 5)
        .background(selected || workspace.savedTaskID == task.id ? palette.wash : .clear,
                    in: RoundedRectangle(cornerRadius: 10))
        .overlay(alignment: .bottom) {
            Rectangle().fill(palette.line).frame(height: 1).padding(.leading, 44)
                .accessibilityHidden(true).allowsHitTesting(false)
        }
        .disabled(completion != nil)
        .accessibilityHidden(completion != nil)
        .transition(.opacity)
    }

    private func complete(_ task: WorkspaceTask) {
        guard workspace.scope == .today, task.completedAt == nil, !reduceMotion,
              let index = todayRows(workspace.openTasks).firstIndex(where: { $0.id == task.id }) else {
            workspace.toggleComplete(task.id)
            return
        }
        guard workspace.toggleComplete(task.id) else { return }
        completing[task.id] = CompletingRow(task: task, index: index)
        Task { @MainActor in
            await Task.yield()
            withAnimation(.easeOut(duration: 0.18)) { completing[task.id]?.drawCheck = true }
            try? await Task.sleep(for: .milliseconds(180))
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) {
                completing[task.id] = nil
            }
        }
    }

    private func taskMetadata(_ task: WorkspaceTask) -> some View {
        let filtered = workspace.scope == .all ? workspace.tagFilterID : nil
        let tags = workspace.tags.filter { task.tagIDs.contains($0.id) }
        let ordered = tags.filter { $0.id == filtered } + tags.filter { $0.id != filtered }
        return ViewThatFits(in: .horizontal) {
            metadataLine(task, tags: ordered, limit: 2).fixedSize(horizontal: true, vertical: false)
            metadataLine(task, tags: ordered, limit: 1).fixedSize(horizontal: true, vertical: false)
            metadataLine(task, tags: ordered, limit: 0).fixedSize(horizontal: true, vertical: false)
            VStack(alignment: .leading, spacing: 4) {
                taskDeadlineOrPlan(task)
                if let reminder = task.reminderAt, task.completedAt == nil { reminderMetadata(reminder) }
                tagMetadata(ordered, limit: 0)
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
    }

    private func metadataLine(_ task: WorkspaceTask, tags: [TaskTag], limit: Int) -> some View {
        HStack(spacing: 4) {
            taskDeadlineOrPlan(task).lineLimit(1)
            if let reminder = task.reminderAt, task.completedAt == nil {
                reminderMetadata(reminder)
                    .fixedSize(horizontal: !size.isAccessibilitySize, vertical: false)
                    .layoutPriority(1)
            }
            tagMetadata(tags, limit: limit)
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }

    @ViewBuilder private func tagMetadata(_ tags: [TaskTag], limit: Int) -> some View {
        ForEach(tags.prefix(limit)) { tag in TaskTagChip(tag: tag) }
        if tags.count > limit {
            Text("+\(tags.count - limit)").accessibilityLabel("另有 \(tags.count - limit) 个标签")
        }
    }

    @ViewBuilder private func taskDeadlineOrPlan(_ task: WorkspaceTask) -> some View {
        if let date = task.deadline {
            if workspace.calendar.isDate(date, inSameDayAs: workspace.now) { Text("今天截止") }
            else { Text("截止 \(date.formatted(.dateTime.month().day().locale(locale)))") }
        } else if task.reminderAt == nil || task.completedAt != nil, let date = task.plannedDay {
            if workspace.calendar.isDate(date, inSameDayAs: workspace.now) { Text("已安排今天") }
            else { Text("安排 \(date.formatted(.dateTime.month().day().locale(locale)))") }
        }
    }

    private func reminderMetadata(_ reminder: Date) -> some View {
        let expired = reminder <= workspace.now
        let today = workspace.calendar.isDate(reminder, inSameDayAs: workspace.now)
        let clockOnly = Date.FormatStyle.dateTime.hour().minute()
        let text = reminder.formatted((today ? clockOnly : clockOnly.month().day()).locale(locale))
        let fullTime = reminder.formatted(.dateTime.year().month().day().hour().minute().locale(locale))
        return HStack(spacing: 3) {
            Image(systemName: expired ? "bell.slash" : "bell")
                .accessibilityHidden(true)
            Text(verbatim: text)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(expired ? Text("提醒时间已过，\(fullTime)") : Text("提醒，\(fullTime)"))
    }

}
