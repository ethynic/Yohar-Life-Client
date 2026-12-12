import SwiftUI
import UserNotifications

@main
struct YoharLifeApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @AppStorage("appearance") private var themePreference = AppTheme.blue.rawValue
    @AppStorage("language") private var language: AppLanguage = .system

    private var theme: Binding<AppTheme> {
        Binding(get: {
            let appearance = NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua])
            let scheme: ColorScheme = appearance == .darkAqua ? .dark : .light
            return AppTheme(preference: themePreference, systemScheme: scheme)
        }, set: { themePreference = $0.rawValue })
    }

    var body: some Scene {
        Window("Yohar Life", id: "main") {
            TaskWindow(workspace: delegate.workspace, updates: delegate.updates, models: delegate.models,
                       theme: theme, language: $language)
                .environment(\.locale, language.locale)
                .preferredColorScheme(theme.wrappedValue.preferredScheme)
                .onAppear {
                    if themePreference == "purple" { themePreference = theme.wrappedValue.rawValue }
                }
                .frame(minWidth: 620, minHeight: 460)
        }
        .defaultSize(width: 1080, height: 740)
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    let updates = AppUpdates()
    let models = TaskModelSettings()
    let workspace: TaskWorkspace = {
        let store = TaskFileStore.applicationSupport()
        let memory = UserMemoryAgent(store: UserMemoryStore(directory: store.directory), model: AppleMemoryModel.make())
        return TaskWorkspace(store: store, reminders: TaskReminders(), memory: memory)
    }()

    func applicationDidFinishLaunching(_ notification: Notification) {
        workspace.reminders?.center.delegate = self
        updates.start()
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard (NSApp.keyWindow?.firstResponder as? NSTextView)?.hasMarkedText() != true else { return .terminateCancel }
        guard let editor = workspace.editor, !editor.isNew || editor.isManualNew, editor.isDirty else {
            return finishTermination(sender)
        }
        if workspace.saveEditor() { return finishTermination(sender) }

        let alert = NSAlert()
        alert.messageText = String(localized: "有未保存的更改")
        alert.informativeText = String(localized: "退出前要保存当前任务吗？")
        let canSave = editor.canSave
        if canSave { alert.addButton(withTitle: String(localized: "保存")) }
        alert.addButton(withTitle: String(localized: "继续编辑"))
        alert.addButton(withTitle: String(localized: "放弃更改"))
        let action = alert.runModal()
        if canSave, action == .alertFirstButtonReturn {
            return workspace.saveEditor() ? finishTermination(sender) : .terminateCancel
        }
        let discard = canSave ? NSApplication.ModalResponse.alertThirdButtonReturn : .alertSecondButtonReturn
        return action == discard ? finishTermination(sender) : .terminateCancel
    }

    private func finishTermination(_ sender: NSApplication) -> NSApplication.TerminateReply {
        Task {
            await workspace.reminders?.finishPendingUpdates(onlyIfAuthorized: true)
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}
