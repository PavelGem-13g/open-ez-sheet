import Foundation

public enum ReaderTheme: String, Codable, CaseIterable, Identifiable, Sendable {
    case auto
    case light
    case dark

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .auto: return EZL("Авто")
        case .light: return EZL("Светлая")
        case .dark: return EZL("Тёмная")
        }
    }
}

public struct ReadingSettings: Codable, Equatable, Sendable {
    public static let fontSizeRange: ClosedRange<Double> = 11...22
    public static let opacityRange: ClosedRange<Double> = 0.3...1.0
    public static let defaultFontSize: Double = 14

    public var fontSize: Double
    /// 0.3...1.0 (30–100%).
    public var opacity: Double
    public var theme: ReaderTheme

    public init(fontSize: Double = ReadingSettings.defaultFontSize, opacity: Double = 1.0, theme: ReaderTheme = .auto) {
        self.fontSize = fontSize
        self.opacity = opacity
        self.theme = theme
        clamp()
    }

    public mutating func clamp() {
        fontSize = min(max(fontSize, Self.fontSizeRange.lowerBound), Self.fontSizeRange.upperBound)
        opacity = min(max(opacity, Self.opacityRange.lowerBound), Self.opacityRange.upperBound)
    }

    public var opacityPercent: Int {
        Int((opacity * 100).rounded())
    }

    public var hasLowContrastWarning: Bool {
        opacity < 0.5
    }

    public var fontSizeStep: Int {
        Int(fontSize.rounded())
    }

    public mutating func setFontSizeStep(_ value: Int) {
        fontSize = min(max(Double(value), Self.fontSizeRange.lowerBound), Self.fontSizeRange.upperBound)
    }
}

public enum ReadingSettingsStore {
    public static let defaultKey = "openezsheet.readingSettings.v1"

    public static func load(from defaults: UserDefaults = .standard, key: String = defaultKey) -> ReadingSettings {
        guard let data = defaults.data(forKey: key),
              let settings = try? JSONDecoder().decode(ReadingSettings.self, from: data) else {
            return ReadingSettings()
        }
        var clamped = settings
        clamped.clamp()
        return clamped
    }

    public static func save(_ settings: ReadingSettings, to defaults: UserDefaults = .standard, key: String = defaultKey) {
        var clamped = settings
        clamped.clamp()
        if let data = try? JSONEncoder().encode(clamped) {
            defaults.set(data, forKey: key)
        }
    }
}
