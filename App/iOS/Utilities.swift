import SwiftUI
import UIKit
import EZSheetCore

extension Color {
    init(hex: String) {
        let clean = hex.trimmingCharacters(in: CharacterSet(charactersIn: "# ")).uppercased()
        var value: UInt64 = 0
        Scanner(string: clean).scanHexInt64(&value)
        let r, g, b: Double
        if clean.count == 6 {
            r = Double((value >> 16) & 0xFF) / 255.0
            g = Double((value >> 8) & 0xFF) / 255.0
            b = Double(value & 0xFF) / 255.0
        } else {
            r = 0.18; g = 0.44; b = 0.93
        }
        self.init(red: r, green: g, blue: b)
    }
}

extension ReaderTheme {
    var colorScheme: ColorScheme? {
        switch self {
        case .auto: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }
}

enum SubjectPalette {
    static let colors = ["#2F6FED", "#2E9E6B", "#D97706", "#B5479A", "#5B5FEF", "#C2413B"]
}

enum RussianPlural {
    static func form(_ number: Int, one: String, few: String, many: String) -> String {
        let n = abs(number)
        if EZLocale.isEnglish {
            return EZL(n == 1 ? one : many)
        }
        let mod10 = n % 10
        let mod100 = n % 100
        if mod10 == 1 && mod100 != 11 { return EZL(one) }
        if (2...4).contains(mod10) && !(12...14).contains(mod100) { return EZL(few) }
        return EZL(many)
    }

    static func topics(_ count: Int) -> String {
        "\(count) \(form(count, one: "вопрос", few: "вопроса", many: "вопросов"))"
    }

    static func tables(_ count: Int) -> String {
        "\(count) \(form(count, one: "таблица", few: "таблицы", many: "таблиц"))"
    }

    static func codeBlocks(_ count: Int) -> String {
        "\(count) \(form(count, one: "блок кода", few: "блока кода", many: "блоков кода"))"
    }

    static func listItems(_ count: Int) -> String {
        "\(count) \(form(count, one: "пункт списка", few: "пункта списков", many: "пунктов списков"))"
    }
}

enum Formatting {
    static let dateTimeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale.current
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter
    }()

    static func dateTime(_ date: Date) -> String {
        dateTimeFormatter.string(from: date)
    }

    static func bytes(_ count: Int) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        formatter.allowedUnits = [.useKB, .useMB, .useGB]
        return formatter.string(fromByteCount: Int64(count))
    }

    static func statsLine(_ stats: ParseStats) -> String {
        [
            RussianPlural.topics(stats.topicCount),
            RussianPlural.tables(stats.tableCount),
            RussianPlural.codeBlocks(stats.codeBlockCount),
            RussianPlural.listItems(stats.listItemCount)
        ].joined(separator: " · ")
    }
}

struct ErrorAlertModifier: ViewModifier {
    @EnvironmentObject private var model: AppModel

    func body(content: Content) -> some View {
        content.alert(
            "Ошибка",
            isPresented: Binding(
                get: { model.lastError != nil },
                set: { if !$0 { model.lastError = nil } }
            )
        ) {
            Button("Понятно", role: .cancel) { model.lastError = nil }
        } message: {
            Text(model.lastError ?? "")
        }
    }
}

extension View {
    func modelErrorAlert() -> some View { modifier(ErrorAlertModifier()) }
}
