import Foundation
import Observation
import Sparkle

struct UpdateFeeds {
    let primary: URL
    let backup: URL

    init?(info: [String: Any]) {
        guard let primary = Self.secureURL(info["SUFeedURL"]),
              let backup = Self.secureURL(info["YoharBackupFeedURL"]),
              primary != backup,
              let key = info["SUPublicEDKey"] as? String,
              Data(base64Encoded: key)?.count == 32
        else { return nil }
        self.primary = primary
        self.backup = backup
    }

    private static func secureURL(_ value: Any?) -> URL? {
        guard let text = value as? String,
              let parts = URLComponents(string: text), parts.scheme?.lowercased() == "https",
              let host = parts.host, !host.isEmpty, parts.user == nil, parts.password == nil,
              parts.fragment == nil
        else { return nil }
        return parts.url
    }
}

enum UpdateFallback {
    static func isRecoverable(_ error: any Error) -> Bool {
        let error = error as NSError
        if error.domain == NSURLErrorDomain {
            let recoverable: [URLError.Code] = [.timedOut, .cannotFindHost, .dnsLookupFailed,
                                                .cannotConnectToHost, .networkConnectionLost, .notConnectedToInternet]
            return recoverable.contains(URLError.Code(rawValue: error.code))
        }
        guard error.domain == SUSparkleErrorDomain,
              error.code == Int(SUError.downloadError.rawValue) || error.code == Int(SUError.appcastError.rawValue)
        else { return false }
        if let cause = error.userInfo[NSUnderlyingErrorKey] as? NSError { return isRecoverable(cause) }

        // Sparkle 2.10.1 supplies HTTP statuses in this downloader error's text, without a typed status field.
        let message = error.localizedDescription
        guard message.hasPrefix("A network error occurred while downloading "),
              let match = message.firstMatch(of: #/\(([0-9]{3})\)$/#), let status = Int(match.1)
        else { return false }
        return [404, 408, 410, 429, 500, 502, 503, 504].contains(status)
    }
}

@MainActor
private final class UpdateUserDriver: SPUStandardUserDriver {
    var hidesRecoverableError: ((any Error) -> Bool)?

    override func showUpdaterError(_ error: any Error, acknowledgement: @escaping () -> Void) {
        if hidesRecoverableError?(error) == true {
            acknowledgement()
        } else {
            super.showUpdaterError(error, acknowledgement: acknowledgement)
        }
    }
}

@MainActor
@Observable
final class AppUpdates: NSObject, SPUUpdaterDelegate {
    private(set) var notice: String?
    private(set) var ready = false
    private(set) var canCheck = false
    private(set) var automaticChecks = true
    private(set) var automaticInstall = false

    private let feeds: UpdateFeeds?
    private var updater: SPUUpdater?
    private var observations: [NSKeyValueObservation] = []
    private var onBackup = false

    override init() {
        feeds = UpdateFeeds(info: Bundle.main.infoDictionary ?? [:])
        notice = feeds == nil ? String(localized: "此版本尚未配置软件更新。") : nil
        super.init()
    }

    func start() {
        guard feeds != nil, updater == nil else { return }
        let driver = UpdateUserDriver(hostBundle: .main, delegate: nil)
        driver.hidesRecoverableError = { [weak self] error in
            self?.onBackup == false && UpdateFallback.isRecoverable(error)
        }
        let updater = SPUUpdater(hostBundle: .main, applicationBundle: .main, userDriver: driver, delegate: self)
        do {
            try updater.start()
            self.updater = updater
            ready = true
            syncAvailability()
            let properties: [KeyPath<SPUUpdater, Bool>] = [
                \.canCheckForUpdates, \.sessionInProgress, \.automaticallyChecksForUpdates, \.automaticallyDownloadsUpdates,
            ]
            observations = properties.map { key in
                updater.observe(key, options: [.new]) { [weak self] _, _ in
                    Task { @MainActor in self?.syncAvailability() }
                }
            }
        } catch {
            notice = String(localized: "软件更新暂不可用。")
        }
    }

    func check() {
        guard let updater, updater.canCheckForUpdates, !updater.sessionInProgress else { return }
        notice = nil
        updater.checkForUpdates()
        syncAvailability()
    }

    func setAutomaticChecks(_ enabled: Bool) {
        updater?.automaticallyChecksForUpdates = enabled
        syncAvailability()
    }

    func setAutomaticInstall(_ enabled: Bool) {
        updater?.automaticallyDownloadsUpdates = enabled
        syncAvailability()
    }

    func feedURLString(for updater: SPUUpdater) -> String? {
        let feed = onBackup ? feeds?.backup : feeds?.primary
        return feed?.absoluteString
    }

    func updater(_ updater: SPUUpdater, didFindValidUpdate item: SUAppcastItem) {
        let version = item.displayVersionString
        notice = String(localized: "发现新版本 \(version)。")
    }

    func updaterDidNotFindUpdate(_ updater: SPUUpdater, error: any Error) {
        let value = (error as NSError).userInfo[SPUNoUpdateFoundReasonKey] as? NSNumber
        switch value.flatMap({ SPUNoUpdateFoundReason(rawValue: $0.int32Value) }) {
        case .onLatestVersion:
            notice = String(localized: "已是最新版本。")
        case .onNewerThanLatestVersion:
            notice = String(localized: "当前版本高于更新源中的版本。")
        case .systemIsTooOld:
            notice = String(localized: "新版本需要更高版本的 macOS。")
        default:
            notice = String(localized: "暂无与此 Mac 兼容的更新。")
        }
    }

    func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor check: SPUUpdateCheck, error: (any Error)?) {
        let fromBackup = onBackup
        onBackup = false
        if let error, !fromBackup, UpdateFallback.isRecoverable(error) {
            if check == .updates || (check == .updatesInBackground && updater.automaticallyChecksForUpdates) {
                onBackup = true
                notice = String(localized: "主更新源暂不可用，正在尝试备用源。")
                if check == .updates {
                    updater.checkForUpdates()
                } else {
                    updater.checkForUpdatesInBackground()
                }
                syncAvailability()
                return
            }
        }
        if let error {
            let result = error as NSError
            if result.domain != SUSparkleErrorDomain
                || ![SUError.noUpdateError, .installationCanceledError, .installationAuthorizeLaterError]
                    .contains(where: { Int($0.rawValue) == result.code }) {
                notice = String(localized: "暂时无法完成软件更新，请稍后重试。")
            }
        } else if fromBackup, notice == String(localized: "主更新源暂不可用，正在尝试备用源。") {
            notice = nil
        }
        syncAvailability()
    }

    private func syncAvailability() {
        guard let updater else { return }
        automaticChecks = updater.automaticallyChecksForUpdates
        automaticInstall = updater.automaticallyDownloadsUpdates
        canCheck = updater.canCheckForUpdates && !updater.sessionInProgress
    }
}
