import Accelerate
import AVFoundation
import Observation
import os
@preconcurrency import Speech

@Observable
@MainActor
final class SpeechInput {
    enum Phase {
        case idle, requesting, recording, finishing
    }

    typealias Language = SpeechInputLanguage

    private(set) var phase: Phase = .idle
    private(set) var transcript = ""
    private(set) var level = 0.0
    private(set) var finalTranscript: String?
    private(set) var finalTranscriptWasStopped = false
    private(set) var notice: String?

    private var sessionID: UUID?
    private var recognizer: SFSpeechRecognizer?
    private var engine: AVAudioEngine?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var recognition: SFSpeechRecognitionTask?
    private var timeout: Task<Void, Never>?

    func start(language: Language = .mandarin) {
        guard phase == .idle else { return }
        let id = UUID()
        sessionID = id
        notice = nil
        finalTranscript = nil
        finalTranscriptWasStopped = false
        phase = .requesting

        Task {
            let microphoneAllowed = await AVCaptureDevice.requestAccess(for: .audio)
            guard sessionID == id else { return }
            guard microphoneAllowed else {
                fail(String(localized: "麦克风权限未开启，可以继续打字。"))
                return
            }
            let authorization = await withCheckedContinuation { continuation in
                SFSpeechRecognizer.requestAuthorization { @Sendable status in
                    continuation.resume(returning: status)
                }
            }
            guard sessionID == id else { return }
            guard authorization == .authorized else {
                fail(String(localized: "语音识别权限未开启，可以继续打字。"))
                return
            }
            beginRecording(id: id, language: language)
        }
    }

    func finish() {
        guard phase == .recording, let sessionID else { return }
        phase = .finishing
        stopAudio()
        request?.endAudio()
        watchForTimeout(in: .finishing, sessionID: sessionID,
                        message: String(localized: "语音识别暂时没有回应，可以继续打字。"))
    }

    func cancel() {
        notice = nil
        finalTranscript = nil
        finalTranscriptWasStopped = false
        clearSession()
    }

    private func beginRecording(id: UUID, language: Language) {
        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: language.rawValue)),
              recognizer.isAvailable
        else {
            fail(String(localized: "所选语言的语音识别暂不可用，可以继续打字。"))
            return
        }

        let engine = AVAudioEngine()
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.channelCount > 0, format.sampleRate > 0 else {
            fail(String(localized: "没有可用的麦克风，可以继续打字。"))
            return
        }

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.requiresOnDeviceRecognition = recognizer.supportsOnDeviceRecognition
        let meter = OSAllocatedUnfairLock(initialState: (first: true, nextUpdate: UInt64(0)))
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { @Sendable [weak self] buffer, _ in
            guard buffer.frameLength > 0 else { return }
            let now = DispatchTime.now().uptimeNanoseconds
            let sample = meter.withLockIfAvailable { state -> (first: Bool, measured: Bool) in
                let first = state.first
                state.first = false
                let measured = now >= state.nextUpdate
                if measured { state.nextUpdate = now + 33_000_000 }
                return (first, measured)
            }
            if let sample, sample.first || sample.measured {
                var rms: Float = 0
                if sample.measured, let channel = buffer.floatChannelData?.pointee {
                    vDSP_rmsqv(channel, vDSP_Stride(buffer.stride), &rms, vDSP_Length(buffer.frameLength))
                }
                let measured = SpeechLevel.normalized(rms: rms)
                Task { @MainActor in
                    guard let self, self.sessionID == id else { return }
                    if sample.first { self.receivedFirstBuffer(sessionID: id) }
                    if self.phase == .recording {
                        self.level = SpeechLevel.smooth(previous: self.level, measured: measured)
                    }
                }
            }
            request.append(buffer)
        }
        self.engine = engine
        self.request = request
        self.recognizer = recognizer
        recognition = recognizer.recognitionTask(with: request) { @Sendable [weak self] result, error in
            let text = result?.bestTranscription.formattedString
            let isFinal = result?.isFinal == true
            let failed = error != nil
            Task { @MainActor in
                self?.receive(text: text, isFinal: isFinal, failed: failed, sessionID: id)
            }
        }
        do {
            engine.prepare()
            try engine.start()
            watchForTimeout(in: .requesting, sessionID: id,
                            message: String(localized: "麦克风未收到音频，可以重试或继续打字。"))
        } catch {
            fail(String(localized: "无法启动麦克风，可以继续打字。"))
        }
    }

    private func receivedFirstBuffer(sessionID: UUID) {
        guard self.sessionID == sessionID, phase == .requesting, engine?.isRunning == true else { return }
        timeout?.cancel()
        timeout = nil
        phase = .recording
    }

    private func watchForTimeout(in phase: Phase, sessionID: UUID, message: String) {
        timeout?.cancel()
        timeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(6))
            guard !Task.isCancelled, let self, self.sessionID == sessionID, self.phase == phase else { return }
            self.fail(message)
        }
    }

    private func receive(text: String?, isFinal: Bool, failed: Bool, sessionID: UUID) {
        guard self.sessionID == sessionID else { return }
        if let text { transcript = text }
        if isFinal {
            let result = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
            if result.isEmpty {
                fail(String(localized: "这次没有听清，可以重试或继续打字。"))
            } else {
                finalTranscriptWasStopped = phase == .finishing
                clearSession()
                finalTranscript = result
            }
        } else if failed {
            fail(String(localized: "语音识别失败，可以继续打字。"))
        }
    }

    private func stopAudio() {
        guard let engine else { return }
        engine.stop()
        engine.inputNode.removeTap(onBus: 0)
        self.engine = nil
    }

    private func fail(_ message: String) {
        clearSession()
        notice = message
    }

    private func clearSession() {
        sessionID = nil
        timeout?.cancel()
        timeout = nil
        stopAudio()
        recognition?.cancel()
        recognition = nil
        recognizer = nil
        request = nil
        transcript = ""
        level = 0
        phase = .idle
    }
}
