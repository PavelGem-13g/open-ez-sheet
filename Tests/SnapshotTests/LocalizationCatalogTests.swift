import XCTest

final class LocalizationCatalogTests: XCTestCase {
    private static let repositoryRoot: URL = {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }()

    private static let targets = ["iOS", "Watch", "ShareExtension"]

    func testRussianAndEnglishCatalogsAreCompleteAndNFC() throws {
        var keysByTarget: [String: Set<String>] = [:]
        for target in Self.targets {
            let ru = try loadCatalog(target: target, language: "ru")
            let en = try loadCatalog(target: target, language: "en")
            XCTAssertEqual(Set(ru.keys), Set(en.keys), "\(target): ru/en catalogs must contain the same keys")
            XCTAssertGreaterThanOrEqual(ru.count, 250, "\(target): catalog unexpectedly small")
            for (key, value) in ru {
                XCTAssertFalse(value.isEmpty, "\(target) ru: empty value for \(key)")
            }
            for (key, value) in en {
                XCTAssertFalse(value.isEmpty, "\(target) en: empty value for \(key)")
            }
            keysByTarget[target] = Set(ru.keys)
        }
        let expected = keysByTarget["iOS"]
        for target in Self.targets {
            XCTAssertEqual(keysByTarget[target], expected, "\(target): catalogs must match the iOS key set")
        }

        let iosEN = try loadCatalog(target: "iOS", language: "en")
        XCTAssertEqual(iosEN["Настройки"], "Settings")
        XCTAssertEqual(iosEN["Вопрос %ld"], "Question %ld")
        XCTAssertEqual(iosEN["Вопросов нет"], "No questions")
        XCTAssertEqual(iosEN["Есть обновление"], "Update available")
        XCTAssertEqual(iosEN["В вопросе нет разделов."], "This question has no sections.")
    }

    private func loadCatalog(target: String, language: String) throws -> [String: String] {
        let url = Self.repositoryRoot
            .appendingPathComponent("App/\(target)/Resources/\(language).lproj/Localizable.strings")
        let text = try String(contentsOf: url, encoding: .utf8)
        XCTAssertEqual(text, text.precomposedStringWithCanonicalMapping, "\(url.path) must be NFC normalized")
        var result: [String: String] = [:]
        for rawLine in text.split(separator: "\n", omittingEmptySubsequences: true) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("/*") || line.hasPrefix("*") || line.hasPrefix("//") { continue }
            guard let range = line.range(of: "\" = \"") else { continue }
            let keyPart = String(line[line.index(after: line.startIndex)..<range.lowerBound])
            let valuePart = String(line[range.upperBound...])
            guard valuePart.hasSuffix("\";") else { continue }
            let value = String(valuePart.dropLast(2))
            result[unescape(keyPart)] = unescape(value)
        }
        return result
    }

    private func unescape(_ text: String) -> String {
        text.replacingOccurrences(of: "\\\"", with: "\"")
            .replacingOccurrences(of: "\\n", with: "\n")
            .replacingOccurrences(of: "\\\\", with: "\\")
    }
}
