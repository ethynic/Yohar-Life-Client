import SwiftUI

extension SpeechInput.Language {
    var label: LocalizedStringKey {
        switch self {
        case .mandarin: "普通话"
        case .englishUS: "English (US)"
        }
    }
}

struct SpeechRecordingPanel: View {
    let speech: SpeechInput
    let language: SpeechInput.Language
    let accent: Color
    var createsTask = false

    @Environment(\.desktopPalette) private var desktopPalette
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(createsTask ? "语音新建任务" : "语音输入")
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Text(language.label)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            VStack(spacing: 8) {
                Text(status)
                    .font(.title3.weight(.semibold))
                    .accessibilityIdentifier("desktopSpeechStatus")
                DesktopVoiceWave(palette: desktopPalette ?? AppTheme.blue.palette(in: colorScheme),
                                 active: speech.phase == .recording) { _ in speech.level }
                    .frame(height: 64)
                Text(verbatim: speech.transcript)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .frame(height: 34)
                    .accessibilityHidden(speech.transcript.isEmpty)
            }
            .frame(maxWidth: .infinity)
            .accessibilityHidden(speech.phase == .idle)

            HStack {
                Spacer()
                Button("取消", action: speech.cancel)
                    .keyboardShortcut(.cancelAction)
                Button(action: speech.finish) {
                    Label(createsTask ? "停止并创建" : "停止录音", systemImage: "stop.circle.fill")
                }
                .buttonStyle(.borderedProminent)
                .tint(accent)
                .disabled(speech.phase != .recording)
                .accessibilityIdentifier("desktopSpeechStop")
            }
        }
        .padding(22)
        .frame(width: 410)
    }

    private var status: LocalizedStringKey {
        switch speech.phase {
        case .idle, .requesting: "正在准备录音…"
        case .recording: "现在可以说话"
        case .finishing: "正在转写…"
        }
    }
}

struct DesktopVoiceWave: View {
    let palette: AppPalette
    let active: Bool
    let level: (Date) -> Double

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        let animates = active && scenePhase == .active && !reduceMotion
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !animates)) { context in
            Canvas { graphics, size in
                let tick = animates ? context.date.timeIntervalSinceReferenceDate
                    .truncatingRemainder(dividingBy: 2 * .pi / 6) * 6 : 0
                let intensity = reduceMotion ? 0.18 : animates ? level(context.date) : 0.06
                let colors: [Color] = [
                    palette.voiceStart.opacity(0.06), palette.voiceStart,
                    palette.voiceEnd, palette.voiceEnd.opacity(0.06)
                ]
                let start = CGPoint(x: 0, y: size.height / 2)
                let end = CGPoint(x: size.width, y: size.height / 2)
                for layer in 0..<3 {
                    let path = wave(size: size, tick: tick, intensity: intensity, layer: Double(layer))
                    graphics.stroke(path, with: .linearGradient(Gradient(colors: colors.map {
                        $0.opacity(layer == 0 ? 1 : 0.42)
                    }), startPoint: start, endPoint: end), lineWidth: layer == 0 ? 2.2 : 1.25)
                }
            }
        }
        .background(palette.wash.opacity(0.36), in: .rect(cornerRadius: 10))
        .accessibilityHidden(true)
    }

    private func wave(size: CGSize, tick: Double, intensity: Double, layer: Double) -> Path {
        let amplitude = size.height * (0.025 + 0.34 * min(1, max(0, intensity)))
        return Path { path in
            for step in 0...84 {
                let progress = Double(step) / 84
                let envelope = pow(sin(progress * .pi), 2)
                let angle = progress * .pi * 8 - tick + layer * 0.8
                let offset = sin(angle) * envelope * amplitude * (1 - layer * 0.18)
                let point = CGPoint(x: size.width * progress, y: size.height / 2 + offset)
                if step == 0 { path.move(to: point) }
                else { path.addLine(to: point) }
            }
        }
    }
}
