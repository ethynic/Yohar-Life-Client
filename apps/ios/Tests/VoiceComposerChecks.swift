import Foundation

@MainActor
private final class TestCapture: VoiceCapture {
    var events: ((VoiceCaptureEvent) -> Void)?
    var permitPreparation: CheckedContinuation<Void, Never>?
    var finalResult: CheckedContinuation<String, Error>?
    var waitsForAssets = false
    var cancels = 0
    var language: SpeechInputLanguage?

    func prepare(language: SpeechInputLanguage, installing: () -> Void) async throws {
        self.language = language
        if waitsForAssets {
            installing()
            await withCheckedContinuation { permitPreparation = $0 }
        }
    }

    func start(events: @escaping @MainActor (VoiceCaptureEvent) -> Void) async throws {
        self.events = events
        events(.ready)
    }

    func finish() async throws -> String {
        try await withCheckedThrowingContinuation { finalResult = $0 }
    }

    func cancel() { cancels += 1 }
}

@main
struct VoiceComposerChecks {
    @MainActor
    static func main() async {
        checkLanguage()
        checkTranscript()
        checkHighlights()
        checkMeter()
        checkTargets()
        await checkRecordingOwnershipAndRelease()
        var capture = TestCapture()
        let voice = VoiceComposerState(makeCapture: { capture })
        var results: [(String, VoiceComposerState.Action)] = []

        func begin(draft: Bool = false, accessible: Bool = false) {
            voice.begin(language: .mandarin, hasDraft: draft, accessible: accessible) { results.append(($0, $1)) }
        }
        begin()
        await wait { voice.phase == .listening }
        precondition(capture.language == .mandarin && voice.homeAction == .send)
        capture.events?(.text("明天"))
        voice.move(to: .cancel)
        voice.end(.cancel)
        capture.events?(.text("晚到的结果"))
        precondition(voice.phase == .idle && results.isEmpty && capture.cancels == 1)

        capture = TestCapture()
        begin()
        await wait { voice.phase == .listening }
        capture.events?(.text("旧片段"))
        voice.end(.send)
        await wait { capture.finalResult != nil }
        precondition(results.isEmpty)
        capture.finalResult!.resume(returning: "明天回电话")
        await wait { voice.phase == .idle }
        capture.events?(.failed)
        precondition(results.count == 1 && results[0].0 == "明天回电话" && results[0].1 == .send)

        capture = TestCapture()
        begin(draft: true)
        await wait { voice.phase == .listening }
        precondition(voice.homeAction == .append)
        voice.end(.append)
        await wait { capture.finalResult != nil }
        voice.interrupt()
        capture.finalResult!.resume(returning: "新的话")
        await wait { voice.phase == .idle }
        precondition(results.last?.1 == .keep && voice.editRequest == 0)

        capture = TestCapture()
        begin(accessible: true)
        await wait { voice.phase == .listening }
        precondition(voice.homeAction == .edit)
        voice.end(.edit)
        await wait { capture.finalResult != nil }
        capture.finalResult!.resume(returning: "编辑这段")
        await wait { voice.editRequest == 1 }
        precondition(results.last?.1 == .edit)

        capture = TestCapture()
        begin()
        await wait { voice.phase == .listening }
        capture.events?(.text("保留临时转写"))
        voice.end(.send)
        await wait { capture.finalResult != nil }
        capture.finalResult!.resume(throwing: VoiceCaptureError.microphoneUnavailable)
        await wait { voice.phase == .idle }
        precondition(results.last?.0 == "保留临时转写" && results.last?.1 == .keep)

        capture = TestCapture()
        capture.waitsForAssets = true
        begin()
        await wait { capture.permitPreparation != nil }
        voice.end(.send)
        precondition(voice.phase == .installing && voice.canCancelInstallation && voice.allowsTyping)
        capture.permitPreparation!.resume()
        await wait { voice.phase == .idle }
        precondition(capture.events == nil && results.count == 4)
        capture = TestCapture()
        let taskVoice = VoiceComposerState(makeCapture: { capture }, preservesInterruptedTranscript: false)
        taskVoice.begin(language: .mandarin, hasDraft: false) { results.append(($0, $1)) }
        await wait { taskVoice.phase == .listening }
        capture.events?(.text("只在录音中出现的片段"))
        taskVoice.end(.send)
        await wait { capture.finalResult != nil }
        capture.finalResult!.resume(throwing: VoiceCaptureError.microphoneUnavailable)
        await wait { taskVoice.phase == .idle }
        precondition(results.count == 4 && taskVoice.transcript.isEmpty && taskVoice.notice != nil)
        capture = TestCapture()
        taskVoice.begin(language: .mandarin, hasDraft: false) { results.append(($0, $1)) }
        await wait { taskVoice.phase == .listening }
        capture.events?(.text("明天回电话"))
        taskVoice.end(.send)
        await wait { capture.finalResult != nil }
        capture.finalResult!.resume(returning: "")
        await wait { taskVoice.phase == .idle }
        precondition(results.last?.0 == "明天回电话" && results.last?.1 == .send && taskVoice.transcript.isEmpty)
        capture = TestCapture()
        begin(draft: true)
        await wait { voice.phase == .listening }
        capture.events?(.text("尚待核对的转写"))
        voice.end(.append)
        await wait { capture.finalResult != nil }
        capture.finalResult!.resume(returning: "  ")
        await wait { voice.phase == .idle }
        precondition(results.last?.0 == "尚待核对的转写" && results.last?.1 == .keep)
        print("通过：录音独占、声压收敛、手势落点、转写时间高亮、松手单次发送、取消、编辑、打断保稿")
    }

    private static func checkLanguage() {
        precondition(SpeechLanguagePreference.system.resolvedLanguage(preferred: ["es-MX", "zh-Hant"]) == .mandarin)
        precondition(SpeechLanguagePreference.system.resolvedLanguage(preferred: ["en-GB"]) == .englishUS)
        precondition(SpeechLanguagePreference.englishUS.resolvedLanguage(preferred: ["zh-CN"]) == .englishUS)
    }

    private static func checkTranscript() {
        var text = VoiceTranscript()
        text.update("星期", start: 0, end: 0.8, isFinal: false)
        text.update("星期五", start: 0, end: 1.0, isFinal: false)
        precondition(text.visible == "星期五" && text.hasProvisionalSpeech)
        text.update("周五", start: 0, end: 1.0, isFinal: true)
        text.update("抢门票", start: 1.0, end: 2.0, isFinal: true)
        text.update("错字", start: 0, end: 1.0, isFinal: false)
        precondition(text.final == "周五抢门票" && text.visible == text.final && !text.hasProvisionalSpeech)
    }

    private static func checkHighlights() {
        let source = "🎙️明天下午三点、星期五、5月12日、09:30。Call tomorrow at three, then Friday."
        let terms = VoiceTranscriptHighlights.ranges(in: source).map { String(source[$0]) }
        precondition(terms == ["明天", "下午三点", "星期五", "5月12日", "09:30", "tomorrow", "at three", "Friday"])
        precondition(VoiceTranscriptHighlights.ranges(in: "update today's inventory elsewhere").count == 1)
        precondition(VoiceTranscriptHighlights.ranges(in: "notoday").isEmpty)
    }

    private static func checkMeter() {
        let start = Date(timeIntervalSince1970: 0)
        var meter = VoiceMeter()
        meter.update(3, at: start)
        precondition(meter.level(at: start) == 0)
        precondition((0..<1).contains(meter.level(at: start.addingTimeInterval(0.035))))
        let silence = start.addingTimeInterval(0.1)
        precondition(meter.level(at: silence) == 1)
        meter.update(-9, at: silence)
        precondition((0..<1).contains(meter.level(at: silence.addingTimeInterval(0.075))))
        precondition(meter.level(at: silence.addingTimeInterval(0.14)) == 0)
        meter.update(.nan, at: silence)
        precondition(meter.level(at: silence.addingTimeInterval(1)) == 0)
    }

    private static func checkTargets() {
        let geometry = VoiceHoldGeometry(home: CGRect(x: 0, y: 220, width: 320, height: 48),
                                        cancel: CGRect(x: 10, y: 54, width: 44, height: 56),
                                        edit: CGRect(x: 266, y: 54, width: 44, height: 56), homeSlop: 16)
        func hit(_ x: CGFloat, _ y: CGFloat) -> VoiceComposerState.Action {
            geometry.target(at: CGPoint(x: x, y: y), homeAction: .append, outsideAction: .keep)
        }
        precondition(hit(20, 70) == .cancel && hit(270, 70) == .edit)
        precondition(hit(160, 203) == .keep && hit(160, 205) == .append)
        precondition(hit(270, 70) == .edit && hit(160, 250) == .append)
        let noEdit = VoiceHoldGeometry(home: geometry.home, cancel: geometry.cancel, edit: .null, homeSlop: 28)
        precondition(noEdit.target(at: CGPoint(x: 270, y: 70), homeAction: .send, outsideAction: .cancel) == .cancel)
    }

    @MainActor
    private static func checkRecordingOwnershipAndRelease() async {
        var firstCapture = TestCapture()
        let secondCapture = TestCapture()
        let first = VoiceComposerState(makeCapture: { firstCapture })
        let second = VoiceComposerState(makeCapture: { secondCapture }, preservesInterruptedTranscript: false)
        var creationCount = 0
        func beginFirst() {
            first.begin(language: .mandarin, hasDraft: false) { _, _ in }
        }
        func beginSecond() {
            second.begin(language: .englishUS, hasDraft: false) { _, _ in creationCount += 1 }
        }

        firstCapture.waitsForAssets = true
        beginFirst()
        beginSecond()
        precondition(first.phase == .preparing && second.phase == .idle && second.notice != nil)
        await wait { firstCapture.permitPreparation != nil }
        beginSecond()
        precondition(second.phase == .idle && secondCapture.events == nil)
        first.interrupt()
        precondition(first.phase == .idle && firstCapture.cancels == 1)
        firstCapture.permitPreparation!.resume()
        beginSecond()
        await wait { second.phase == .listening }
        firstCapture = TestCapture()
        beginFirst()
        precondition(first.phase == .idle && firstCapture.events == nil)
        secondCapture.events?(.level(0.85))
        try? await Task.sleep(for: .milliseconds(80))
        second.move(to: .cancel)
        second.move(to: .cancel)
        second.move(to: .edit)
        second.move(to: .send)
        precondition(second.targetEntry == 2 && second.target == .send)
        second.end(.send)
        await wait { secondCapture.finalResult != nil }
        precondition(second.ribbonReleasedAt != nil && second.ribbonReleaseLevel > 0.7)
        beginFirst()
        precondition(first.phase == .idle && firstCapture.events == nil)
        second.interrupt()
        secondCapture.finalResult!.resume(returning: "Tomorrow at 09:30")
        await wait { second.phase == .idle }
        precondition(creationCount == 0 && second.isVoiceInteractionActive)
        await wait { !second.isPresentingRecording }
        beginFirst()
        await wait { first.phase == .listening }
        first.end(.cancel)
        precondition(first.phase == .idle && first.isVoiceInteractionActive)
        // A fast new press owns the new attempt, even while the discarded ribbon was collapsing.
        beginFirst()
        await wait { first.phase == .listening }
        precondition(first.ribbonReleasedAt == nil)
        first.end(.cancel)
    }

    @MainActor
    private static func wait(for condition: () -> Bool) async {
        for _ in 0..<250 {
            if condition() { return }
            try? await Task.sleep(for: .milliseconds(4))
        }
        preconditionFailure("语音状态在预期时间内未变化")
    }
}
