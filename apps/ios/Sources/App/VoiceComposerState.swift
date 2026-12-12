import CoreGraphics
import Foundation
import Observation

enum VoiceCaptureEvent {
    case ready, interrupted, failed
    case text(String)
    case level(Double)
}

enum VoiceCaptureError: LocalizedError {
    case permissionDenied, permissionGranted, unsupportedLanguage, modelUnavailable, microphoneUnavailable

    var errorDescription: String? {
        switch self {
        case .permissionDenied: String(localized: "麦克风权限未开启。可在系统设置中开启，或继续打字。")
        case .permissionGranted: String(localized: "麦克风已授权，再长按说话。")
        case .unsupportedLanguage: String(localized: "当前设备不支持所选语言的本机听写。")
        case .modelUnavailable: String(localized: "本机语音模型暂未准备好。可以重试或继续打字。")
        case .microphoneUnavailable: String(localized: "麦克风暂不可用，可以继续打字。")
        }
    }
}

@MainActor
protocol VoiceCapture: AnyObject {
    func prepare(language: SpeechInputLanguage, installing: () -> Void) async throws
    func start(events: @escaping @MainActor (VoiceCaptureEvent) -> Void) async throws
    func finish() async throws -> String
    func cancel()
}

@MainActor
@Observable
final class VoiceComposerState {
    enum Phase { case idle, preparing, installing, listening, finishing }
    enum Action { case send, append, edit, cancel, keep }

    private(set) var phase: Phase = .idle
    private(set) var transcript = ""
    private(set) var meter = VoiceMeter()
    private(set) var recordingBeganAt: Date?
    private(set) var ribbonReleasedAt: Date?
    private(set) var ribbonReleaseLevel = 0.0
    private(set) var targetEntry = 0
    private(set) var target: Action = .send
    private(set) var homeAction: Action = .send
    private(set) var notice: String?
    private(set) var editRequest = 0

    private static weak var recordingOwner: VoiceComposerState?
    private var ribbonRelease: Task<Void, Never>?

    private let makeCapture: @MainActor () -> any VoiceCapture
    private let preservesInterruptedTranscript: Bool
    private var capture: (any VoiceCapture)?
    private var attempt: UUID?
    private var releasedDuringInstallation = false
    private var startup: Task<Void, Never>?
    private var finalization: Task<Void, Never>?
    private var finishTimeout: Task<Void, Never>?
    private var apply: ((String, Action) -> Void)?

    init(makeCapture: @escaping @MainActor () -> any VoiceCapture, preservesInterruptedTranscript: Bool = true) {
        self.makeCapture = makeCapture
        self.preservesInterruptedTranscript = preservesInterruptedTranscript
    }

    func begin(language: SpeechInputLanguage, hasDraft: Bool, accessible: Bool = false,
               apply: @escaping (String, Action) -> Void) {
        guard phase == .idle else { return }
        guard Self.recordingOwner == nil else {
            notice = String(localized: "有另一处正在听写，请结束后再试。")
            return
        }
        Self.recordingOwner = self
        ribbonRelease?.cancel()
        ribbonReleasedAt = nil
        recordingBeganAt = nil
        let id = UUID()
        let capture = makeCapture()
        attempt = id
        self.capture = capture
        self.apply = apply
        notice = nil
        transcript = ""
        meter = VoiceMeter()
        releasedDuringInstallation = false
        homeAction = accessible ? .edit : (hasDraft ? .append : .send)
        target = homeAction
        phase = .preparing
        startup = Task { [weak self] in
            do {
                try await capture.prepare(language: language) { [weak self] in
                    guard self?.attempt == id else { return }
                    self?.phase = .installing
                }
                guard let self, self.attempt == id else { return }
                if self.phase == .installing {
                    self.reset(notice: String(localized: "语音模型已就绪，再长按说话。"))
                    return
                }
                try await capture.start { [weak self] event in self?.receive(event, for: id) }
            } catch {
                guard let self, self.attempt == id else { return }
                self.reset(notice: (error as? VoiceCaptureError)?.errorDescription
                           ?? String(localized: "暂时无法启动听写，请重试或继续打字。"))
            }
        }
    }

    func move(to action: Action) {
        guard (phase == .preparing || phase == .listening), target != action else { return }
        target = action
        if action == .cancel || action == .edit { targetEntry += 1 }
    }

    func end(_ action: Action) {
        guard let id = attempt, let capture, phase != .finishing else { return }
        if phase == .listening {
            target = action
            releaseRibbon()
        }
        if action == .cancel {
            reset(notice: String(localized: "已取消这次听写。"))
        } else if phase == .installing {
            releasedDuringInstallation = true
        } else if phase == .preparing {
            reset(notice: String(localized: "听写还在准备，请再长按。"))
        } else {
            target = action
            phase = .finishing
            finalization = Task { [weak self] in
                do {
                    let text = try await capture.finish()
                    self?.complete(id, text: text)
                } catch {
                    self?.complete(id, text: nil)
                }
            }
            finishTimeout = Task { [weak self] in
                try? await Task.sleep(for: .seconds(3))
                guard !Task.isCancelled else { return }
                self?.complete(id, text: nil)
            }
        }
    }

    func interrupt() {
        switch phase {
        case .idle: break
        case .finishing: target = .keep
        case .installing: reset(notice: nil)
        default: end(.keep)
        }
    }

    func clearNotice() { notice = nil }

    var canCancelInstallation: Bool { phase == .installing && releasedDuringInstallation }
    var allowsTyping: Bool { phase == .idle || phase == .installing }
    var isPresentingRecording: Bool { phase != .idle || ribbonReleasedAt != nil }
    var isVoiceInteractionActive: Bool {
        phase == .preparing || phase == .listening || phase == .finishing || ribbonReleasedAt != nil
    }

    private func releaseRibbon() {
        let time = Date()
        ribbonReleaseLevel = meter.level(at: time)
        ribbonReleasedAt = time
        ribbonRelease?.cancel()
        ribbonRelease = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled, self?.ribbonReleasedAt == time else { return }
            self?.ribbonReleasedAt = nil
        }
    }

    private func receive(_ event: VoiceCaptureEvent, for id: UUID) {
        guard attempt == id else { return }
        switch event {
        case .ready:
            if phase == .preparing {
                recordingBeganAt = Date()
                phase = .listening
            }
        case let .text(value):
            transcript = value
        case let .level(value):
            if phase == .listening { meter.update(value, at: Date()) }
        case .interrupted:
            interrupt()
        case .failed:
            if phase == .listening { releaseRibbon() }
            complete(id, text: nil)
        }
    }

    private func complete(_ id: UUID, text: String?) {
        guard attempt == id else { return }
        let final = text?.trimmingCharacters(in: .whitespacesAndNewlines)
        let partial = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        let confirmed = final.flatMap { $0.isEmpty ? nil : $0 }
        let value = confirmed ?? partial
        let action = final == nil || (preservesInterruptedTranscript && confirmed == nil) ? .keep : target
        let apply = self.apply
        if action == .keep && !preservesInterruptedTranscript {
            reset(notice: final == nil ? String(localized: "听写未完成，请再长按试试。") : nil)
            return
        }
        if value.isEmpty {
            reset(notice: final == nil
                  ? String(localized: "听写未完成，请重试或继续打字。")
                  : String(localized: "没有识别到语音，可以再长按试试。"))
            return
        }
        reset(notice: action == .keep ? String(localized: "已保留转写草稿。") : nil)
        apply?(value, action)
        if action == .edit { editRequest += 1 }
    }

    private func reset(notice: String?) {
        attempt = nil
        startup?.cancel()
        finalization?.cancel()
        finishTimeout?.cancel()
        startup = nil
        finalization = nil
        finishTimeout = nil
        capture?.cancel()
        capture = nil
        if Self.recordingOwner === self { Self.recordingOwner = nil }
        apply = nil
        if !preservesInterruptedTranscript { transcript = "" }
        meter = VoiceMeter()
        phase = .idle
        self.notice = notice
    }
}

struct VoiceMeter {
    private var start = 0.0
    private var target = 0.0
    private var updatedAt = Date.distantPast

    mutating func update(_ value: Double, at time: Date) {
        guard value.isFinite else { return }
        start = level(at: time)
        target = max(0, min(1, value))
        updatedAt = time
    }

    func level(at time: Date) -> Double {
        let elapsed = max(0, time.timeIntervalSince(updatedAt))
        let duration = target > start ? 0.07 : 0.13
        let progress = min(1, elapsed / duration)
        let blend = progress * (2 - progress)
        return start + (target - start) * blend
    }
}

struct VoiceHoldGeometry {
    let home: CGRect
    let cancel: CGRect
    let edit: CGRect
    let homeSlop: CGFloat

    func target(at location: CGPoint, homeAction: VoiceComposerState.Action,
                outsideAction: VoiceComposerState.Action) -> VoiceComposerState.Action {
        if cancel.insetBy(dx: -4, dy: -4).contains(location) { return .cancel }
        if edit.insetBy(dx: -4, dy: -4).contains(location) { return .edit }
        if home.insetBy(dx: -homeSlop, dy: -homeSlop).contains(location) { return homeAction }
        return outsideAction
    }
}

enum VoiceTranscriptHighlights {
    private static let pattern = try? NSRegularExpression(
        pattern: #"今天|今[早晚]|明[天早晚]|后天|(?:本|下)?(?:周|星期)[一二三四五六日天]|[0-9一二三四五六七八九十]+月[0-9一二三四五六七八九十]+[日号]|(?:凌晨|早上|中午|下午|晚上)?[0-9零一二三四五六七八九十两]+点(?:半|[0-9零一二三四五六七八九十]+分)?|\b\d{1,2}:\d{2}\b|\b(?:tomorrow|today|tonight|monday|tuesday|wednesday|thursday|friday|saturday|sunday|at (?:one|two|three|four|five|six|seven|eight|nine|ten|eleven|twelve|\d{1,2})(?:\s*[ap]\.?m\.?)?)\b"#,
        options: .caseInsensitive
    )

    static func ranges(in text: String) -> [Range<String.Index>] {
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return pattern?.matches(in: text, range: range).compactMap { Range($0.range, in: text) } ?? []
    }
}

struct VoiceTranscript {
    private struct Segment {
        let start: Double
        let end: Double
        let text: String
    }

    private var confirmed: [Segment] = []
    private var provisional: [Segment] = []

    var final: String { joined(confirmed) }
    var visible: String { joined(confirmed + provisional) }
    var hasProvisionalSpeech: Bool { !joined(provisional).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    mutating func update(_ text: String, start: Double, end: Double, isFinal: Bool) {
        guard start.isFinite, end.isFinite else { return }
        let overlaps: (Segment) -> Bool = { segment in
            segment.start == start || (segment.start < end && start < segment.end)
        }
        if isFinal {
            confirmed.removeAll(where: overlaps)
            confirmed.append(Segment(start: start, end: end, text: text))
        } else if confirmed.contains(where: overlaps) {
            return
        }
        provisional.removeAll(where: overlaps)
        if !isFinal { provisional.append(Segment(start: start, end: end, text: text)) }
    }

    private func joined(_ segments: [Segment]) -> String {
        segments.sorted { $0.start < $1.start }.map(\.text).joined()
    }
}
