import Foundation

enum L10n {
    nonisolated static var usesEnglishInterface: Bool {
        Locale.preferredLanguages.first?.hasPrefix("en") == true
    }

    nonisolated static func text(_ key: String) -> String {
        key == "Unknown app" ? "未知应用" : key
    }

    nonisolated static func format(_ key: String, _ arguments: CVarArg...) -> String {
        String(
            format: text(key),
            locale: Locale.current,
            arguments: arguments
        )
    }
}
