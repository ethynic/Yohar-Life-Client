import Accelerate
@preconcurrency import AVFoundation
import CoreMedia
import os
import Speech

@MainActor
final class AppleVoiceCapture: VoiceCapture {
    @MainActor private enum Recognizer {
        case transcription(SpeechTranscriber)
        case dictation(DictationTranscriber)

        var module: any SpeechModule {
            switch self {
            case let .transcription(module): module
            case let .dictation(module): module
            }
        }

        func collect(events: @escaping @MainActor (VoiceCaptureEvent) -> Void) async throws -> String {
            switch self {
            case let .transcription(module):
                try await collect(module.results, text: { $0.text }, events: events)
            case let .dictation(module):
                try await collect(module.results, text: { $0.text }, events: events)
            }
        }

        private func collect<Results: AsyncSequence>(
            _ results: Results, text: (Results.Element) -> AttributedString,
            events: @escaping @MainActor (VoiceCaptureEvent) -> Void
        ) async throws -> String where Results.Element: SpeechModuleResult {
            var transcript = VoiceTranscript()
            for try await result in results {
                try Task.checkCancellation()
                transcript.update(
                    String(text(result).characters),
                    start: result.range.start.seconds, end: result.range.end.seconds,
                    isFinal: result.isFinal
                )
                events(.text(transcript.visible))
            }
            guard !transcript.hasProvisionalSpeech else {
                throw CancellationError()
            }
            return transcript.final
        }
    }

    private var recognizer: Recognizer?
    private var analyzer: SpeechAnalyzer?
    private var engine: AVAudioEngine?
    private var source: AsyncStream<AnalyzerInput>.Continuation?
    private var resultsTask: Task<String, Error>?
    private var audioInterruption: (any NSObjectProtocol)?
    private var ownsAudioSession = false

    func prepare(language: SpeechInputLanguage, installing: () -> Void) async throws {
        let permission = AVAudioApplication.shared.recordPermission
        if permission == .undetermined {
            let allowed = await AVAudioApplication.requestRecordPermission()
            throw allowed ? VoiceCaptureError.permissionGranted : VoiceCaptureError.permissionDenied
        }
        guard permission == .granted else { throw VoiceCaptureError.permissionDenied }
        try Task.checkCancellation()

        let locale = Locale(identifier: language.rawValue)
        var candidates: [Recognizer] = []
        if SpeechTranscriber.isAvailable,
           let supported = await SpeechTranscriber.supportedLocale(equivalentTo: locale) {
            candidates.append(.transcription(SpeechTranscriber(locale: supported, preset: .progressiveTranscription)))
        }
        if let supported = await DictationTranscriber.supportedLocale(equivalentTo: locale) {
            candidates.append(.dictation(DictationTranscriber(locale: supported, preset: .progressiveShortDictation)))
        }

        var downloadable: [Recognizer] = []
        for candidate in candidates {
            let status = await AssetInventory.status(forModules: [candidate.module])
            try Task.checkCancellation()
            if status == .installed {
                recognizer = candidate
                return
            }
            if status == .supported || status == .downloading { downloadable.append(candidate) }
        }
        guard !downloadable.isEmpty else { throw VoiceCaptureError.unsupportedLanguage }
        installing()
        for candidate in downloadable {
            let modules = [candidate.module]
            do {
                if let request = try await AssetInventory.assetInstallationRequest(supporting: modules) {
                    try await request.downloadAndInstall()
                }
                if await AssetInventory.status(forModules: modules) == .installed {
                    try Task.checkCancellation()
                    recognizer = candidate
                    return
                }
            } catch {
                try Task.checkCancellation()
            }
        }
        throw VoiceCaptureError.modelUnavailable
    }

    func start(events: @escaping @MainActor (VoiceCaptureEvent) -> Void) async throws {
        guard let recognizer else { throw VoiceCaptureError.unsupportedLanguage }
        let modules = [recognizer.module]
        let analyzer = SpeechAnalyzer(modules: modules, options: .init(priority: .userInitiated, modelRetention: .lingering))
        self.analyzer = analyzer
        guard let outputFormat = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: modules) else {
            throw VoiceCaptureError.modelUnavailable
        }
        try await analyzer.prepareToAnalyze(in: outputFormat)
        try Task.checkCancellation()

        let (input, continuation) = AsyncStream.makeStream(of: AnalyzerInput.self, bufferingPolicy: .bufferingOldest(128))
        source = continuation
        resultsTask = Task {
            do {
                return try await recognizer.collect(events: events)
            } catch {
                if !Task.isCancelled { events(.failed) }
                throw error
            }
        }
        try await analyzer.start(inputSequence: input)
        try Task.checkCancellation()

        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.record, mode: .default, options: [.allowBluetoothHFP])
        try session.setActive(true)
        ownsAudioSession = true
        audioInterruption = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification, object: session, queue: .main
        ) { note in
            guard let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  raw == AVAudioSession.InterruptionType.began.rawValue else { return }
            Task { @MainActor in events(.interrupted) }
        }

        let engine = AVAudioEngine()
        let inputNode = engine.inputNode
        let sourceFormat = inputNode.outputFormat(forBus: 0)
        guard sourceFormat.channelCount > 0, sourceFormat.sampleRate > 0,
              let feeder = PCMFeeder(from: sourceFormat, to: outputFormat, stream: continuation)
        else { throw VoiceCaptureError.microphoneUnavailable }
        let tap = feeder.makeTap(events: events)
        if #available(iOS 27.0, *) {
            do {
                try inputNode.installAudioTap(onBus: 0, bufferSize: 1024, format: sourceFormat) { buffer, time in
                    tap(AVAudioPCMBuffer(copying: buffer), time)
                }
            } catch {
                throw VoiceCaptureError.microphoneUnavailable
            }
        } else {
            inputNode.installTap(onBus: 0, bufferSize: 1024, format: nil, block: tap)
        }
        self.engine = engine
        engine.prepare()
        try engine.start()
    }

    func finish() async throws -> String {
        stopMicrophone()
        guard let analyzer, let resultsTask else { return "" }
        try await analyzer.finalizeAndFinishThroughEndOfInput()
        return try await resultsTask.value
    }

    func cancel() {
        stopMicrophone()
        resultsTask?.cancel()
        resultsTask = nil
        if let analyzer {
            Task { await analyzer.cancelAndFinishNow() }
        }
        analyzer = nil
    }

    private func stopMicrophone() {
        if let engine {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
            self.engine = nil
        }
        source?.finish()
        source = nil
        if let audioInterruption {
            NotificationCenter.default.removeObserver(audioInterruption)
            self.audioInterruption = nil
        }
        if ownsAudioSession {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            ownsAudioSession = false
        }
    }
}

// The microphone callback owns the converter. The lock rejects concurrent callbacks
// during an audio route change. Only owned output buffers cross into the async stream.
private final class PCMFeeder: @unchecked Sendable {
    private enum Update: Sendable {
        case level(Double, first: Bool)
        case failure
    }

    private struct Meter {
        var frames = 0
        var started = false
        var failed = false
    }

    private let meter = OSAllocatedUnfairLock(initialState: Meter())
    private let converter: AVAudioConverter
    private let output: AVAudioFormat
    private let stream: AsyncStream<AnalyzerInput>.Continuation

    init?(from input: AVAudioFormat, to output: AVAudioFormat, stream: AsyncStream<AnalyzerInput>.Continuation) {
        guard let converter = AVAudioConverter(from: input, to: output) else { return nil }
        self.converter = converter
        self.output = output
        self.stream = stream
    }

    // AVAudioEngine invokes the tap on its own queue. Transfer only meter updates to the UI.
    func makeTap(events: @escaping @MainActor (VoiceCaptureEvent) -> Void)
        -> @Sendable (AVAudioPCMBuffer, AVAudioTime) -> Void {
        { buffer, _ in
            guard let update = self.process(buffer) else { return }
            Task { @MainActor in
                switch update {
                case let .level(value, first):
                    if first { events(.ready) }
                    events(.level(value))
                case .failure:
                    events(.failed)
                }
            }
        }
    }

    private func process(_ buffer: AVAudioPCMBuffer) -> Update? {
        meter.withLockIfAvailable { state -> Update? in
            guard !state.failed, buffer.frameLength > 0 else { return nil }
            let ratio = output.sampleRate / buffer.format.sampleRate
            let capacity = AVAudioFrameCount(ceil(Double(buffer.frameLength) * ratio)) + 16
            guard let converted = AVAudioPCMBuffer(pcmFormat: output, frameCapacity: capacity) else {
                state.failed = true
                return .failure
            }
            let input = SinglePCMBuffer(buffer)
            var error: NSError?
            let status = converter.convert(to: converted, error: &error) { _, status in input.next(status) }
            if status == .error {
                state.failed = true
                return .failure
            }
            if converted.frameLength > 0, case .dropped = stream.yield(AnalyzerInput(buffer: converted)) {
                state.failed = true
                return .failure
            }
            state.frames += Int(buffer.frameLength)
            let first = !state.started
            guard first || Double(state.frames) >= buffer.format.sampleRate * 0.075 else { return nil }
            state.started = true
            state.frames = 0
            var rms: Float = 0
            if let channel = buffer.floatChannelData?.pointee {
                vDSP_rmsqv(channel, 1, &rms, vDSP_Length(buffer.frameLength))
            }
            return .level(Double(min(1, max(0, (20 * log10(max(rms, 0.00001)) + 54) / 54))), first: first)
        } ?? nil
    }
}

// AVAudioConverter consumes the input block synchronously, within its audio callback.
private final class SinglePCMBuffer: @unchecked Sendable {
    private var buffer: AVAudioPCMBuffer?

    init(_ buffer: AVAudioPCMBuffer) { self.buffer = buffer }

    func next(_ status: UnsafeMutablePointer<AVAudioConverterInputStatus>) -> AVAudioBuffer? {
        let result = buffer
        buffer = nil
        status.pointee = result == nil ? .noDataNow : .haveData
        return result
    }
}
