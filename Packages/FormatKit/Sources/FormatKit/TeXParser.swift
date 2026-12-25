import Foundation
import EZSheetCore

private struct TeXMacroDef {
    let argCount: Int
    let optionalDefault: String?
    let body: String
}

private final class TeXMacroTable {
    var defs: [String: TeXMacroDef] = [:]
    var totalExpansionCharacters = 0
    let maxExpansionCharacters = 200_000
}

private struct TeXInlineStyle {
    var bold = false
    var italic = false
    var underline = false
    var strike = false
    var code = false
    var link: String?
    var baseline: Int?
}

private final class TeXContext {
    let options: DocumentImportOptions
    let diagnostics: FormatDiagnosticBag
    let footnotes: FormatFootnoteStore
    let assets: FormatAssetStore
    let macros: TeXMacroTable
    let archive: FormatZipArchive?
    var footnoteCounter = 0

    init(options: DocumentImportOptions, diagnostics: FormatDiagnosticBag, footnotes: FormatFootnoteStore, assets: FormatAssetStore, macros: TeXMacroTable, archive: FormatZipArchive?) {
        self.options = options
        self.diagnostics = diagnostics
        self.footnotes = footnotes
        self.assets = assets
        self.macros = macros
        self.archive = archive
    }
}

struct TeXParser {
    func parse(url: URL, options: DocumentImportOptions) throws -> ParseResult {
        try Task.checkCancellation()
        let data: Data
        do {
            data = try Data(contentsOf: url, options: .mappedIfSafe)
        } catch {
            throw ParserError.corruptedContainer
        }
        if data.isEmpty { throw ParserError.emptyFile }
        if data.count > options.maxTextBytes {
            throw ParserError.limitExceeded("размер TeX-файла")
        }
        let source = try decodeStrict(data)
        return try run(
            source: source,
            fallbackTitle: url.deletingPathExtension().lastPathComponent,
            sourceHash: data.sha256Hex,
            format: .tex,
            archive: nil,
            mainPath: nil,
            options: options
        )
    }

    func parseTexz(url: URL, options: DocumentImportOptions) throws -> ParseResult {
        try Task.checkCancellation()
        let archive: FormatZipArchive
        do {
            archive = try FormatZipArchive(url: url, options: options)
        } catch let error as ParserError {
            switch error {
            case .limitExceeded, .emptyFile, .macroEnabled, .encrypted:
                throw error
            default:
                throw ParserError.corruptedContainer
            }
        }
        let texPaths = archive.paths.filter { $0.lowercased().hasSuffix(".tex") }
        guard !texPaths.isEmpty else {
            throw ParserError.unsupportedFormat("Архив .texz не содержит файлов .tex.")
        }
        var mainPath = texPaths.first!
        if texPaths.contains("main.tex") {
            mainPath = "main.tex"
        } else {
            for path in texPaths {
                if let data = try? archive.data(for: path, maxBytes: options.maxTextBytes),
                   let text = try? decodeStrict(data),
                   text.contains("\\documentclass") || text.contains("\\begin{document}") {
                    mainPath = path
                    break
                }
            }
        }
        let data: Data
        do {
            data = try archive.data(for: mainPath, maxBytes: options.maxTextBytes)
        } catch let error as ParserError {
            throw error
        }
        if data.isEmpty { throw ParserError.emptyFile }
        let source = try decodeStrict(data)
        let sourceHash = (try? Data(contentsOf: url, options: .mappedIfSafe).sha256Hex) ?? data.sha256Hex
        return try run(
            source: source,
            fallbackTitle: url.deletingPathExtension().lastPathComponent,
            sourceHash: sourceHash,
            format: .texz,
            archive: archive,
            mainPath: mainPath,
            options: options
        )
    }

    private func run(
        source: String,
        fallbackTitle: String,
        sourceHash: String,
        format: ImportFormat,
        archive: FormatZipArchive?,
        mainPath: String?,
        options: DocumentImportOptions
    ) throws -> ParseResult {
        let diagnostics = FormatDiagnosticBag()
        let footnotes = FormatFootnoteStore()
        let assets = FormatAssetStore(options: options, diagnostics: diagnostics)
        let macros = TeXMacroTable()
        let context = TeXContext(options: options, diagnostics: diagnostics, footnotes: footnotes, assets: assets, macros: macros, archive: archive)

        var titleRaw: String?
        var authorRaw: String?
        var dateRaw: String?

        var bodySource = source
        if let beginRange = source.range(of: "\\begin{document}") {
            let preamble = String(source[..<beginRange.lowerBound])
            bodySource = String(source[beginRange.upperBound...])
            if let endRange = bodySource.range(of: "\\end{document}", options: .backwards) {
                bodySource = String(bodySource[..<endRange.lowerBound])
            }
            let preambleEngine = TeXEngine(source: preamble, context: context, baseStyle: TeXInlineStyle(), includeStack: mainPath.map { [$0] } ?? [], currentPath: mainPath, inlineOnly: false, expansionStack: [])
            let preambleResult = preambleEngine.parsePreamble()
            titleRaw = preambleResult.title
            authorRaw = preambleResult.author
            dateRaw = preambleResult.date
        }

        let engine = TeXEngine(
            source: bodySource,
            context: context,
            baseStyle: TeXInlineStyle(),
            includeStack: mainPath.map { [$0] } ?? [],
            currentPath: mainPath,
            inlineOnly: false,
            expansionStack: []
        )
        engine.parseBody(untilEnvironment: nil, untilItem: false)
        engine.flushParagraph()
        let items = engine.items
        if items.isEmpty { throw ParserError.emptyFile }
        let fullText = items.map(\.plainText).joined(separator: "\n")
        try checkCharacterAndBlockLimits(text: fullText, items: items, options: options)

        var title: String?
        var author: String?
        var date: String?
        if let titleRaw, !titleRaw.trimmed.isEmpty {
            let parsed = TeXEngine(source: titleRaw, context: context, baseStyle: TeXInlineStyle(), includeStack: [], currentPath: mainPath, inlineOnly: true, expansionStack: []).parseInlineFragment()
            title = parsed.plainText.trimmed
        }
        if let authorRaw, !authorRaw.trimmed.isEmpty {
            let parsed = TeXEngine(source: authorRaw, context: context, baseStyle: TeXInlineStyle(), includeStack: [], currentPath: mainPath, inlineOnly: true, expansionStack: []).parseInlineFragment()
            author = parsed.plainText.trimmed
        }
        if let dateRaw, !dateRaw.trimmed.isEmpty {
            let parsed = TeXEngine(source: dateRaw, context: context, baseStyle: TeXInlineStyle(), includeStack: [], currentPath: mainPath, inlineOnly: true, expansionStack: []).parseInlineFragment()
            date = parsed.plainText.trimmed
        }
        if title?.isEmpty == true { title = nil }
        if author?.isEmpty == true { author = nil }
        if date?.isEmpty == true { date = nil }
        var subtitleParts: [String] = []
        if let author { subtitleParts.append(author) }
        if let date { subtitleParts.append(date) }
        var front: [Block] = []
        if let title { front.append(.paragraph([InlineSpan(text: title, bold: true)])) }
        if !subtitleParts.isEmpty { front.append(.paragraph([InlineSpan.plain(subtitleParts.joined(separator: " · "))])) }

        return finalizeImport(
            format: format,
            parserVersion: format.descriptor.parserVersion,
            items: items,
            fallbackTitle: fallbackTitle,
            explicitTitle: title,
            explicitSubtitle: subtitleParts.isEmpty ? nil : subtitleParts.joined(separator: " · "),
            frontMatterOverride: front.isEmpty ? nil : front,
            footnotes: footnotes.resolvedFootnotes(),
            assets: assets,
            diagnostics: diagnostics,
            sourceHash: sourceHash,
            h1AsTopics: options.h1AsTopics
        )
    }

    private func decodeStrict(_ data: Data) throws -> String {
        var bytes = data
        var text: String?
        if bytes.count >= 3, bytes[bytes.startIndex] == 0xEF, bytes[bytes.startIndex + 1] == 0xBB, bytes[bytes.startIndex + 2] == 0xBF {
            bytes = bytes.dropFirst(3)
            guard let decoded = String(data: bytes, encoding: .utf8) else { throw ParserError.encodingUnsupported }
            text = decoded
        } else if bytes.count >= 2, bytes[bytes.startIndex] == 0xFF, bytes[bytes.startIndex + 1] == 0xFE {
            bytes = bytes.dropFirst(2)
            guard let decoded = String(data: bytes, encoding: .utf16LittleEndian) else { throw ParserError.encodingUnsupported }
            text = decoded
        } else if bytes.count >= 2, bytes[bytes.startIndex] == 0xFE, bytes[bytes.startIndex + 1] == 0xFF {
            bytes = bytes.dropFirst(2)
            guard let decoded = String(data: bytes, encoding: .utf16BigEndian) else { throw ParserError.encodingUnsupported }
            text = decoded
        } else if bytes.count >= 4 {
            let sample = bytes.prefix(4096)
            var evenZeros = 0, oddZeros = 0
            for (i, b) in sample.enumerated() where b == 0 {
                if i % 2 == 0 { evenZeros += 1 } else { oddZeros += 1 }
            }
            if oddZeros > sample.count / 4 && evenZeros < oddZeros / 4, let decoded = String(data: bytes, encoding: .utf16LittleEndian), !decoded.contains("\u{FFFD}") {
                text = decoded
            } else if evenZeros > sample.count / 4 && oddZeros < evenZeros / 4, let decoded = String(data: bytes, encoding: .utf16BigEndian), !decoded.contains("\u{FFFD}") {
                text = decoded
            }
        }
        if text == nil {
            guard let decoded = String(data: bytes, encoding: .utf8), !decoded.contains("\u{FFFD}") else {
                throw ParserError.encodingUnsupported
            }
            text = decoded
        }
        return FormatText.normalizeText(text ?? "", expandTabs: false)
    }
}

private final class TeXEngine {
    private var chars: [Character]
    private var index = 0
    let context: TeXContext
    let baseStyle: TeXInlineStyle
    let includeStack: [String]
    let currentPath: String?
    let inlineOnly: Bool
    let expansionStack: [String]
    var items: [ContentItem] = []
    var currentSpans: [InlineSpan] = []
    private var pendingEndedByEnvironment = false
    private var didWarnUnbalancedGroup = false
    private var didWarnUnbalancedEnvironment = false
    private var labels: [String: String] = [:]

    init(source: String, context: TeXContext, baseStyle: TeXInlineStyle, includeStack: [String], currentPath: String?, inlineOnly: Bool, expansionStack: [String]) {
        self.chars = Array(source)
        self.context = context
        self.baseStyle = baseStyle
        self.includeStack = includeStack
        self.currentPath = currentPath
        self.inlineOnly = inlineOnly
        self.expansionStack = expansionStack
    }

    // MARK: - Low level reading

    private var isAtEnd: Bool { index >= chars.count }
    private func peek(_ offset: Int = 0) -> Character? {
        guard index + offset < chars.count else { return nil }
        return chars[index + offset]
    }
    private func advance() -> Character? {
        guard index < chars.count else { return nil }
        let ch = chars[index]
        index += 1
        return ch
    }
    private func skipSpacesOnly() {
        while let ch = peek(), ch == " " || ch == "\t" { index += 1 }
    }
    private func skipSpacesAndSingleNewlines() {
        while let ch = peek() {
            if ch == " " || ch == "\t" || ch == "\n" {
                index += 1
            } else if ch == "%" {
                skipComment()
            } else {
                break
            }
        }
    }
    private func skipComment() {
        while let ch = peek() {
            index += 1
            if ch == "\n" { break }
        }
    }

    private func readCommandName() -> String {
        guard peek() == "\\" else { return "" }
        index += 1
        guard let ch = peek() else { return "" }
        if ch.isLetter {
            var word = ""
            while let c = peek(), c.isLetter {
                word.append(c)
                index += 1
            }
            return word
        }
        index += 1
        return String(ch)
    }

    private func peekCommandWord() -> String? {
        guard peek() == "\\", let next = peek(1) else { return nil }
        if !next.isLetter { return String(next) }
        var j = index + 1
        var word = ""
        while j < chars.count && chars[j].isLetter {
            word.append(chars[j])
            j += 1
        }
        return word
    }

    private func readGroupRaw() -> String {
        skipSpacesAndSingleNewlines()
        guard peek() == "{" else {
            // single-token argument
            if let ch = peek(), ch != "\\" && ch != "}" && ch != "{" {
                index += 1
                return String(ch)
            }
            if peek() == "\\" {
                let word = readCommandName()
                return "\\" + word
            }
            return ""
        }
        index += 1
        var depth = 1
        var result = ""
        while let ch = advance() {
            if ch == "\\" {
                result.append(ch)
                if let next = advance() {
                    result.append(next)
                }
                continue
            }
            if ch == "{" {
                depth += 1
                result.append(ch)
            } else if ch == "}" {
                depth -= 1
                if depth == 0 { return result }
                result.append(ch)
            } else {
                result.append(ch)
            }
        }
        warnUnbalancedGroup()
        return result
    }

    private func readOptionalRaw() -> String? {
        let save = index
        skipSpacesOnly()
        guard peek() == "[" else { index = save; return nil }
        index += 1
        var depth = 0
        var result = ""
        while let ch = advance() {
            if ch == "\\" {
                result.append(ch)
                if let next = advance() { result.append(next) }
                continue
            }
            if ch == "{" { depth += 1 }
            if ch == "}" { depth = max(0, depth - 1) }
            if ch == "]" && depth == 0 { return result }
            result.append(ch)
        }
        return result
    }

    private func readRawUntilSequence(_ sequence: String) -> String? {
        let target = Array(sequence)
        guard !target.isEmpty, index <= chars.count - target.count else { return nil }
        var j = index
        while j <= chars.count - target.count {
            var match = true
            for k in 0..<target.count where chars[j + k] != target[k] {
                match = false
                break
            }
            if match {
                let result = String(chars[index..<j])
                index = j + target.count
                return result
            }
            j += 1
        }
        return nil
    }

    private func warnUnbalancedGroup() {
        if !didWarnUnbalancedGroup {
            didWarnUnbalancedGroup = true
            context.diagnostics.add("tex_unbalanced_group", severity: .warning, message: "Обнаружена несбалансированная группа TeX; разбор восстановлен.", location: currentPath ?? "tex")
        }
    }
    private func warnUnbalancedEnvironment(_ name: String) {
        if !didWarnUnbalancedEnvironment {
            didWarnUnbalancedEnvironment = true
            context.diagnostics.add("tex_unbalanced_environment", severity: .warning, message: "Незакрытое окружение TeX \\(name); разбор продолжен до конца документа.", location: currentPath ?? "tex")
        }
    }

    // MARK: - Span helpers

    private func styledSpan(_ text: String, style: TeXInlineStyle) -> InlineSpan {
        InlineSpan(
            text: text,
            bold: style.bold ? true : nil,
            italic: style.italic ? true : nil,
            underline: style.underline ? true : nil,
            strike: style.strike ? true : nil,
            code: style.code ? true : nil,
            link: style.link,
            baseline: style.baseline
        )
    }

    private func appendText(_ text: String, style: TeXInlineStyle) {
        guard !text.isEmpty else { return }
        currentSpans.append(styledSpan(text, style: style))
        currentSpans = currentSpans.merged()
    }

    private func appendSpace() {
        if let last = currentSpans.last, last.text.hasSuffix(" ") || last.text.hasSuffix("\n") || last.text.hasSuffix("\t") { return }
        currentSpans.append(InlineSpan(text: " "))
    }

    private func appendSpans(_ spans: [InlineSpan]) {
        for span in spans {
            guard !span.text.isEmpty else { continue }
            currentSpans.append(span)
        }
        currentSpans = currentSpans.merged()
    }

    func flushParagraph() {
        if inlineOnly { return }
        let normalized = normalizeInline(currentSpans)
        currentSpans.removeAll()
        var trimmed = normalized
        if let first = trimmed.first {
            var copy = first
            copy.text = String(copy.text.drop(while: { $0.isWhitespace }))
            trimmed[0] = copy
        }
        if let last = trimmed.last {
            var copy = last
            while let ch = copy.text.last, ch.isWhitespace { copy.text.removeLast() }
            trimmed[trimmed.count - 1] = copy
        }
        trimmed = trimmed.filter { !$0.text.isEmpty }
        guard !trimmed.plainText.trimmed.isEmpty else { return }
        items.append(.block(.paragraph(trimmed)))
    }

    private func emitHeading(level: Int, raw: String) {
        let spans = parseInlineRaw(raw, style: baseStyle)
        let text = spans.plainText.trimmed
        guard !text.isEmpty else { return }
        flushParagraph()
        items.append(.heading(level: min(3, max(1, level)), text: text))
    }

    private func emitCode(_ raw: String, language: String?) {
        var code = raw
        if code.hasPrefix("\n") { code.removeFirst() }
        if code.hasPrefix("\r\n") { code.removeFirst(2) }
        let normalized = FormatText.normalizeText(code, expandTabs: false)
            .replacingOccurrences(of: "\t", with: "    ")
        guard !normalized.trimmed.isEmpty else { return }
        flushParagraph()
        items.append(.block(.code(text: normalized, language: language)))
    }

    private func emitEquation(_ raw: String) {
        let math = FormatText.normalizeText(raw).trimmed
        guard !math.isEmpty else { return }
        flushParagraph()
        items.append(.block(.equation(text: math, latex: math)))
    }

    func parseInlineFragment() -> [InlineSpan] {
        parseBody(untilEnvironment: nil, untilItem: false)
        return normalizeInline(currentSpans)
    }

    private func parseInlineRaw(_ raw: String, style: TeXInlineStyle) -> [InlineSpan] {
        if raw.isEmpty { return [] }
        let child = TeXEngine(
            source: raw,
            context: context,
            baseStyle: style,
            includeStack: includeStack,
            currentPath: currentPath,
            inlineOnly: true,
            expansionStack: expansionStack
        )
        return child.parseInlineFragment()
    }

    // MARK: - Preamble

    struct PreambleResult {
        var title: String?
        var author: String?
        var date: String?
    }

    func parsePreamble() -> PreambleResult {
        var result = PreambleResult()
        while !isAtEnd {
            let ch = advance()!
            if ch == "%" { skipComment(); continue }
            if ch == "\\" {
                index -= 1
                let word = readCommandName()
                switch word {
                case "begin":
                    let env = readGroupRaw().trimmed
                    if env == "document" {
                        return result
                    }
                    // Skip unknown preamble environment content crudely.
                    _ = readRawUntilSequence("\\end{\(env)}")
                case "title":
                    result.title = readGroupRaw()
                case "author":
                    result.author = readGroupRaw()
                case "date":
                    result.date = readGroupRaw()
                case "newcommand", "renewcommand":
                    parseNewCommand(allowDefine: true)
                case "def", "edef", "xdef", "gdef", "let", "csname", "catcode", "write18", "input", "include", "import":
                    context.diagnostics.add("tex_unsupported_command", severity: .warning, message: "Команда TeX \\(word) не исполняется из соображений безопасности.", location: currentPath ?? "tex")
                    _ = readGroupRaw()
                default:
                    _ = readOptionalRaw()
                    if peek() == "{" { _ = readGroupRaw() }
                }
                continue
            }
            // ignore other preamble characters
        }
        return result
    }

    private func parseNewCommand(allowDefine: Bool) {
        skipSpacesOnly()
        if peek() == "*" { index += 1 }
        skipSpacesAndSingleNewlines()
        var name = ""
        if peek() == "{" {
            let raw = readGroupRaw().trimmed
            if raw.hasPrefix("\\") {
                name = String(raw.dropFirst())
            } else {
                name = raw
            }
        } else if peek() == "\\" {
            name = readCommandName()
        }
        guard !name.isEmpty else { return }
        var argCount = 0
        if let optional = readOptionalRaw()?.trimmed, let n = Int(optional), n >= 0 {
            argCount = n
        }
        var defaultArg: String?
        if argCount > 0, peekAfterSpaces() == "[" {
            defaultArg = readOptionalRaw()
        }
        let body = readGroupRaw()
        guard allowDefine else { return }
        if argCount > 2 {
            context.diagnostics.add("tex_unsupported_command", severity: .warning, message: "Макрос \\(name) с \\(argCount) аргументами не раскрывается (поддерживается до 2).", location: currentPath ?? "tex")
            return
        }
        context.macros.defs[name] = TeXMacroDef(argCount: argCount, optionalDefault: defaultArg, body: body)
    }

    private func peekAfterSpaces() -> Character? {
        var j = index
        while j < chars.count && (chars[j] == " " || chars[j] == "\t" || chars[j] == "\n") { j += 1 }
        return j < chars.count ? chars[j] : nil
    }

    // MARK: - Body parsing

    @discardableResult
    func parseBody(untilEnvironment: String?, untilItem: Bool) -> Bool {
        var endedByEnvironment = false
        while !isAtEnd {
            if Task.isCancelled { return endedByEnvironment }
            if untilItem, peekCommandWord() == "item" {
                return false
            }
            let ch = peek()!
            if ch == "%" {
                skipComment()
                continue
            }
            if ch == "{" {
                // Unexpected group in body: parse its content transparently.
                let raw = readGroupRaw()
                appendSpans(parseInlineRaw(raw, style: baseStyle))
                continue
            }
            if ch == "}" {
                index += 1
                warnUnbalancedGroup()
                continue
            }
            if ch == "~" {
                index += 1
                appendText("\u{00A0}", style: baseStyle)
                continue
            }
            if ch == "$" {
                handleDollarMath()
                continue
            }
            if ch == "\\" {
                let word = readCommandName()
                let ended = handleCommand(word, untilEnvironment: untilEnvironment)
                if ended {
                    endedByEnvironment = true
                    if untilEnvironment != nil { return true }
                }
                continue
            }
            if ch == "\n" {
                var newlines = 0
                while let c = peek(), c == "\n" || c == " " || c == "\t" {
                    if c == "\n" { newlines += 1 }
                    index += 1
                }
                if newlines >= 2 {
                    flushParagraph()
                } else {
                    appendSpace()
                }
                continue
            }
            if ch == " " || ch == "\t" {
                while let c = peek(), c == " " || c == "\t" { index += 1 }
                appendSpace()
                continue
            }
            // Plain text run until special character.
            var run = ""
            while let c = peek(), c != "\\" && c != "{" && c != "}" && c != "$" && c != "%" && c != "~" && c != "\n" && c != " " && c != "\t" {
                run.append(c)
                index += 1
            }
            if !run.isEmpty {
                appendText(run, style: baseStyle)
            } else {
                // Unknown char: consume to avoid infinite loop.
                if let c = advance() { appendText(String(c), style: baseStyle) }
            }
        }
        if let env = untilEnvironment {
            warnUnbalancedEnvironment(env)
        }
        return endedByEnvironment
    }

    private func handleDollarMath() {
        if peek() == "$", peek(1) == "$" {
            index += 2
            var raw = ""
            while let ch = advance() {
                if ch == "$" && peek() == "$" {
                    index += 1
                    emitEquation(raw)
                    return
                }
                if ch == "\\" {
                    raw.append(ch)
                    if let next = advance() { raw.append(next) }
                } else {
                    raw.append(ch)
                }
            }
            warnUnbalancedGroup()
            emitEquation(raw)
            return
        }
        index += 1
        var raw = ""
        while let ch = advance() {
            if ch == "\\" {
                raw.append(ch)
                if let next = advance() { raw.append(next) }
                continue
            }
            if ch == "$" {
                appendText(raw.trimmed, style: baseStyle)
                return
            }
            if ch == "\n" { raw.append(" ") } else { raw.append(ch) }
        }
        warnUnbalancedGroup()
        appendText(raw.trimmed, style: baseStyle)
    }

    private func handleCommand(_ word: String, untilEnvironment: String?) -> Bool {
        switch word {
        case "end":
            let env = readGroupRaw().trimmed
            if let until = untilEnvironment, env == until { return true }
            if env == "document" { return untilEnvironment == nil ? false : false }
            warnUnbalancedEnvironment(env)
            return false
        case "begin":
            let env = readGroupRaw().trimmed
            handleEnvironment(env)
            return false
        case "section", "subsection", "subsubsection", "chapter":
            if peek() == "*" { index += 1 }
            _ = readOptionalRaw()
            let raw = readGroupRaw()
            let level: Int
            switch word {
            case "section", "chapter": level = 1
            case "subsection": level = 2
            default: level = 3
            }
            emitHeading(level: level, raw: raw)
            registerFollowingLabel(heading: raw)
        case "paragraph", "subparagraph":
            if peek() == "*" { index += 1 }
            _ = readOptionalRaw()
            let raw = readGroupRaw()
            let text = parseInlineRaw(raw, style: baseStyle).plainText.trimmed
            if !text.isEmpty {
                if inlineOnly {
                    appendText(text, style: baseStyle)
                } else {
                    flushParagraph()
                    currentSpans.append(InlineSpan(text: text, bold: true))
                    appendSpace()
                }
            }
        case "title", "author", "date":
            _ = readGroupRaw()
        case "documentclass", "usepackage", "RequirePackage", "geometry", "hypersetup", "setmainfont", "setsansfont", "setmonofont", "linespread", "pagestyle", "thispagestyle", "bibliographystyle", "bibliography", "addbibresource", "graphicspath", "DeclareUnicodeCharacter":
            _ = readOptionalRaw()
            if peek() == "{" { _ = readGroupRaw() }
        case "newcommand", "renewcommand":
            parseNewCommand(allowDefine: true)
        case "def", "edef", "xdef", "gdef", "let", "csname", "catcode", "write18":
            context.diagnostics.add("tex_unsupported_command", severity: .warning, message: "Команда TeX \\(word) не исполняется из соображений безопасности.", location: currentPath ?? "tex")
            _ = readGroupRaw()
        case "par":
            flushParagraph()
        case "newline", "linebreak":
            appendText("\n", style: baseStyle)
        case "\\":
            appendText("\n", style: baseStyle)
        case " ":
            appendText("\u{00A0}", style: baseStyle)
        case ",", ";", ":", "!", "quad", "qquad":
            appendSpace()
        case "-", "/", "@", "allowbreak":
            break
        case "$", "%", "&", "#", "_", "{", "}":
            appendText(word, style: baseStyle)
        case "textbackslash":
            appendText("\\", style: baseStyle)
        case "textasciitilde", "~":
            appendText("~", style: baseStyle)
        case "textasciicircum", "^":
            appendText("^", style: baseStyle)
        case "textless":
            appendText("<", style: baseStyle)
        case "textgreater":
            appendText(">", style: baseStyle)
        case "textbar":
            appendText("|", style: baseStyle)
        case "textunderscore":
            appendText("_", style: baseStyle)
        case "textendash":
            appendText("–", style: baseStyle)
        case "textemdash":
            appendText("—", style: baseStyle)
        case "guillemotleft":
            appendText("«", style: baseStyle)
        case "guillemotright":
            appendText("»", style: baseStyle)
        case "ldots", "dots", "textellipsis":
            appendText("…", style: baseStyle)
        case "LaTeX":
            appendText("LaTeX", style: baseStyle)
        case "TeX":
            appendText("TeX", style: baseStyle)
        case "copyright":
            appendText("©", style: baseStyle)
        case "S":
            appendText("§", style: baseStyle)
        case "P":
            appendText("¶", style: baseStyle)
        case "today":
            break
        case "textbf":
            let raw = readGroupRaw()
            var style = baseStyle; style.bold = true
            appendSpans(parseInlineRaw(raw, style: style))
        case "textit", "emph":
            let raw = readGroupRaw()
            var style = baseStyle; style.italic = true
            appendSpans(parseInlineRaw(raw, style: style))
        case "underline":
            let raw = readGroupRaw()
            var style = baseStyle; style.underline = true
            appendSpans(parseInlineRaw(raw, style: style))
        case "sout", "st":
            let raw = readGroupRaw()
            var style = baseStyle; style.strike = true
            appendSpans(parseInlineRaw(raw, style: style))
        case "texttt":
            let raw = readGroupRaw()
            var style = baseStyle; style.code = true
            appendSpans(parseInlineRaw(raw, style: style))
        case "textsuperscript":
            let raw = readGroupRaw()
            var style = baseStyle; style.baseline = 1
            appendSpans(parseInlineRaw(raw, style: style))
        case "textsubscript":
            let raw = readGroupRaw()
            var style = baseStyle; style.baseline = -1
            appendSpans(parseInlineRaw(raw, style: style))
        case "textrm", "textsf", "textnormal", "textup", "textsc", "mbox", "hbox":
            let raw = readGroupRaw()
            appendSpans(parseInlineRaw(raw, style: baseStyle))
        case "textcolor", "colorbox":
            _ = readGroupRaw()
            let raw = readGroupRaw()
            appendSpans(parseInlineRaw(raw, style: baseStyle))
        case "href":
            let urlRaw = readGroupRaw().trimmed
            let textRaw = readGroupRaw()
            var style = baseStyle
            if let normalized = FormatText.normalizeURL(urlRaw) {
                style.link = normalized
            } else {
                context.diagnostics.add("link_unsupported", severity: .warning, message: "Ссылка с неподдерживаемой схемой оставлена текстом.", location: currentPath ?? "tex")
            }
            appendSpans(parseInlineRaw(textRaw, style: style))
        case "url":
            let urlRaw = readGroupRaw().trimmed
            var style = baseStyle
            if let normalized = FormatText.normalizeURL(urlRaw) {
                style.link = normalized
            } else {
                context.diagnostics.add("link_unsupported", severity: .warning, message: "Ссылка с неподдерживаемой схемой оставлена текстом.", location: currentPath ?? "tex")
            }
            appendText(urlRaw, style: style)
        case "verb":
            var starred = false
            if peek() == "*" { starred = true; index += 1 }
            _ = starred
            guard let delimiter = advance() else { return false }
            var code = ""
            while let ch = advance() {
                if ch == delimiter { break }
                code.append(ch)
            }
            var style = baseStyle; style.code = true
            appendText(code, style: style)
        case "lstinline":
            _ = readOptionalRaw()
            guard let delimiter = advance() else { return false }
            var code = ""
            while let ch = advance() {
                if ch == delimiter { break }
                code.append(ch)
            }
            var style = baseStyle; style.code = true
            appendText(code, style: style)
        case "footnote":
            let raw = readGroupRaw()
            let text = parseInlineRaw(raw, style: TeXInlineStyle()).plainText.trimmed
            if !text.isEmpty {
                context.footnoteCounter += 1
                let id = "tex-\(context.footnoteCounter)"
                context.footnotes.define(id, text: text)
                currentSpans.append(context.footnotes.reference(id))
            }
        case "footnotemark":
            _ = readOptionalRaw()
            context.footnoteCounter += 1
            let id = "tex-\(context.footnoteCounter)"
            currentSpans.append(context.footnotes.reference(id))
        case "footnotetext":
            _ = readOptionalRaw()
            let raw = readGroupRaw()
            let text = parseInlineRaw(raw, style: TeXInlineStyle()).plainText.trimmed
            if !text.isEmpty {
                let id = "tex-\(context.footnoteCounter)"
                context.footnotes.define(id, text: text)
            }
        case "label":
            let name = readGroupRaw().trimmed
            if !name.isEmpty { labels[name] = labels[name] ?? "1" }
        case "ref", "eqref", "pageref":
            let name = readGroupRaw().trimmed
            if let value = labels[name] {
                appendText(value, style: baseStyle)
            } else {
                context.diagnostics.add("tex_unresolved_reference", severity: .warning, message: "Неразрешённая ссылка TeX: \\(name).", location: currentPath ?? "tex")
                appendText("[?]", style: baseStyle)
            }
        case "tag":
            let raw = readGroupRaw().trimmed
            if !raw.isEmpty {
                appendText(" (\(parseInlineRaw(raw, style: TeXInlineStyle()).plainText.trimmed))", style: baseStyle)
            }
        case "includegraphics":
            _ = readOptionalRaw()
            let pathRaw = readGroupRaw().trimmed
            handleIncludeGraphics(pathRaw)
        case "input", "include":
            let pathRaw = readGroupRaw().trimmed
            handleInclude(pathRaw, importStyle: false)
        case "import":
            let dir = readGroupRaw().trimmed
            let file = readGroupRaw().trimmed
            handleInclude(dir.isEmpty ? file : dir + "/" + file, importStyle: true)
        case "caption":
            _ = readOptionalRaw()
            let raw = readGroupRaw()
            let spans = parseInlineRaw(raw, style: baseStyle)
            if !spans.plainText.trimmed.isEmpty {
                flushParagraph()
                items.append(.block(.paragraph(normalizeInline(spans))))
            }
        case "tableofcontents", "listoffigures", "listoftables", "maketitle", "frontmatter", "mainmatter", "appendix", "centering", "raggedright", "raggedleft", "noindent", "indent", "smallskip", "medskip", "bigskip", "vfill", "hfill", "newpage", "clearpage", "cleardoublepage", "pagebreak", "vspace", "hspace", "vspace*", "hspace*", "addcontentsline", "setcounter", "addtolength", "setlength", "fontsize", "selectfont", "linespread", "renewcommand*", "rule":
            if ["vspace", "hspace", "addcontentsline"].contains(word) {
                _ = readOptionalRaw()
                if peek() == "{" { _ = readGroupRaw() }
                if word == "addcontentsline" {
                    if peek() == "{" { _ = readGroupRaw() }
                    if peek() == "{" { _ = readGroupRaw() }
                }
            }
        case "":
            break
        default:
            if let macro = context.macros.defs[word] {
                expandMacro(name: word, def: macro)
                return false
            }
            handleUnknownCommand(word)
        }
        return false
    }

    private func registerFollowingLabel(heading: String) {
        let save = index
        skipSpacesAndSingleNewlines()
        if peekCommandWord() == "label" {
            let _ = readCommandName()
            let name = readGroupRaw().trimmed
            if !name.isEmpty { labels[name] = parseInlineRaw(heading, style: TeXInlineStyle()).plainText.trimmed }
        } else {
            index = save
        }
    }

    private func expandMacro(name: String, def: TeXMacroDef) {
        if expansionStack.contains(name) || expansionStack.count >= 8 {
            context.diagnostics.add("tex_macro_cycle", severity: .warning, message: "Обнаружен цикл раскрытия макроса TeX: \\(name).", location: currentPath ?? "tex")
            return
        }
        var args: [String] = []
        for i in 0..<def.argCount {
            if i == 0, let defaultArg = def.optionalDefault, peekAfterSpaces() != "[" {
                args.append(defaultArg)
            } else if i == 0, def.optionalDefault != nil, let optional = readOptionalRaw() {
                args.append(optional)
            } else {
                args.append(readGroupRaw())
            }
        }
        var body = def.body
        for (i, arg) in args.enumerated() {
            body = body.replacingOccurrences(of: "#\(i + 1)", with: arg)
        }
        body = body.replacingOccurrences(of: "##", with: "#")
        context.macros.totalExpansionCharacters += body.count
        if context.macros.totalExpansionCharacters > context.macros.maxExpansionCharacters {
            context.diagnostics.add("tex_macro_limit", severity: .warning, message: "Превышен лимит раскрытия макросов TeX.", location: currentPath ?? "tex")
            return
        }
        let child = TeXEngine(
            source: body,
            context: context,
            baseStyle: baseStyle,
            includeStack: includeStack,
            currentPath: currentPath,
            inlineOnly: true,
            expansionStack: expansionStack + [name]
        )
        appendSpans(child.parseInlineFragment())
    }

    private func handleUnknownCommand(_ word: String) {
        // Unknown command with arguments keeps readable argument text.
        var captured: [String] = []
        let save = index
        let opt = readOptionalRaw()
        if opt != nil { captured.append(opt ?? "") }
        var hadGroup = false
        for _ in 0..<2 {
            skipSpacesOnly()
            guard peek() == "{" else { break }
            captured.append(readGroupRaw())
            hadGroup = true
        }
        let text = captured.joined(separator: " ")
        if hadGroup && !text.trimmed.isEmpty {
            let spans = parseInlineRaw(text, style: baseStyle)
            if !spans.plainText.trimmed.isEmpty {
                context.diagnostics.add("tex_unsupported_command", severity: .warning, message: "Неподдерживаемая команда TeX: \\(word).", location: currentPath ?? "tex")
                appendText("\\" + word + " ", style: baseStyle)
                appendSpans(spans)
                return
            }
        }
        if !hadGroup, opt == nil {
            index = save
            // Accent commands like \'e, \"o, \`a, \^i
            if word.count == 1, let accent = word.first, "\"'`^~=.".contains(accent), let next = peek() {
                if next == "{" {
                    let raw = readGroupRaw()
                    appendSpans(parseInlineRaw(raw, style: baseStyle))
                } else {
                    index += 1
                    appendText(String(next), style: baseStyle)
                }
                return
            }
        }
        context.diagnostics.add("tex_unsupported_command", severity: .warning, message: "Неподдерживаемая команда TeX: \\(word).", location: currentPath ?? "tex")
        if let opt { appendSpans(parseInlineRaw(opt, style: baseStyle)) }
        appendText("\\" + word, style: baseStyle)
    }

    // MARK: - Environments

    private func handleEnvironment(_ env: String) {
        switch env {
        case "document":
            _ = parseBody(untilEnvironment: "document", untilItem: false)
        case "itemize", "enumerate", "description":
            let ordered = env == "enumerate"
            parseList(environment: env, ordered: ordered, level: 0)
        case "verbatim", "verbatim*", "Verbatim", "BVerbatim", "LVerbatim":
            _ = readOptionalRaw()
            if let raw = readRawUntilSequence("\\end{\(env)}") {
                emitCode(raw, language: nil)
            } else {
                warnUnbalancedEnvironment(env)
                emitCode(String(chars[index...]), language: nil)
                index = chars.count
            }
        case "lstlisting":
            var language: String?
            if let opts = readOptionalRaw() {
                language = extractOption("language", from: opts)
            }
            if let raw = readRawUntilSequence("\\end{\(env)}") {
                emitCode(raw, language: language)
            } else {
                warnUnbalancedEnvironment(env)
                emitCode(String(chars[index...]), language: language)
                index = chars.count
            }
        case "minted":
            var language: String?
            if let opts = readOptionalRaw() {
                language = extractOption("language", from: opts) ?? language
            }
            let langArg = readGroupRaw().trimmed
            if !langArg.isEmpty { language = langArg }
            if let raw = readRawUntilSequence("\\end{\(env)}") {
                emitCode(raw, language: language)
            } else {
                warnUnbalancedEnvironment(env)
                emitCode(String(chars[index...]), language: language)
                index = chars.count
            }
        case "equation", "equation*", "align", "align*", "gather", "gather*", "multline", "multline*", "displaymath", "math":
            if let raw = readRawUntilSequence("\\end{\(env)}") {
                emitEquation(raw)
            } else {
                warnUnbalancedEnvironment(env)
                emitEquation(String(chars[index...]))
                index = chars.count
            }
        case "tabular", "tabular*", "tabularx", "xltabular", "longtable":
            parseTableEnvironment(env)
        case "figure", "figure*", "table", "table*", "center", "flushleft", "flushright", "quote", "quotation", "abstract", "minipage", "thebibliography":
            if env == "minipage" || env == "thebibliography" {
                _ = readOptionalRaw()
                if peek() == "{" { _ = readGroupRaw() }
            }
            _ = parseBody(untilEnvironment: env, untilItem: false)
        default:
            context.diagnostics.add("tex_unsupported_environment", severity: .warning, message: "Неподдерживаемое окружение TeX: \\(env). Содержимое разобрано как обычный текст.", location: currentPath ?? "tex")
            if peek() == "{" { _ = readGroupRaw() }
            _ = parseBody(untilEnvironment: env, untilItem: false)
        }
    }

    private func extractOption(_ name: String, from options: String) -> String? {
        for part in options.split(separator: ",") {
            let pieces = part.split(separator: "=", maxSplits: 1).map { String($0).trimmed }
            if pieces.count == 2 && pieces[0].lowercased() == name.lowercased() {
                return pieces[1].trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
            }
        }
        return nil
    }

    private func parseList(environment env: String, ordered: Bool, level: Int) {
        if inlineOnly {
            _ = parseBody(untilEnvironment: env, untilItem: false)
            return
        }
        if level > 6 {
            context.diagnostics.add("limit_exceeded", severity: .warning, message: "Вложенность списков TeX ограничена 6 уровнями.", location: currentPath ?? "tex")
        }
        flushParagraph()
        var listItems: [ListItem] = []
        var extras: [ContentItem] = []
        var reachedEnd = false
        while !isAtEnd && !reachedEnd {
            skipSpacesAndSingleNewlines()
            if isAtEnd { break }
            if let word = peekCommandWord(), word == "end" {
                let _ = readCommandName()
                let closing = readGroupRaw().trimmed
                if closing == env { reachedEnd = true } else {
                    warnUnbalancedEnvironment(closing)
                }
                break
            }
            if peekCommandWord() != "item" {
                // Unexpected content before first \item: consume one token.
                if peek() == "\\" {
                    let word = readCommandName()
                    _ = handleCommand(word, untilEnvironment: env)
                } else {
                    _ = advance()
                }
                continue
            }
            _ = readCommandName()
            let optionalLabel = readOptionalRaw()?.trimmed
            let savedItems = items
            let savedSpans = currentSpans
            items = []
            currentSpans = []
            let ended = parseBody(untilEnvironment: env, untilItem: true)
            flushParagraph()
            let produced = items
            items = savedItems
            currentSpans = savedSpans
            var itemSpans: [InlineSpan] = []
            var remaining: [ContentItem] = []
            if let first = produced.first {
                if case .block(.paragraph(let spans)) = first {
                    itemSpans = spans
                    remaining = Array(produced.dropFirst())
                } else {
                    remaining = produced
                }
            }
            if optionalLabel != nil || !itemSpans.plainText.trimmed.isEmpty || remaining.isEmpty {
                let marker: String?
                if ordered {
                    marker = nil
                } else if let optionalLabel, !optionalLabel.isEmpty {
                    marker = optionalLabel
                } else {
                    switch min(level, 2) {
                    case 0: marker = "•"
                    case 1: marker = "◦"
                    default: marker = "▪"
                    }
                }
                if !itemSpans.plainText.trimmed.isEmpty {
                    listItems.append(ListItem(level: min(level, 6), marker: ordered ? nil : marker, spans: itemSpans))
                } else if optionalLabel != nil {
                    listItems.append(ListItem(level: min(level, 6), marker: ordered ? nil : marker, spans: []))
                }
            }
            for block in remaining {
                if case .block(.list(let nested)) = block {
                    listItems.append(contentsOf: nested.items)
                } else {
                    context.diagnostics.add("tex_list_block_flattened", severity: .warning, message: "Блок внутри пункта списка TeX вынесен после списка.", location: currentPath ?? "tex")
                    extras.append(block)
                }
            }
            if ended || reachedEnd { reachedEnd = true }
            _ = ended
        }
        if !listItems.isEmpty {
            items.append(.block(.list(ListBlock(ordered: ordered, items: listItems))))
        }
        items.append(contentsOf: extras)
        if !reachedEnd && !isAtEnd {
            warnUnbalancedEnvironment(env)
        }
    }

    private func parseTableEnvironment(_ env: String) {
        if env == "longtable" {
            _ = readOptionalRaw()
            _ = readGroupRaw()
        } else if env == "tabular" {
            _ = readOptionalRaw()
            _ = readGroupRaw()
        } else {
            _ = readOptionalRaw()
            _ = readGroupRaw()
            _ = readGroupRaw()
        }
        let body: String
        if let raw = readRawUntilSequence("\\end{\(env)}") {
            body = raw
        } else {
            warnUnbalancedEnvironment(env)
            body = String(chars[index...])
            index = chars.count
        }
        guard let table = parseTableBody(body) else { return }
        flushParagraph()
        items.append(.block(.table(table)))
    }

    private func parseTableBody(_ body: String) -> TableBlock? {
        // Parse rows/cells at top brace depth, handling rules and multicolumn/multirow.
        var rawRows: [[String]] = []
        var currentRow: [String] = []
        var currentCell = ""
        var braceDepth = 0
        var headerPending = false
        var headerRow: TableRow?
        let arr = Array(body)
        var i = 0
        func finishCell() {
            currentRow.append(currentCell)
            currentCell = ""
        }
        func finishRow() {
            currentRow.append(currentCell)
            currentCell = ""
            let cells = currentRow.map { $0.trimmed }.filter { !($0.isEmpty && currentRow.count == 1) }
            if !cells.isEmpty || !currentRow.isEmpty {
                rawRows.append(currentRow.map { $0.trimmed })
            }
            currentRow = []
        }
        while i < arr.count {
            let ch = arr[i]
            if ch == "%" {
                while i < arr.count && arr[i] != "\n" { i += 1 }
                continue
            }
            if ch == "\\" {
                let next = i + 1 < arr.count ? arr[i + 1] : nil
                if next == "\\" {
                    if braceDepth == 0 {
                        finishRow()
                        i += 2
                        if i < arr.count && arr[i] == "*" { i += 1 }
                        continue
                    }
                    currentCell.append("\\\\")
                    i += 2
                    continue
                }
                // read command word
                var j = i + 1
                var word = ""
                while j < arr.count && arr[j].isLetter {
                    word.append(arr[j])
                    j += 1
                }
                if word == "hline" || word == "toprule" || word == "midrule" || word == "bottomrule" {
                    if braceDepth == 0 {
                        if (word == "midrule" || word == "hline") && rawRows.count == 1 && headerRow == nil && headerPending == false {
                            headerPending = true
                        }
                        i = j
                        continue
                    }
                }
                if word == "cline" {
                    if braceDepth == 0 {
                        i = j
                        while i < arr.count && arr[i] != "}" { i += 1 }
                        if i < arr.count { i += 1 }
                        continue
                    }
                }
                if word == "multicolumn" || word == "multirow" {
                    currentCell.append("\\" + word)
                    i = j
                    // copy the following groups raw
                    var groups = 0
                    while groups < 3 && i < arr.count {
                        if arr[i] == "{" {
                            var depth = 0
                            while i < arr.count {
                                let c = arr[i]
                                currentCell.append(c)
                                if c == "{" { depth += 1 }
                                if c == "}" {
                                    depth -= 1
                                    if depth == 0 { i += 1; break }
                                }
                                i += 1
                            }
                            groups += 1
                        } else {
                            currentCell.append(arr[i])
                            i += 1
                        }
                    }
                    continue
                }
                currentCell.append(ch)
                i += 1
                continue
            }
            if ch == "{" { braceDepth += 1 }
            if ch == "}" { braceDepth = max(0, braceDepth - 1) }
            if ch == "&" && braceDepth == 0 {
                finishCell()
                i += 1
                continue
            }
            currentCell.append(ch)
            i += 1
        }
        if !currentCell.trimmed.isEmpty || !currentRow.isEmpty {
            finishRow()
        }
        guard !rawRows.isEmpty else { return nil }
        var rows: [TableRow] = []
        var maxCols = 1
        for (rowIndex, rawRow) in rawRows.enumerated() {
            var cells: [TableCell] = []
            for rawCell in rawRow {
                let parsed = parseTableCell(rawCell)
                cells.append(parsed)
            }
            if cells.allSatisfy({ $0.plainText.trimmed.isEmpty }) && cells.count <= 1 { continue }
            let width = cells.reduce(0) { $0 + ($1.colSpan ?? 1) }
            maxCols = max(maxCols, width)
            let row = TableRow(cells: cells)
            if rowIndex == 0 && (headerPending || rawRow.count > 1 && headerRow == nil) {
                // First row is header when a rule follows it (headerPending true).
            }
            rows.append(row)
        }
        if rows.isEmpty { return nil }
        if headerPending && rows.count >= 1 {
            headerRow = rows.removeFirst()
        }
        return TableBlock(header: headerRow, rows: rows, columnCount: maxCols)
    }

    private func parseTableCell(_ raw: String) -> TableCell {
        var text = raw.trimmed
        var colSpan: Int?
        var rowSpan: Int?
        func extractCommandGroups(_ command: String, from source: String) -> (groups: [String], remainder: String)? {
            guard source.hasPrefix("\\" + command) else { return nil }
            var idx = source.index(source.startIndex, offsetBy: command.count + 1)
            var groups: [String] = []
            while groups.count < 3 {
                while idx < source.endIndex && source[idx].isWhitespace { idx = source.index(after: idx) }
                guard idx < source.endIndex, source[idx] == "{" else { break }
                var depth = 0
                var content = ""
                while idx < source.endIndex {
                    let c = source[idx]
                    idx = source.index(after: idx)
                    if c == "{" { depth += 1; if depth == 1 { continue } }
                    if c == "}" { depth -= 1; if depth == 0 { break } }
                    content.append(c)
                }
                groups.append(content)
            }
            return (groups, String(source[idx...]))
        }
        if let result = extractCommandGroups("multicolumn", from: text), result.groups.count >= 3 {
            let n = Int(result.groups[0].trimmed) ?? 1
            colSpan = max(1, min(1_000, n))
            text = result.groups[2]
            if let multi = extractCommandGroups("multirow", from: result.groups[2]), multi.groups.count >= 3 {
                let r = Int(multi.groups[0].trimmed) ?? 1
                rowSpan = max(1, min(1_000, r))
                text = multi.groups[2]
            }
        } else if let result = extractCommandGroups("multirow", from: text), result.groups.count >= 3 {
            let r = Int(result.groups[0].trimmed) ?? 1
            rowSpan = max(1, min(1_000, r))
            text = result.groups[2]
        }
        let spans = parseInlineRaw(text, style: TeXInlineStyle())
        return TableCell(spans: normalizeInline(spans), colSpan: colSpan, rowSpan: rowSpan)
    }

    // MARK: - Includes & graphics

    private func handleInclude(_ pathRaw: String, importStyle: Bool) {
        let raw = pathRaw.trimmed
        guard !raw.isEmpty else { return }
        guard let archive = context.archive, let currentPath else {
            context.diagnostics.add("tex_include_unsupported", severity: .warning, message: "Внешнее включение TeX \\(raw) не читается из одиночного файла.", location: "tex")
            flushParagraph()
            items.append(.block(.unsupported(kind: "include", altText: raw, diagnosticId: "tex_include_unsupported")))
            return
        }
        if raw.hasPrefix("/") || raw.hasPrefix("\\") || raw.contains("://") || raw.contains("..") || raw.contains("\\") {
            context.diagnostics.add("tex_include_unsupported", severity: .warning, message: "Недопустимый путь включения TeX: \\(raw).", location: currentPath)
            return
        }
        var candidates: [String] = []
        if let resolved = FormatZipArchive.resolve(base: currentPath, target: raw) {
            candidates.append(resolved)
            if !resolved.lowercased().hasSuffix(".tex") {
                candidates.append(resolved + ".tex")
            }
        }
        guard let target = candidates.first(where: { archive.contains($0) }) else {
            context.diagnostics.add("tex_include_unsupported", severity: .warning, message: "Файл включения \\(raw) не найден в архиве .texz.", location: currentPath)
            return
        }
        if includeStack.contains(target) {
            context.diagnostics.add("tex_include_cycle", severity: .warning, message: "Обнаружено рекурсивное включение TeX: \\(raw).", location: currentPath)
            return
        }
        if includeStack.count >= 8 {
            context.diagnostics.add("limit_exceeded", severity: .warning, message: "Превышена глубина включений TeX (8).", location: currentPath)
            return
        }
        let data: Data
        do {
            data = try archive.data(for: target, maxBytes: context.options.maxTextBytes)
        } catch {
            context.diagnostics.add("tex_include_unsupported", severity: .warning, message: "Не удалось прочитать включение TeX: \\(raw).", location: currentPath)
            return
        }
        guard let text = try? TeXParser().decodeStrictPublic(data) else {
            context.diagnostics.add("tex_encoding_unsupported", severity: .warning, message: "Файл включения TeX \\(raw) имеет неподдерживаемую кодировку.", location: target)
            return
        }
        let child = TeXEngine(
            source: text,
            context: context,
            baseStyle: baseStyle,
            includeStack: includeStack + [target],
            currentPath: target,
            inlineOnly: inlineOnly,
            expansionStack: expansionStack
        )
        child.parseBody(untilEnvironment: nil, untilItem: false)
        child.flushParagraph()
        appendSpans(child.currentSpans)
        if !inlineOnly {
            flushParagraph()
        }
        items.append(contentsOf: child.items)
    }

    private func handleIncludeGraphics(_ pathRaw: String) {
        let raw = pathRaw.trimmed
        guard let archive = context.archive, let currentPath else {
            context.diagnostics.add("tex_asset_missing", severity: .warning, message: "Изображение TeX \\(raw) недоступно в одиночном файле.", location: "tex")
            flushParagraph()
            items.append(.block(.unsupported(kind: "image", altText: raw, diagnosticId: "tex_asset_missing")))
            return
        }
        if raw.isEmpty || raw.hasPrefix("/") || raw.hasPrefix("\\") || raw.contains("://") || raw.contains("..") || raw.contains("\\") {
            context.diagnostics.add("tex_asset_missing", severity: .warning, message: "Недопустимый путь изображения TeX: \\(raw).", location: currentPath)
            flushParagraph()
            items.append(.block(.unsupported(kind: "image", altText: raw, diagnosticId: "tex_asset_missing")))
            return
        }
        let extensions = ["", ".png", ".jpg", ".jpeg", ".gif", ".webp"]
        var found: String?
        for ext in extensions {
            if let resolved = FormatZipArchive.resolve(base: currentPath, target: raw + ext), archive.contains(resolved) {
                found = resolved
                break
            }
        }
        guard let path = found else {
            context.diagnostics.add("tex_asset_missing", severity: .warning, message: "Изображение TeX \\(raw) не найдено в архиве .texz.", location: currentPath)
            flushParagraph()
            items.append(.block(.unsupported(kind: "image", altText: raw, diagnosticId: "tex_asset_missing")))
            return
        }
        do {
            let data = try archive.data(for: path, maxBytes: context.options.maxImageBytes)
            if let id = context.assets.add(data: data, mime: FormatText.mimeType(forPath: path), fileName: (path as NSString).lastPathComponent, location: path) {
                flushParagraph()
                items.append(.block(.image(assetId: id, alt: (raw as NSString).lastPathComponent, width: nil, height: nil)))
            } else {
                flushParagraph()
                items.append(.block(.unsupported(kind: "image", altText: raw, diagnosticId: "image_too_large")))
            }
        } catch {
            context.diagnostics.add("tex_asset_missing", severity: .warning, message: "Не удалось прочитать изображение TeX \\(raw).", location: path)
            flushParagraph()
            items.append(.block(.unsupported(kind: "image", altText: raw, diagnosticId: "tex_asset_missing")))
        }
    }
}

extension TeXParser {
    fileprivate func decodeStrictPublic(_ data: Data) throws -> String {
        try decodeStrict(data)
    }
}
