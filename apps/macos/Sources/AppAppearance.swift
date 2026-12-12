import SwiftUI

enum AppTheme: String, CaseIterable, Identifiable {
    case lightPurple, darkPurple, green, blue, pearlWhite, midnightBlack

    init(preference: String, systemScheme: ColorScheme) {
        if preference == "purple" {
            self = systemScheme == .dark ? .darkPurple : .lightPurple
        } else {
            self = Self(rawValue: preference) ?? .blue
        }
    }

    var preferredScheme: ColorScheme? {
        switch self {
        case .lightPurple, .pearlWhite: .light
        case .darkPurple, .midnightBlack: .dark
        case .blue, .green: nil
        }
    }

    var id: Self { self }

    var name: LocalizedStringKey {
        switch self {
        case .lightPurple: "淡紫"
        case .darkPurple: "深紫"
        case .green: "松绿"
        case .blue: "深蓝"
        case .pearlWhite: "珍珠白"
        case .midnightBlack: "暗夜黑"
        }
    }

    func palette(in colorScheme: ColorScheme) -> AppPalette {
        switch (self, colorScheme) {
        case (.lightPurple, _):
            AppPalette(sideStart: 0xF0EDF9, sideEnd: 0xE9E4F5, sidebarInk: 0x382C57,
                       selection: 0xDED5F4, paper: 0xFBFAFF, wash: 0xEAE0FA, accent: 0x544090,
                       voiceStart: 0xA64A8E, voiceEnd: 0x6556BF)
        case (.darkPurple, _):
            AppPalette(sideStart: 0x2D283E, sideEnd: 0x363049, sidebarInk: 0xEEE7F8,
                       selection: 0x493D63, paper: 0x24222D, wash: 0x3C3056, accent: 0xDAC8FF,
                       voiceStart: 0xC581F3, voiceEnd: 0x8FCFFF)
        case (.green, .light):
            AppPalette(sideStart: 0x1C3029, sideEnd: 0x263E34, sidebarInk: 0xF2F3EA,
                       selection: 0x395A4B, paper: 0xFBFAF5, wash: 0xE3EDDF, accent: 0x275740,
                       voiceStart: 0x2B8465, voiceEnd: 0x449C95)
        case (.green, _):
            AppPalette(sideStart: 0x17241F, sideEnd: 0x20332B, sidebarInk: 0xE8EEE5,
                       selection: 0x32483C, paper: 0x202420, wash: 0x2E4034, accent: 0xB8DDBC,
                       voiceStart: 0x58CDA5, voiceEnd: 0x79D8D0)
        case (.blue, .light):
            AppPalette(sideStart: 0x19365A, sideEnd: 0x24486F, sidebarInk: 0xF4F8FF,
                       selection: 0x3A5C86, paper: 0xF9FBFF, wash: 0xD6E6FD, accent: 0x204B82,
                       voiceStart: 0x3E75DD, voiceEnd: 0x238DB3)
        case (.blue, _):
            AppPalette(sideStart: 0x17273E, sideEnd: 0x253B59, sidebarInk: 0xE6EFFF,
                       selection: 0x39577C, paper: 0x192331, wash: 0x273F5E, accent: 0xB7D7FF,
                       voiceStart: 0x7BA4FF, voiceEnd: 0x6CE0F6)
        case (.pearlWhite, _):
            AppPalette(sideStart: 0xF4EFE7, sideEnd: 0xE7E0D6, sidebarInk: 0x433A3D,
                       selection: 0xE1D9D5, paper: 0xFBF9F5, wash: 0xEDE5E8, accent: 0x423D46,
                       voiceStart: 0x667A9D, voiceEnd: 0x8A80A2)
        case (.midnightBlack, _):
            AppPalette(sideStart: 0x101216, sideEnd: 0x191C23, sidebarInk: 0xF0F1F4,
                       selection: 0x303B4D, paper: 0x17191E, wash: 0x293347, accent: 0xE1E4EC,
                       voiceStart: 0x879FC5, voiceEnd: 0xE4EBF7)
        }
    }
}

struct AppPalette {
    let sidebar: LinearGradient
    let sidebarInk: Color
    let selection: Color
    let paper: Color
    let wash: Color
    let accent: Color
    let voiceStart: Color
    let voiceEnd: Color

    init(sideStart: UInt32, sideEnd: UInt32, sidebarInk: UInt32,
         selection: UInt32, paper: UInt32, wash: UInt32, accent: UInt32,
         voiceStart: UInt32, voiceEnd: UInt32) {
        sidebar = LinearGradient(colors: [Color(rgb: sideStart), Color(rgb: sideEnd)],
                                 startPoint: .topLeading, endPoint: .bottomTrailing)
        self.sidebarInk = Color(rgb: sidebarInk)
        self.selection = Color(rgb: selection)
        self.paper = Color(rgb: paper)
        self.wash = Color(rgb: wash)
        self.accent = Color(rgb: accent)
        self.voiceStart = Color(rgb: voiceStart)
        self.voiceEnd = Color(rgb: voiceEnd)
    }
}

private struct DesktopPaletteKey: EnvironmentKey {
    static var defaultValue: AppPalette? { nil }
}

extension EnvironmentValues {
    var desktopPalette: AppPalette? {
        get { self[DesktopPaletteKey.self] }
        set { self[DesktopPaletteKey.self] = newValue }
    }
}

private extension Color {
    init(rgb: UInt32) {
        self.init(red: Double((rgb >> 16) & 0xff) / 255,
                  green: Double((rgb >> 8) & 0xff) / 255,
                  blue: Double(rgb & 0xff) / 255)
    }
}
