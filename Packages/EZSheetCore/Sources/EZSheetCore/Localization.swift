import Foundation

/// Looks up a localized string in the host application bundle.
/// The Russian key is also the fallback value so tests and unsupported locales remain readable.
public func EZL(_ key: String) -> String {
    NSLocalizedString(key, tableName: nil, bundle: .main, value: key, comment: "")
}

/// Localizes a format string and applies arguments.
public func EZLF(_ key: String, _ args: CVarArg...) -> String {
    String(format: EZL(key), locale: Locale.current, arguments: args)
}

public enum EZLocale {
    /// True when the host application resolved to an English localization.
    public static var isEnglish: Bool {
        Bundle.main.preferredLocalizations.first?.lowercased().hasPrefix("en") ?? false
    }
}
