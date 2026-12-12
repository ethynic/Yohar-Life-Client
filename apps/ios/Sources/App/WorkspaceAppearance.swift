import SwiftUI

enum WorkspaceTheme: String, CaseIterable, Identifiable {
    case purple, darkPurple, blue, green, pearlWhite, midnightBlack

    var id: Self { self }

    var title: LocalizedStringKey {
        switch self {
        case .blue: "深蓝"
        case .purple: "淡紫"
        case .darkPurple: "深紫"
        case .green: "松绿"
        case .pearlWhite: "珍珠白"
        case .midnightBlack: "暗夜黑"
        }
    }

    var preferredScheme: ColorScheme? {
        switch self {
        case .purple, .pearlWhite: .light
        case .darkPurple, .midnightBlack: .dark
        case .blue, .green: nil
        }
    }

    func palette(in scheme: ColorScheme) -> WorkspacePalette {
        switch (self, scheme) {
        case (.blue, .light):
            WorkspacePalette(theme: self, paper: 0xF8FBFF, surface: 0xFFFFFF, wash: 0xE3EEFC, bubble: 0xEDF3FB,
                             line: 0xD4E1F1, accent: 0x204B82, badgeStart: 0x3A72AB, badgeEnd: 0x1C426E)
        case (.blue, _):
            WorkspacePalette(theme: self, paper: 0x192331, surface: 0x222F40, wash: 0x273F5E, bubble: 0x26374D,
                             line: 0x3C526A, accent: 0xB7D7FF, badgeStart: 0x3A72AB, badgeEnd: 0x1C426E,
                             onAccent: 0x182B45)
        case (.purple, _):
            WorkspacePalette(theme: self, paper: 0xF8F5FC, surface: 0xFFFFFF, wash: 0xEEE6FA, bubble: 0xF2EDF9,
                             line: 0xE2D8EF, accent: 0x61458E, badgeStart: 0x8066B7, badgeEnd: 0x493478)
        case (.darkPurple, _):
            WorkspacePalette(theme: self, paper: 0x24222D, surface: 0x302B3E, wash: 0x3C3056, bubble: 0x352E48,
                             line: 0x514767, accent: 0xDAC8FF, badgeStart: 0x8066B7, badgeEnd: 0x493478,
                             onAccent: 0x2F2248)
        case (.green, .light):
            WorkspacePalette(theme: self, paper: 0xF8FBF5, surface: 0xFFFFFF, wash: 0xE0EDDF, bubble: 0xEDF4EB,
                             line: 0xD3E3D0, accent: 0x275740, badgeStart: 0x427F61, badgeEnd: 0x234C37)
        case (.green, _):
            WorkspacePalette(theme: self, paper: 0x1F2823, surface: 0x28352B, wash: 0x304638, bubble: 0x2C3B31,
                             line: 0x475D4C, accent: 0xB8DDBC, badgeStart: 0x427F61, badgeEnd: 0x234C37,
                             onAccent: 0x213629)
        case (.pearlWhite, _):
            WorkspacePalette(theme: self, paper: 0xFAF9F6, surface: 0xFFFFFF, wash: 0xECE9E1, bubble: 0xF0EEE8,
                             line: 0xD9D4C8, accent: 0x414653, badgeStart: 0x777987, badgeEnd: 0x454A56)
        case (.midnightBlack, _):
            WorkspacePalette(theme: self, paper: 0x101114, surface: 0x1B1D22, wash: 0x2C3037, bubble: 0x252932,
                             line: 0x42474F, accent: 0xD3DCEB, badgeStart: 0x536277, badgeEnd: 0x333B49,
                             onAccent: 0x212731)
        }
    }
}

struct WorkspacePalette {
    let theme: WorkspaceTheme
    let paper: Color
    let surface: Color
    let wash: Color
    let bubble: Color
    let line: Color
    let accent: Color
    let onAccent: Color
    let badge: LinearGradient

    var taskBackground: LinearGradient {
        LinearGradient(stops: [.init(color: wash, location: 0), .init(color: paper, location: 0.80)],
                       startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    fileprivate init(theme: WorkspaceTheme, paper: UInt32, surface: UInt32, wash: UInt32, bubble: UInt32,
                     line: UInt32, accent: UInt32, badgeStart: UInt32, badgeEnd: UInt32,
                     onAccent: UInt32 = 0xFFFFFF) {
        self.theme = theme
        self.paper = Color(rgb: paper)
        self.surface = Color(rgb: surface)
        self.wash = Color(rgb: wash)
        self.bubble = Color(rgb: bubble)
        self.line = Color(rgb: line)
        self.accent = Color(rgb: accent)
        self.onAccent = Color(rgb: onAccent)
        badge = LinearGradient(colors: [Color(rgb: badgeStart), Color(rgb: badgeEnd)],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
    }
}

struct WorkspaceThumbnail: View {
    struct Layout {
        enum Controls { case leading, trailing, bottom }

        let split: Bool
        let assistantOnLeadingSide: Bool
        let pane: WorkspacePane
        let scope: TaskScope
        let controls: Controls

        init(split: Bool, assistantOnLeadingSide: Bool, pane: WorkspacePane, scope: TaskScope, sideControls: Bool) {
            self.split = split
            self.assistantOnLeadingSide = assistantOnLeadingSide
            self.pane = pane
            self.scope = scope
            controls = sideControls ? .trailing : .bottom
        }

        var accessibilityDescription: LocalizedStringKey {
            if split { return "任务与助理双栏预览" }
            return pane == .tasks ? "任务单栏预览" : "助理单栏预览"
        }
    }

    let layout: Layout
    let palette: WorkspacePalette

    private let controlWidth: CGFloat = 17

    private var size: CGSize {
        CGSize(width: layout.split ? 210 : (layout.controls == .bottom ? 84 : 106), height: 148)
    }

    var body: some View {
        GeometryReader { geometry in
            let scale = min(geometry.size.width / size.width, geometry.size.height / size.height)
            screen
                .frame(width: size.width, height: size.height)
                .clipShape(.rect(cornerRadius: 11))
                .overlay {
                    RoundedRectangle(cornerRadius: 11).strokeBorder(palette.line)
                }
                .scaleEffect(scale)
                .position(x: geometry.size.width / 2, y: geometry.size.height / 2)
        }
        .aspectRatio(size.width / size.height, contentMode: .fit)
    }

    private var screen: some View {
        let halfWidth = (size.width - 1) / 2
        return ZStack(alignment: .bottom) {
            HStack(spacing: 0) {
                if layout.controls == .leading { sideControls }
                if layout.split {
                    pane(layout.assistantOnLeadingSide ? .assistant : .tasks)
                        .frame(width: halfWidth - (layout.controls == .leading ? controlWidth : 0))
                    Rectangle().fill(palette.line).frame(width: 1)
                    pane(layout.assistantOnLeadingSide ? .tasks : .assistant)
                        .frame(width: halfWidth - (layout.controls == .trailing ? controlWidth : 0))
                } else {
                    pane(layout.pane)
                }
                if layout.controls == .trailing { sideControls }
            }
            if layout.controls == .bottom {
                HStack(spacing: 8) { controls }
                    .padding(.horizontal, 8)
                    .frame(height: 16)
                    .background(palette.surface.opacity(0.82), in: Capsule())
                    .overlay { Capsule().strokeBorder(palette.line.opacity(0.75), lineWidth: 0.5) }
                    .padding(.bottom, 5)
            }
        }
    }

    @ViewBuilder
    private func pane(_ pane: WorkspacePane) -> some View {
        switch pane {
        case .tasks: taskPreview
        case .assistant: assistantPreview
        }
    }

    private var taskPreview: some View {
        VStack(alignment: .leading, spacing: 6) {
            if layout.split {
                HStack(spacing: 1) {
                    Capsule().fill(palette.surface)
                    Capsule().fill(.clear)
                }
                .padding(1)
                .frame(height: 10)
                .background(palette.line, in: Capsule())
            }
            HStack {
                Text(layout.scope == .all ? "清单" : "23日")
                    .font(.system(size: 13, weight: .bold))
                Spacer(minLength: 0)
                if layout.scope == .today { control("cloud.sun") }
            }
            .foregroundStyle(palette.accent)
            ForEach(0..<3) { index in
                HStack(spacing: 5) {
                    Image(systemName: index == 2 ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 8, weight: .medium))
                        .foregroundStyle(palette.accent)
                    line(width: index == 1 ? 18 : 28)
                }
                .padding(.horizontal, 5)
                .frame(maxWidth: .infinity, minHeight: 16, alignment: .leading)
                .background(palette.surface, in: .rect(cornerRadius: 4))
            }
            Spacer(minLength: 0)
        }
        .padding(7)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(palette.taskBackground)
    }

    private var assistantPreview: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 4) {
                Image(systemName: "sparkles")
                    .font(.system(size: 9))
                    .foregroundStyle(.white)
                    .frame(width: 16, height: 16)
                    .background(palette.badge, in: .rect(cornerRadius: 4))
                Text("助理")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(palette.accent)
            }
            Rectangle().fill(palette.line).frame(height: 1)
            message(width: 26, fill: palette.wash, alignment: .trailing)
            message(width: 37, fill: palette.bubble, alignment: .leading)
            message(width: 20, fill: palette.wash, alignment: .trailing)
            Spacer(minLength: 0)
            HStack(spacing: 4) {
                line(width: 21)
                Spacer(minLength: 0)
                Image(systemName: "arrow.up.circle.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(palette.accent)
            }
            .padding(4)
            .background(palette.surface, in: .rect(cornerRadius: 4))
        }
        .padding(7)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(palette.paper)
    }

    private var sideControls: some View {
        VStack(spacing: 8) {
            Image(systemName: "wifi")
                .font(.system(size: 7, weight: .semibold))
            Spacer(minLength: 0)
            controls
        }
        .padding(.vertical, 8)
        .frame(width: controlWidth, alignment: .center)
        .background(palette.surface)
    }

    @ViewBuilder
    private var controls: some View {
        if layout.split {
            control("arrow.left.arrow.right")
            control("star")
            control("bolt")
        } else {
            control(layout.pane == .tasks && layout.scope == .today ? "sun.max.fill" : "sun.max")
            control("list.bullet")
            control(layout.pane == .assistant ? "bubble.left.fill" : "bubble.left")
        }
        control("gearshape")
    }

    private func control(_ icon: String) -> some View {
        Image(systemName: icon)
            .font(.system(size: 8, weight: .semibold))
            .foregroundStyle(palette.accent)
    }

    private func message(width: CGFloat, fill: Color, alignment: Alignment) -> some View {
        line(width: width)
            .padding(5)
            .background(fill, in: .rect(cornerRadius: 6))
            .frame(maxWidth: .infinity, alignment: alignment)
    }

    private func line(width: CGFloat) -> some View {
        Capsule().fill(palette.accent.opacity(0.45)).frame(width: width, height: 2)
    }
}

private extension Color {
    init(rgb: UInt32) {
        self.init(red: Double((rgb >> 16) & 0xFF) / 255,
                  green: Double((rgb >> 8) & 0xFF) / 255,
                  blue: Double(rgb & 0xFF) / 255)
    }
}
