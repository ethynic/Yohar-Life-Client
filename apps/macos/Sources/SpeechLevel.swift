import Foundation

enum SpeechLevel {
    static func normalized(rms: Float) -> Double {
        guard rms.isFinite, rms > 0 else { return 0 }
        let decibels = 20 * log10(Double(rms))
        return min(1, max(0, (decibels + 54) / 54))
    }

    static func smooth(previous: Double, measured: Double) -> Double {
        let response = measured > previous ? 0.70 : 0.38
        return previous + (measured - previous) * response
    }
}
